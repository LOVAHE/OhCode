import ComposableArchitecture
import Foundation

extension HomeFeature {
  func reduceSubagent(into state: inout State, id: Int, action: SessionFeature.Action) -> Effect<Action> {
    switch action {
    case .browser, _ where action.sendsComposer:
      // The drawer lists the root, which is where the activity shows.
      state.noteScreenSendIfAccepted(detail: state.subagentStack[id: id], action: action, at: now)
      return .none
    case let .modelApplied(sessionID, model):
      state.noteModel(model, sessionID: sessionID)
      state.sessionDetail?.modelApplied(model, sessionID: sessionID)
      return .none
    case let .sessionSheet(.delegate(.compacted(model?))):
      if let sessionID = state.subagentStack[id: id]?.sessionSheet?.sessionID {
        state.noteModel(model, sessionID: sessionID)
        state.sessionDetail?.modelApplied(model, sessionID: sessionID)
      }
      return .none
    case let .viewAcknowledged(sessionID, idle):
      state.noteViewAcknowledged(sessionID: sessionID, idle: idle)
      return .none
    case let .missingFolderMoved(sessionID, _, directory):
      return sessionMoved(&state, sessionID: sessionID, directory: directory)
    case let .delegate(delegate):
      return reduceSessionDetail(into: &state, action: .delegate(delegate))
    default:
      return .none
    }
  }

