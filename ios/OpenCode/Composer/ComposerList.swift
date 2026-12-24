import ComposableArchitecture
import SwiftUI

nonisolated struct ComposerList: Equatable, Sendable {
  struct Item: Equatable, Identifiable, Sendable {
    let id: UUID
    var draft: SessionFeature.State.DraftState

    var preview: OpenCodeQueuedInput {
      let id = id.uuidString
      let images = draft.attachments.filter(\.isImage).map {
        OpenCodeImageAttachment(
          id: $0.id.uuidString, data: $0.data, mediaHash: $0.mediaHash, name: $0.name, mime: $0.mime, byteCount: $0.byteCount
        )
      }
      let input = OpenCodePendingInput(
        id: id,
        text: draft.text,
        delivery: .queue,
        files: draft.files.compactMap(\.reference),
        inlineFiles: SessionFeature.inlineFiles(messageID: id, attachments: draft.attachments)
      )
      return OpenCodeQueuedInput(input: input, images: images)
    }
  }

  var items: [Item] = []
  var isOpen = false
  var insertionIndex: Int?

  mutating func add(_ item: Item) {
    items.insert(item, at: min(insertionIndex ?? items.count, items.count))
    insertionIndex = nil
    isOpen = true
  }

  mutating func remove(_ ids: Set<UUID>) {
    items.removeAll { ids.contains($0.id) }
    insertionIndex = nil
    if items.isEmpty { isOpen = false }
  }

  static func message(of items: [Item]) -> SessionFeature.State.DraftState {
    guard items.count > 1 else { return items.first?.draft ?? .init() }
    var message = SessionFeature.State.DraftState()
    var imageCount = 0
    for (index, item) in items.enumerated() {
      var draft = item.draft
      let names = draft.attachments.compactMap { attachment -> String? in
        guard attachment.isImage else { return attachment.name }
        imageCount += 1
        return "Image \(imageCount)"
      } + draft.files.map(\.name)
      let text = draft.location?.prompt(with: draft.text) ?? draft.text
      let labels = names.map { "[\($0)]" }.joined(separator: " ")
      draft.location = nil
      draft.text = "\(index + 1). " + [text, labels].filter { !$0.isEmpty }.joined(separator: "\n")
      message.append(draft)
    }
    return message
  }
}

nonisolated enum ComposerListAction: Equatable, Sendable {
  case addTapped
  case quoteTapped(String)
  case sendDraftTapped
  case sendAllTapped(withDraft: Bool)
  case itemSendTapped(UUID)
  case itemEditTapped(UUID)
  case itemRemoved(UUID)
  case itemsMoved(IndexSet, Int)

  var sends: Bool {
    switch self {
    case .sendDraftTapped, .sendAllTapped, .itemSendTapped: true
    case .addTapped, .quoteTapped, .itemEditTapped, .itemRemoved, .itemsMoved: false
    }
  }
}

extension SessionFeature.State {
  var offersList: Bool { readsOnView && session != nil }

  var addsToList: Bool {
    list.isOpen && offersList && !isAnsweringRequest && !(isEditingQueuedMessage && isRunning)
  }
}

extension SessionFeature {
  func reduceList(_ state: inout State, _ action: ComposerListAction) -> Effect<Action> {
    switch action {
    case .addTapped:
      return .merge(releaseDictationHold(.sent), addToList(&state))

    case let .quoteTapped(text):
      guard state.offersList else { return .send(.quoteTextTapped(text)) }
      guard let quoted = MarkdownQuote.blockquote(from: text) else { return .none }
      restoreList(&state)
      state.list.add(.init(id: uuid(), draft: .init(text: quoted)))
      haptics.play(.tap)
      return .none

    case .sendDraftTapped:
      return .merge(releaseDictationHold(.sent), sendComposer(delivery: .steer, in: &state))

    case let .sendAllTapped(withDraft):
      guard withDraft, state.hasPromptContent else { return sendList(state.list.items, in: &state) }
      let add = addToList(&state)
      guard !state.hasPromptContent else { return add }
      return .merge(releaseDictationHold(.sent), add, sendList(state.list.items, in: &state))

    case let .itemSendTapped(id):
      return sendList(state.list.items.filter { $0.id == id }, in: &state)

    case let .itemEditTapped(id):
      guard !state.isAnsweringRequest, let index = state.list.items.firstIndex(where: { $0.id == id }) else { return .none }
      let item = state.list.items.remove(at: index)
      state.list.insertionIndex = index
      state.list.isOpen = true
      state.keepAsDraft(item.draft)
      state.composerFocusRequest += 1
      haptics.play(.tap)
      return .none

    case let .itemRemoved(id):
      guard let item = state.list.items.first(where: { $0.id == id }) else { return .none }
      state.list.remove([id])
      haptics.play(.tap)
      return .merge(
        item.draft.attachments.filter { $0.mediaHash != nil }.map { discardMedia($0, wasUploading: false, in: state) }
      )

    case let .itemsMoved(source, destination):
      state.list.items.move(fromOffsets: source, toOffset: destination)
      state.list.insertionIndex = nil
      return .none
    }
  }

  func addToList(_ state: inout State, isDeferred: Bool = false, keepsDictation: Bool = false) -> Effect<Action> {
    state.dictationSendPending = false
    state.listAwaitsUploads = false
    guard state.offersList, !state.isAnsweringRequest, state.hasPromptContent else { return .none }
    let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if Self.commandSource(text: text, attachments: state.pendingAttachments, files: state.pendingFiles, in: state) != nil {
      return sendComposer(delivery: .steer, isDeferred: isDeferred, keepsDictation: keepsDictation, in: &state)
    }
    guard !state.hasFailedUploads else {
      state.sendAfterUploads = nil
      haptics.play(.error)
      return .none
    }
    if !isDeferred { haptics.play(.tap) }
    guard !state.isUploadingFiles else {
      state.sendAfterUploads = .steer
      state.listAwaitsUploads = true
      return .none
    }
    state.sendAfterUploads = nil
    let stopDictating: Effect<Action> = keepsDictation ? .none : stopDictation(&state)
    state.dictationError = nil
    var draft = state.draftState
    draft.text = text
    draft.undoSnapshot = nil
    draft.attachments.removeAll { $0.voiceTranscript != nil }
    state.autocomplete.clearForSend()
    state.draftState = .init()
    state.holdsSharedItems = false
    forgetSharedSend(&state)
    if !draft.isEmpty {
      restoreList(&state)
      state.list.add(.init(id: uuid(), draft: draft))
    }
    return .merge(stopDictating, .cancel(id: CancelID.autocompleteAutoRun))
  }

  func sendList(_ items: [ComposerList.Item], in state: inout State) -> Effect<Action> {
    guard state.offersList, !state.hasPendingRequests, !items.isEmpty else { return .none }
    let list = state.list
    let composer = state.draftState
    state.list.remove(Set(items.map(\.id)))
    state.draftState = ComposerList.message(of: items)
    let send = sendComposer(delivery: .steer, keepsDictation: true, in: &state)
    if !state.draftState.isEmpty { state.list = list }
    state.draftState = composer
    return send
  }

  func restoreList(_ state: inout State) {
    guard !state.hasRestoredList, state.readsOnView, let sessionID = state.session?.id else { return }
    state.list = composerPersistence.loadList(state.server.persistenceID, sessionID)
    state.hasRestoredList = true
  }
}
