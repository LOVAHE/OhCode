import ComposableArchitecture
import Foundation

extension HomeFeature {
  func presentSendTo(_ state: inout State) -> Effect<Action> {
    guard state.catchUp == nil, let detail = state.sessionDetail, detail.offersSendTo else { return .none }
    let current = detail.session?.id
    state.sendTo = SendToFeature.State(
      preview: .init(detail.sessionComposer),
      sessions: state.sendToRows.filter { $0.id != current }
    )
    return .none
  }

  func reduceSendTo(into state: inout State, action: PresentationAction<SendToFeature.Action>) -> Effect<Action> {
    guard case let .presented(.delegate(.picked(sessionID))) = action else { return .none }
    state.sendTo = nil
    return moveSharedDraft(to: sessionID, &state)
  }

  func moveSharedDraft(to sessionID: String, _ state: inout State) -> Effect<Action> {
    guard state.catchUp == nil, var detail = state.sessionDetail, detail.offersSendTo,
          detail.session?.id != sessionID,
          state.sessions.contains(where: { $0.id == sessionID }) else { return .none }
    let moved = SharedComposerDraft(moving: detail.sessionComposer)
    detail.setSessionComposer(.init())
    detail.holdsSharedItems = false
    state.sessionDetail = detail
    composerPersistence.clearDraft(state.server.persistenceID, detail.session?.id)
    state.sharedDrafts[.session(sessionID), default: SharedComposerDraft()].append(moved)
    state.shareNavigationTarget = .session(sessionID)
    return .send(.sessionTapped(sessionID))
  }
}

extension SharedComposerDraft {
  init(moving composer: SessionFeature.State.DraftState) {
    self.init(composer: composer)
    let uploaded = composer.files.filter { $0.reference != nil }
    parkedFiles = uploaded
    files = composer.files.filter { $0.reference == nil }.map { file in
      var staged = ComposerStagedFile(id: file.id, name: file.name, mime: file.mime, size: file.size, url: file.localURL)
      staged.poster = file.poster
      staged.videoDuration = file.videoDuration
      return staged
    }
    focusesComposer = true
    fromShare = true
  }
}

extension HomeFeature.State {
  var sendToRows: [SendToFeature.Row] {
    let archiving = archiveStatus.archivedIDs
    let hidden = hiddenSessionIDs
    var seen = Set<String>()
    let roots = sessions.filter {
      $0.parentID == nil && !$0.isArchived && !hidden.contains($0.id) && !archiving.contains($0.id)
        && seen.insert($0.id).inserted
    }
    let byID = Dictionary(roots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let prefix = server.persistenceID + "|"
    var pinnedIDs: [String] = []
    for key in pinnedSessionKeys where key.hasPrefix(prefix) {
      let id = String(key.dropFirst(prefix.count))
      if byID[id] != nil, !pinnedIDs.contains(id) { pinnedIDs.append(id) }
    }
    let pinnedSet = Set(pinnedIDs)
    let pinned = pinnedIDs.compactMap { byID[$0] }
    let recents = roots.filter { !pinnedSet.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
    func row(_ session: OpenCodeSession, isPinned: Bool) -> SendToFeature.Row {
      let project = OpenCodeProject.resolved(for: session, in: projects)
      return SendToFeature.Row(
        id: session.id,
        title: session.title,
        project: project.name.isEmpty ? nil : project,
        updatedAt: session.updatedAt,
        isPinned: isPinned
      )
    }
    return pinned.map { row($0, isPinned: true) } + recents.map { row($0, isPinned: false) }
  }
}