  func reduceSessionDetail(into state: inout State, action: SessionFeature.Action) -> Effect<Action> {
    switch action {
    case .browser(.askSent), _ where action.sendsComposer:
      // The session reducer has already run: an accepted send cleared the
      // draft and is awaiting its reply. Recents lists roots.
      guard let sessionID = state.noteScreenSendIfAccepted(detail: state.sessionDetail, action: action, at: now) else { return .none }
      if action != .browser(.askSent), let session = state.sessions.first(where: { $0.id == sessionID }) {
        if session.revertMessageID != nil, state.sessionDetail?.session?.id == sessionID,
           state.sessionDetail?.session?.revertMessageID == nil {
          state.noteRevert(sessionID: sessionID, messageID: nil)
        }
        shareInbox.donateSuggestion(state.server.persistenceID, sessionID, session.title)
      }
      return .none

    case let .messageReverted(id, _, _, nil), let .lastMessageUndone(id, _, _, nil), let .redone(id, nil):
      if let session = state.sessionDetail?.session, session.id == id {
        state.noteRevert(sessionID: id, messageID: session.revertMessageID)
      }
      return .none

    case let .viewAcknowledged(sessionID, idle):
      state.noteViewAcknowledged(sessionID: sessionID, idle: idle)
      return .none

    case let .missingFolderMoved(sessionID, _, directory):
      return sessionMoved(&state, sessionID: sessionID, directory: directory)

    case let .familyPicked(sessionID):
      if var detail = state.sessionDetail, detail.session?.id == sessionID,
         let snapshot = state.sessionSnapshots[sessionID],
         snapshot.session.directory == detail.session?.directory {
        snapshot.restoreSessionData(into: &detail)
        // What the reader saw there last time, as reopening it would.
        detail.noteOpening(seen: snapshot.seenItemIDs, unread: snapshot.hasUnseenItems)
        detail.reconcileInvariants()
        state.sessionDetail = detail
      }
      if state.sessionDetail?.readsOnView == true,
         let session = state.sessionDetail?.familySessions.first(where: { $0.id == sessionID }) {
        state.markReadLocally(session)
      }
      return .none

    case .familyResponse(.success):
      state.syncBusyAncestryFromFamily()
      return .none

    case let .familySessionDeleted(sessionID):
      state.syncBusyAncestryFromFamily(deletedSessionID: sessionID)
      return .none

    case .task:
      guard let detail = state.sessionDetail,
            !detail.initialTranscriptRequestIsExternal,
            !detail.initialTranscriptIsFresh,
            let sessionID = detail.session?.id else { return .none }
      return cancelBackgroundTranscriptReads(&state, including: [sessionID])

    case let .refreshRequested(reason) where [.open, .resume, .reconnect].contains(reason):
      let sessionID = state.sessionDetail?.session?.id
      return cancelBackgroundTranscriptReads(&state, including: sessionID.map { [$0] } ?? [])

    // A glance at Control Center (inactive, not background) isn't leaving:
    // the open session's first read carries on until the background.
    case .visibilityChanged(false) where state.sessionDetail.map { $0.isSceneActive || $0.isBackgrounded } ?? true,
         .sceneEnteredBackground:
      guard state.selectedTranscriptFetch != nil else { return .none }
      state.cancelSelectedTranscriptFetch()
      state.sessionDetail?.initialTranscriptRequestIsExternal = false
      state.sessionDetail?.isLoading = false
      return .cancel(id: CancelID.selectedTranscript)

    case .firstContentFrameRendered:
      guard let detail = state.sessionDetail,
            detail.hasRenderedFirstContentFrame,
            let sessionID = detail.session?.id else { return .none }
      let receipt = acknowledgeInitialViewIfReady(&state)
      let shouldPrefetch = detail.initialTranscriptIsFresh
        && sessionID != detail.draftBecameSessionID
        && detail.loadError == nil
      return .merge(receipt, shouldPrefetch ? prefetchTranscripts(state) : .none)

    case let .cachedTailLoaded(visit, requestID, history, window):
      guard let detail = state.sessionDetail, detail.visit == visit, detail.refresh?.id == requestID,
            let session = detail.session, session.id == history.key.sessionID,
            detail.cachedHistory?.token === history.token, let window, !window.items.isEmpty,
            detail.items == window.items else { return .none }
      state.publishTranscript(sessionID: session.id, items: window.items, watermark: detail.transcriptWatermark?.value)
      state.touchCachedTranscript(for: session)
      return .none

    case let .earlierHistoryResponse(sessionID, generation, _, .success(page)):
      guard let detail = state.sessionDetail, detail.session?.id == sessionID,
            detail.earlierHistoryGeneration == generation, !detail.isLoadingEarlier,
            detail.initialTranscriptIsFresh, detail.earlierHistoryError == nil,
            let first = page.items.first, detail.earlierHistoryInsertionID == first.id,
            detail.earlierHistory == (page.next.map { .paging(cursor: $0) } ?? .exhausted) else { return .none }
      let rows = detail.cacheableItems
      if state.transcriptCache[sessionID] == CachedTranscriptSnapshots.restorable(rows) {
        state.persistTranscriptCache(including: sessionID, loaded: rows)
      }
      return .none

    case let .acceptedTranscriptUpdated(sessionID, items):
      if let openID = state.sessionDetail?.session?.id, openID != sessionID { return .none }
      guard !state.wasTranscriptCleared(sessionID) else { return .none }
      let watermark = state.sessionDetail.flatMap { state.cacheWatermark(of: $0) }
      state.publishTranscript(sessionID: sessionID, items: items, watermark: watermark)
      state.persistTranscriptCache(including: sessionID, loaded: items)
      state.syncSeenItemsFromOpenDetail(sessionID: sessionID)
      let receipt = acknowledgeInitialViewIfReady(&state)
      // Defer speculative prefetch until Frame 1 commits whenever the open
      // session is visible on screen (or awaiting its uncached view receipt),
      // while allowing headless reducer refreshes (`!detail.isVisible`) to warm neighbors.
      guard let detail = state.sessionDetail,
            !detail.awaitsInitialViewReceipt,
            detail.hasRenderedFirstContentFrame || !detail.isVisible else { return receipt }
      return .merge(receipt, prefetchTranscripts(state))

    case .newMessagesPassed, .newMessagesFit:
      if let sessionID = state.sessionDetail?.session?.id {
        state.syncSeenItemsFromOpenDetail(sessionID: sessionID)
      }
      return .none

    case let .modelApplied(sessionID, model):
      state.noteModel(model, sessionID: sessionID)
      return .none

    case let .sessionSheet(.delegate(.compacted(model?))):
      if let sessionID = state.sessionDetail?.sessionSheet?.sessionID { state.noteModel(model, sessionID: sessionID) }
      return .none

    case let .sessionCreated(session):
      // The event stream may have listed it already.
      state.sessions.removeAll { $0.id == session.id }
      state.sessions.insert(session, at: 0)
      state.$sessionReadDates.withLock { $0[state.sessionKey(session.id)] = session.updatedAt }
      if state.lastViewedSessionIDs[state.server.persistenceID] != session.id {
        state.$lastViewedSessionIDs.withLock { $0[state.server.persistenceID] = session.id }
      }
      return .none

    case let .delegate(delegate):
      switch delegate {
      case let .openSession(session):
        state.selectTab(.chat)
        state.pendingDeletion = nil
        state.pendingRename = nil
        state.clearSessionCovers()
        if let index = state.sessions.firstIndex(where: { $0.id == session.id }) {
          // The event stream may have listed it before its model was set.
          if let model = session.model { state.sessions[index].model = model }
        } else {
          state.sessions.insert(session, at: 0)
        }
        state.drawerCloseRequests += 1
        return .send(.sessionTapped(session.id))
      case let .openSubagent(session):
        // A Catch Up card swaps its family in place: its swipe is the
        // deck's, so nothing is pushed over it.
        if state.catchUp != nil {
          return .send(.sessionDetail(.presented(.familyPicked(session.id))))
        }
        guard state.topDetail?.session?.id != session.id else { return .none }
        state.pushSubagent(session)
        return cancelBackgroundTranscriptReads(&state, including: [session.id])
      case let .resolveSessionLinks(ids):
        return resolveSessionLinks(ids, into: &state)
      case let .openSessionLink(id):
        return openSessionLink(id, into: &state)
      case let .togglePin(sessionID):
        return .send(.togglePin(sessionID))
      case let .toggleMute(sessionID):
        return .send(.toggleMute(sessionID))
      case let .toggleOpenAtLaunch(sessionID):
        return .send(.toggleOpenAtLaunch(sessionID))
      case let .keepDraft(target, draft):
        state.sharedDrafts[target, default: SharedComposerDraft()].append(draft)
        return .none
      case .sendToRequested:
        return presentSendTo(&state)
      case let .toggleRead(sessionID):
        guard let session = state.sessions.first(where: { $0.id == sessionID }) else { return .none }
        return .send(state.isUnread(session) ? .markRead(sessionID) : .markUnread(sessionID))
      case let .archiveSession(sessionID):
        // The open session stays open, as one archived elsewhere does.
        guard let session = state.sessions.first(where: { $0.id == sessionID }) else { return .none }
        return .send(.archive(.archiveTapped(sessionID: sessionID, title: session.title)))
      case let .deleteSession(sessionID):
        // The sheet already confirmed; the drawer's deletion path does the rest.
        guard let session = state.sessions.first(where: { $0.id == sessionID }) else { return .none }
        state.pendingDeletion = session
        state.deletionError = nil
        return .send(.deleteSessionConfirmed)
      case .reportProblem:
#if APP_STORE
        return .none
#else
        let context = state.problemReportContext
        return .send(.traces(.reportProblemTapped(context, to: state.problemReportDestination(for: context))))
#endif
      }

    default:
      return .none
    }
  }

