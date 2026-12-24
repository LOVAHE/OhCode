import ComposableArchitecture
import Foundation

/// What a session keeps across relaunch besides its composer: the model
/// picked for its next send, and the pending requests' answers in progress.
nonisolated struct PersistedSessionState: Codable, Equatable, Sendable {
  struct RequestAnswers: Codable, Equatable, Sendable {
    var formAnswers: [String: [String: OpenCodeFormValue]] = [:]
    /// The bar's words per request or page (`answerDrafts`).
    var answerDrafts: [String: String] = [:]
    var questionPageIndices: [String: Int] = [:]

    var isEmpty: Bool { formAnswers.isEmpty && answerDrafts.isEmpty && questionPageIndices.isEmpty }
  }

  struct List: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
      var id: UUID
      var text: String
      var attachments: [PersistedComposerState.AttachmentRecord]
      var files: [PersistedComposerState.UploadedFileRecord]
      var location: SharedLocation?
      var chips: [ComposerAutocompleteChip]
    }

    var items: [Item]
    var isOpen: Bool

    init?(_ list: ComposerList) {
      guard !list.items.isEmpty else { return nil }
      isOpen = list.isOpen
      items = list.items.map { item in
        Item(
          id: item.id,
          text: item.draft.text,
          attachments: item.draft.attachments.map(PersistedComposerState.AttachmentRecord.init),
          files: item.draft.files.compactMap(PersistedComposerState.UploadedFileRecord.init),
          location: item.draft.location,
          chips: item.draft.chips
        )
      }
    }
  }

  /// A write: `requests` is nil while the screen knows of no pending
  /// request (not loaded yet, or all answered), which keeps what was saved.
  struct Update: Equatable, Sendable {
    var pendingModel: OpenCodeModelRef?
    var requests: RequestAnswers?
    var list: ComposerList?
  }

  var pendingModel: OpenCodeModelRef?
  var requests = RequestAnswers()
  var list: List?

  var isEmpty: Bool { pendingModel == nil && requests.isEmpty && list == nil }
}

nonisolated struct SessionStateRecord: Codable, Equatable, Sendable {
  var serverID: String
  var sessionID: String
  var state: PersistedSessionState
  var updatedAt: Date
}

nonisolated extension PersistedComposerState {
  /// Returns whether anything changed.
  mutating func applySessionState(
    _ update: PersistedSessionState.Update,
    serverID: String,
    sessionID: String,
    at timestamp: Date
  ) -> Bool {
    var records = sessionStates ?? []
    let index = records.firstIndex { $0.serverID == serverID && $0.sessionID == sessionID }
    let old = index.map { records[$0].state } ?? PersistedSessionState()
    let list = if let updated = update.list { PersistedSessionState.List(updated) } else { old.list }
    let new = PersistedSessionState(pendingModel: update.pendingModel, requests: update.requests ?? old.requests, list: list)
    guard new != old else { return false }
    if let index {
      if new.isEmpty {
        records.remove(at: index)
      } else {
        records[index].state = new
        records[index].updatedAt = timestamp
      }
    } else {
      records.append(SessionStateRecord(serverID: serverID, sessionID: sessionID, state: new, updatedAt: timestamp))
    }
    sessionStates = records.isEmpty ? nil : records
    return true
  }

  mutating func removeSessionStates(where shouldRemove: (SessionStateRecord) -> Bool) -> Bool {
    guard let records = sessionStates, records.contains(where: shouldRemove) else { return false }
    let kept = records.filter { !shouldRemove($0) }
    sessionStates = kept.isEmpty ? nil : kept
    return true
  }
}

extension SessionFeature.State {
  /// `answerDrafts` with the words on the bar now, which are only filed
  /// there when the bar moves to another page or request.
  var answerDraftsIncludingBar: [String: String] {
    var drafts = answerDrafts
    if parkedComposer != nil, let shown = requestDock.answerShownTarget { drafts[shown] = draft }
    return drafts
  }

  var persistedSessionWatch: SessionFeature.PersistedSessionWatch {
    let knowsRequests = !permissionRequests.isEmpty || !formRequests.isEmpty
    return SessionFeature.PersistedSessionWatch(
      serverID: server.persistenceID,
      sessionID: session?.id,
      readsOnView: readsOnView,
      update: .init(
        pendingModel: pendingModel,
        requests: knowsRequests
          ? .init(formAnswers: formAnswers, answerDrafts: answerDraftsIncludingBar, questionPageIndices: questionPageIndices)
          : nil,
        list: hasRestoredList ? list : nil
      )
    )
  }
}

extension SessionFeature {
  struct PersistedSessionWatch: Equatable {
    var serverID: String
    var sessionID: String?
    var readsOnView: Bool
    var update: PersistedSessionState.Update
  }

  func reconcilePersistedSession(from old: PersistedSessionWatch, in state: inout State) -> Effect<Action> {
    let current = state.persistedSessionWatch
    guard current.readsOnView, let sessionID = current.sessionID,
          old.serverID == current.serverID, old.sessionID == sessionID else { return .none }
    composerPersistence.scheduleSessionState(current.serverID, sessionID, current.update)
    return .none
  }

  /// Requests that just arrived take back the answers saved for them
  /// before a relaunch; the bar picks its words up when it docks.
  func restorePersistedAnswers(_ state: inout State) {
    guard state.readsOnView, let sessionID = state.session?.id,
          let saved = composerPersistence.loadSessionState(state.server.persistenceID, sessionID)?.requests,
          !saved.isEmpty else { return }
    for form in state.formRequests where state.formAnswers[form.id] == nil {
      if let answers = saved.formAnswers[form.id] { state.formAnswers[form.id] = answers }
      if state.questionPageIndices[form.id] == nil, let page = saved.questionPageIndices[form.id] {
        state.questionPageIndices[form.id] = page
      }
    }
    guard !state.isAnsweringRequest else { return }
    var drafts = saved.answerDrafts
    SessionFeature.pruneAnswerDrafts(&drafts, to: Set(state.reviewRequestIDs))
    for (key, text) in drafts where state.answerDrafts[key] == nil {
      state.answerDrafts[key] = text
    }
  }
}

extension HomeFeature.State {
  /// After a relaunch a session's waiting model pick comes back with it.
  /// A visit this launch already carries the pick (or its absence).
  func restorePersistedPick(into detail: inout SessionFeature.State) {
    guard let session = detail.session, detail.pendingModel == nil, sessionSnapshots[session.id] == nil else { return }
    @Dependency(\.composerPersistence) var composerPersistence
    guard let pick = composerPersistence.loadSessionState(server.persistenceID, session.id)?.pendingModel,
          pick != session.model,
          detail.models.isEmpty || SessionFeature.catalog(detail.models, offers: pick) else { return }
    detail.currentModel = pick
    detail.pendingModel = pick
  }
}
nonisolated extension OpenCodeDelivery: Codable {}

