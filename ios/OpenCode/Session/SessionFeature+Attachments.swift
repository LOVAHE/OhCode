import ComposableArchitecture
import Foundation
extension SessionFeature {

  private func appendAttachments(_ attachments: [OpenCodeOutgoingAttachment], to state: inout State, haptic: Bool = true) -> Effect<Action> {
    guard !attachments.isEmpty else { return .none }
    if var parked = state.parkedComposer {
      parked.attachments.append(contentsOf: attachments)
      state.parkedComposer = parked
      return .none
    }
    guard state.takesPasteAttachments else { return .none }
    state.pendingAttachments.append(contentsOf: attachments)
    if haptic { haptics.play(.selection) }
    return .none
  }

  static let concurrentImageUploads = 3

  func scheduleImageUploads(_ state: inout State) -> Effect<Action> {
    let attachments = state.sessionComposer.attachments
    var effects: [Effect<Action>] = []
    if !state.imageUploads.isEmpty {
      let present = Set(attachments.map(\.id))
      for (id, upload) in state.imageUploads where !present.contains(id) {
        state.imageUploads[id] = nil
        state.imageUploadSent[id] = nil
        if upload == .uploading {
          effects.append(ComposerAttachmentsFeature.cancelImageUpload(id).map(Action.composerAttachments))
        }
      }
    }
    guard let uploadMedia = openCodeClient.uploadMedia, state.supportsMediaUpload else {
      for (id, upload) in state.imageUploads where upload == .queued {
        state.imageUploads[id] = nil
      }
      return effects.isEmpty ? .none : .merge(effects)
    }
    var active = state.imageUploads.values.filter { $0 == .uploading }.count
    for attachment in attachments where attachment.needsMediaUpload {
      let upload = state.imageUploads[attachment.id]
      guard upload == nil || upload == .queued else { continue }
      guard active < Self.concurrentImageUploads else {
        if upload == nil { state.imageUploads[attachment.id] = .queued }
        continue
      }
      active += 1
      state.imageUploads[attachment.id] = .uploading
      state.imageUploadSent[attachment.id] = 0
      effects.append(
        ComposerAttachmentsFeature.uploadImage(attachment, server: state.server, uploadMedia: uploadMedia)
          .map(Action.composerAttachments)
      )
    }
    return effects.isEmpty ? .none : .merge(effects)
  }

  @inline(never)
  func imageUploadFinished(_ id: UUID, _ result: Result<OpenCodeMediaUpload, OpenCodeClientError>, in state: inout State) -> Effect<Action> {
    guard state.imageUploads[id] != nil else { return .none }
    state.imageUploadSent[id] = nil
    switch result {
    case let .success(uploaded):
      state.imageUploads[id] = nil
      updateAttachment(id, in: &state) { attachment in
        attachment.mediaHash = uploaded.hash
        attachment.byteCount = uploaded.bytes
      }
      return .merge(scheduleImageUploads(&state), sendIfUploadsFinished(&state))
    case let .failure(error) where error.isUnsupported:
      AppLog.send.notice("The server takes no photo uploads: photos go inline")
      let serverID = state.server.persistenceID
      @Shared(.mediaUploadUnsupportedServerIDs) var unsupported
      $unsupported.withLock { _ = $0.insert(serverID) }
      let inFlight = state.imageUploads.compactMap { $0.key != id && $0.value == .uploading ? $0.key : nil }
      state.imageUploads = [:]
      state.imageUploadSent = [:]
      return .merge(
        .merge(inFlight.map { ComposerAttachmentsFeature.cancelImageUpload($0).map(Action.composerAttachments) }),
        sendIfUploadsFinished(&state)
      )
    case let .failure(error):
      let reason = error.statusCode == 413 || error.statusCode == 415 ? error.message : "Couldn’t upload"
      state.imageUploads[id] = .failed(reason)
      if state.sessionComposer.attachments.contains(where: { $0.id == id }) {
        state.sendAfterUploads = nil
        forgetSharedSend(&state)
      }
      haptics.play(.error)
      return scheduleImageUploads(&state)
    }
  }