  /// Sends a pushed subagent's screen what Home sends the session's, to
  /// those `matching` picks: they stay live while covered.
  func forwardToSubagents(
    _ state: State,
    _ action: SessionFeature.Action,
    where matching: (SessionFeature.State) -> Bool = { _ in true }
  ) -> Effect<Action> {
    .merge(state.subagentStack.filter(matching).map { .send(.subagentStack(.element(id: $0.id, action: action))) })
  }

  func forwardToSubagents(_ state: State, sessionID: String, _ action: SessionFeature.Action) -> Effect<Action> {
    forwardToSubagents(state, action) { $0.session?.id == sessionID }
  }

  /// Sends `action` to the root session detail and every pushed subagent
  /// screen matching `matching`.
  func forwardToScreens(
    _ state: State,
    _ action: SessionFeature.Action,
    where matching: (SessionFeature.State) -> Bool = { _ in true }
  ) -> Effect<Action> {
    let pushed = forwardToSubagents(state, action, where: matching)
    guard let detail = state.sessionDetail, matching(detail) else { return pushed }
    return .merge(.send(.sessionDetail(.presented(action))), pushed)
  }

  func forwardToSession(_ state: State, sessionID: String, _ action: SessionFeature.Action) -> Effect<Action> {
    forwardToScreens(state, action) { $0.session?.id == sessionID }
  }

  /// Whether `sessionID` descends from a member of the screen's family by
  /// `parents` without being listed in it.
  static func joinsUnlisted(_ screen: SessionFeature.State, _ sessionID: String, parents: [String: String]) -> Bool {
    let members = Set(screen.familySessions.map(\.id))
    guard !members.contains(sessionID) else { return false }
    var id = sessionID
    var seen: Set<String> = [id]
    while let parent = parents[id], seen.insert(parent).inserted {
      if members.contains(parent) { return true }
      id = parent
    }
    return false
  }

  /// Whether `screen` cares about a family run-state change on `sessionID`:
  /// members of `screen`'s family, sessions descending from it by `parents`,
  /// or unattributed sessions that may belong to any open family until their
  /// ancestry resolves. Known roots and descendants of other families are skipped.
  static func shouldForwardFamilyRunState(
    to screen: SessionFeature.State,
    sessionID: String,
    unattributed: Bool,
    parents: [String: String]
  ) -> Bool {
    guard screen.session != nil else { return false }
    if screen.session?.id == sessionID || screen.familyRootID == sessionID { return true }
    if screen.familySessions.contains(where: { $0.id == sessionID }) { return true }
    if joinsUnlisted(screen, sessionID, parents: parents) { return true }
    return unattributed
  }

  func forwardToSubagentFamilies(_ state: State, member sessionID: String, _ action: SessionFeature.Action) -> Effect<Action> {
    forwardToSubagents(state, action) { $0.familySessions.contains { $0.id == sessionID } }
  }

  func forwardContentBatch(_ state: State, sessionID: String, events: [OpenCodeLiveContentEvent]) -> Effect<Action> {
    let pushed = forwardToSubagents(state, sessionID: sessionID, .contentBatch(sessionID: sessionID, events: events))
    guard state.sessionDetail?.session?.id == sessionID else { return pushed }
    let batchEffect: Effect<Action> = .send(.sessionDetail(.presented(.contentBatch(sessionID: sessionID, events: events))))
    return .merge(batchEffect, pushed)
  }
}