  @inline(never)
  func discardMedia(_ attachment: OpenCodeOutgoingAttachment, wasUploading: Bool, in state: State) -> Effect<Action> {
    guard state.supportsMediaUpload else { return .none }
    let composer = state.pendingAttachments + (state.parkedComposer?.attachments ?? [])
    if !attachment.data.isEmpty,
       composer.contains(where: { $0.id != attachment.id && $0.mediaHash == nil && $0.data == attachment.data }) {
      return .none
    }
    if let hash = attachment.mediaHash {
      return deleteMediaIfUnreferenced(hash, attempt: 1, settling: false, in: state)
    }
    guard wasUploading, !attachment.data.isEmpty else { return .none }
    let data = attachment.data
    return .run { send in
      let hash = OpenCodeMediaReference.hash(of: data)
      await send(.composerAttachments(.mediaDeletionDue(hash: hash, attempt: 1, settling: true)))
    }
  }

  @inline(never)
  func deleteMediaIfUnreferenced(_ hash: String, attempt: Int, settling: Bool, in state: State) -> Effect<Action> {
    guard !mediaStillReferenced(hash, in: state) else { return .none }
    let server = state.server
    let deleteMedia = openCodeClient.deleteMedia
    let clock = clock
    let delay = Self.mediaDeletionRetryDelay
    return .run { send in
      var deleted = true
      do throws(OpenCodeClientError) {
        try await deleteMedia(server, hash)
      } catch {
        deleted = false
        AppLog.network.notice("Couldn’t delete a removed photo from the server: \(error.logSummary)")
      }
      guard attempt == 1, settling || !deleted else { return }
      try await clock.sleep(for: delay)
      await send(.composerAttachments(.mediaDeletionDue(hash: hash, attempt: 2, settling: false)))
    }
  }

  static let mediaDeletionRetryDelay: Duration = .seconds(5)

  func mediaStillReferenced(_ hash: String, in state: State) -> Bool {
    func holds(_ attachments: [OpenCodeOutgoingAttachment]) -> Bool {
      attachments.contains { $0.mediaHash == hash }
    }
    if holds(state.pendingAttachments) || holds(state.parkedComposer?.attachments ?? [])
      || holds(state.sendingDictation?.draft.attachments ?? [])
      || state.list.items.contains(where: { holds($0.draft.attachments) }) {
      return true
    }
    if state.failedSends.contains(where: { holds($0.pending.attachments) }) { return true }
    let serverKey = state.server.persistenceID
    if undeliveredPrompts.entries(serverKey: serverKey, sessionID: state.session?.id)
      .contains(where: { holds($0.pending.attachments) }) {
      return true
    }
    let lane: PromptOutbox.Lane? = state.session.map { .session($0.id) } ?? state.outboxDraftID.map { .draft($0) }
    if let lane {
      let contents = promptOutbox.contents(serverKey: serverKey, lane: lane)
      if (contents.unsent + contents.admitted).contains(where: { holds($0.attachments) }) { return true }
    }
    if state.queuedInputImages.values.contains(where: { $0.contains { $0.mediaHash == hash } }) { return true }
    return state.items.contains { item in
      guard case let .userImages(_, images) = item else { return false }
      return images.contains { $0.mediaHash == hash }
    }
  }

  func updateAttachment(_ id: UUID, in state: inout State, _ change: (inout OpenCodeOutgoingAttachment) -> Void) {
    if let index = state.pendingAttachments.firstIndex(where: { $0.id == id }) {
      change(&state.pendingAttachments[index])
      return
    }
    if let index = state.parkedComposer?.attachments.firstIndex(where: { $0.id == id }) {
      change(&state.parkedComposer!.attachments[index])
    }
  }

  /// Attachments, uploads, and Location.
  func reduceAttachments(_ state: inout State, _ action: Action, _ passes: inout Bool) -> Effect<Action> {
    switch action {
    case let .composerAttachments(.attachmentAdded(attachment)):
      return appendAttachments([attachment], to: &state)

    case let .composerAttachments(.attachmentLanded(attachment)):
      return appendAttachments([attachment], to: &state, haptic: false)

    case let .composerAttachments(.drawingAdded(attachment, identity)):
      guard state.taskIdentity == identity, state.takesPasteAttachments else { return .none }
      return appendAttachments([attachment], to: &state)

    case .composerAttachments(.attachmentRemoved):
      return sendIfUploadsFinished(&state)

    case let .composerAttachments(.imageUploadProgress(id, sent)):
      guard state.imageUploads[id] == .uploading else { return .none }
      state.imageUploadSent[id] = sent
      return .none

    case let .composerAttachments(.imageUploadFinished(id, result)):
      return imageUploadFinished(id, result, in: &state)

    case let .composerAttachments(.imageDiscarded(attachment, wasUploading)):
      return discardMedia(attachment, wasUploading: wasUploading, in: state)

    case let .composerAttachments(.mediaDeletionDue(hash, attempt, settling)):
      return deleteMediaIfUnreferenced(hash, attempt: attempt, settling: settling, in: state)

    case let .composerAttachments(.imageRetryTapped(id)):
      guard state.imageUploads[id]?.isFailed == true else { return .none }
      haptics.play(.tap)
      state.imageUploads[id] = nil
      return scheduleImageUploads(&state)

    case .composerAttachments(.locationTapped),
         .composerAttachments(.locationResponse(.failure)),
         .composerAttachments(.locationRemoved),
         .composerAttachments(.locationErrorDismissed),
         .composerAttachments(.locationSettingsTapped):
      return .none

    case let .composerAttachments(.filesStaged(files)):
      var effects: [Effect<Action>] = []
      var staged = false
      for file in files {
        // Like desktop, media the model reads natively travels inline.
        if file.mime == AttachmentFileType.pdfMime, file.size <= AttachmentFileType.maxInlineBytes,
           state.currentModelReads("pdf") {
          effects.append(
            ComposerAttachmentsFeature.readInlineFile(file)
              .map(Action.composerAttachments)
          )
          continue
        }
        if var parked = state.parkedComposer {
          parked.files.append(ComposerFileAttachment(file))
          state.parkedComposer = parked
        } else {
          state.pendingFiles.append(ComposerFileAttachment(file))
        }
        effects.append(upload(file.id, in: &state))
        staged = true
      }
      // An inline file ticks as `attachmentAdded` when its bytes are read.
      if staged { haptics.play(.selection) }
      return .merge(effects)

    case .composerAttachments(.queuedUploadsStarted):
      let ids = state.unstartedUploadIDs
      state.unstartedUploadIDs = []
      return .merge(ids.map { upload($0, in: &state) })

    case let .composerAttachments(.fileUploadProgress(id, sent)):
      updateFile(id, in: &state) { file in
        guard file.isUploading else { return }
        file.status = .uploading(sent: sent)
      }
      return .none

    case let .composerAttachments(.fileUploadFinished(id, .success(path))):
      updateFile(id, in: &state) { $0.status = .uploaded(path: path) }
      return sendIfUploadsFinished(&state)

    case let .composerAttachments(.fileUploadFinished(id, .failure(error))):
      if error.isUnsupported {
        let serverID = state.server.persistenceID
        state.$uploadUnsupportedServerIDs.withLock { _ = $0.insert(serverID) }
      }
      updateFile(id, in: &state) { file in
        file.status = .failed(error.isUnsupported ? "Server doesn’t support files" : "Couldn’t upload")
      }
      if state.pendingFiles.contains(where: { $0.id == id })
          || state.parkedComposer?.files.contains(where: { $0.id == id }) == true {
        state.sendAfterUploads = nil
        forgetSharedSend(&state)
      }
      haptics.play(.error)
      return .none

    case let .composerAttachments(.fileRetryTapped(id)):
      guard state.supportsFileUploads,
            let file = (state.pendingFiles + (state.parkedComposer?.files ?? [])).first(where: { $0.id == id }),
            file.isFailed else { return .none }
      haptics.play(.tap)
      return upload(id, in: &state)

    case .composerAttachments(.locationResponse(.success)):
      // Asked for the message: it waits there while the bar answers.
      if state.parkedComposer != nil, let found = state.pendingLocation {
        state.parkedComposer?.location = found
        state.pendingLocation = nil
      }
      return .none

    case let .composerAttachments(.fileRemoved(id)):
      guard let index = state.pendingFiles.firstIndex(where: { $0.id == id }) else { return .none }
      let file = state.pendingFiles.remove(at: index)
      return .merge(
        ComposerAttachmentsFeature.cancelUpload(id, discardURL: file.localURL)
          .map(Action.composerAttachments),
        sendIfUploadsFinished(&state)
      )

    default:
      passes = true
      return .none
    }
  }
}
