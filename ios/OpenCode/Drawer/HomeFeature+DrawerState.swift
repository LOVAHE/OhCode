import ComposableArchitecture
import Foundation

extension HomeFeature.State {
  func sessionsByPriority() -> [OpenCodeSession] {
    let busy = busySessionIDs
    func isHot(_ session: OpenCodeSession) -> Bool {
      attentionSessionIDs.contains(session.id) || busy.contains(session.id)
    }
    return sessions.sorted { a, b in
      let aHot = isHot(a), bHot = isHot(b)
      if aHot != bHot { return aHot }
      return a.updatedAt > b.updatedAt
    }
  }

  /// Where the first computer's ready session starts: its most recently
  /// used project, never the home folder or root sessions fall back to.
  var firstSessionProject: OpenCodeProject? {
    projectsByRecency.first { !$0.isHomeFolder }
  }

  /// Root sessions only: subagents' sessions are kept for their family's
  /// activity but open from their parent, as on desktop. Archived sessions
  /// stay out of every list.
  /// Searching adds the server's matches from every session; results of an
  /// earlier query show only while they still match. Hidden sessions show
  /// only while searching.
  var visibleSessions: [OpenCodeSession] {
    // Archives in flight leave at once (`SessionArchiveFeature.Status.archivedIDs`).
    let archiving = archiveStatus.archivedIDs
    guard !search.isEmpty else {
      let hidden = hiddenSessionIDs
      return sessions.filter {
        $0.parentID == nil && !$0.isArchived && (hidden.isEmpty || !hidden.contains($0.id))
          && (archiving.isEmpty || !archiving.contains($0.id))
      }
    }
    let local = sessions.filter {
      $0.parentID == nil && !$0.isArchived && (archiving.isEmpty || !archiving.contains($0.id))
        && $0.title.localizedCaseInsensitiveContains(search)
    }
    guard let found = sessionPages.search, !found.results.isEmpty else { return local }
    let current = found.query == search.trimmingCharacters(in: .whitespacesAndNewlines)
    let known = Set(sessions.map(\.id))
    let extra = found.results.filter { result in
      !known.contains(result.id) && result.parentID == nil && !result.isArchived && !recentlyDeletedIDs.contains(result.id)
        && !archiving.contains(result.id)
        && (current || result.title.localizedCaseInsensitiveContains(search))
    }
    return local + extra
  }

  /// This server's hidden sessions by ID, worked out once for a loop over
  /// the sessions rather than a key built per session.
  var hiddenSessionIDs: Set<String> {
    let hidden = hiddenSessionKeys
    guard !hidden.isEmpty else { return [] }
    let prefix = server.persistenceID + "|"
    return Set(hidden.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
  }

  var pinnedSessions: [OpenCodeSession] { drawerSessions.pinned }

  var recentSessions: [OpenCodeSession] { drawerSessions.recents }

  var drawerSessions: (pinned: [OpenCodeSession], recents: [OpenCodeSession]) {
    let results = drawerResults
    return (results.pinned, results.recents)
  }

  struct DrawerResults: Equatable {
    var pinned: [OpenCodeSession]
    var recents: [OpenCodeSession]
    var contentHits: [String: SessionContentHit] = [:]
  }

  /// Pinned (in pin order) and Recents (newest first), from one pass over
  /// `visibleSessions`: the drawer's list builds both on every change.
  /// Searching, each lists the title matches first, then the sessions whose
  /// cached messages match.
  var drawerResults: DrawerResults {
    let visible = visibleSessions
    let prefix = server.persistenceID + "|"
    // This server's pins, by session ID, in order.
    let pinnedIDs = pinnedSessionKeys.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil }
    func split(_ sessions: [OpenCodeSession]) -> (pinned: [OpenCodeSession], recents: [OpenCodeSession]) {
      guard !pinnedIDs.isEmpty else { return ([], sessions.sorted { $0.updatedAt > $1.updatedAt }) }
      let pinnedSet = Set(pinnedIDs)
      var byID: [String: OpenCodeSession] = [:]
      var recents: [OpenCodeSession] = []
      for session in sessions {
        if pinnedSet.contains(session.id) {
          if byID[session.id] == nil { byID[session.id] = session }
        } else {
          recents.append(session)
        }
      }
      return (pinnedIDs.compactMap { byID[$0] }, recents.sorted { $0.updatedAt > $1.updatedAt })
    }
    let hits = contentSearchResults
    guard !hits.isEmpty else {
      let listed = split(visible)
      return DrawerResults(pinned: listed.pinned, recents: listed.recents)
    }
    var titled = Set(visible.map(\.id))
    var byTitle = visible
    var byContent: [OpenCodeSession] = []
    var contentHits: [String: SessionContentHit] = [:]
    for hit in hits where !titled.contains(hit.session.id) {
      titled.insert(hit.session.id)
      contentHits[hit.session.id] = hit
      if hit.deletedOnServer, hit.titleMatches {
        byTitle.append(hit.session)
      } else {
        byContent.append(hit.session)
      }
    }
    let title = split(byTitle)
    let content = split(byContent)
    return DrawerResults(
      pinned: title.pinned + content.pinned,
      recents: title.recents + content.recents,
      contentHits: contentHits
    )
  }

  var contentSearchResults: [SessionContentHit] {
    guard !search.isEmpty, let content = sessionPages.content, !content.hits.isEmpty else { return [] }
    let query = SessionContentMatcher.normalized(search)
    let current = content.query == query
    let archiving = archiveStatus.archivedIDs
    let listed = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return content.hits.compactMap { found in
      var hit = found
      if let session = listed[hit.session.id] {
        hit.session = session
        hit.deletedOnServer = false
      }
      let id = hit.session.id
      guard hit.session.parentID == nil, !hit.session.isArchived, !archiving.contains(id),
            !recentlyDeletedIDs.contains(id), hit.snippet != nil || hit.deletedOnServer,
            current || hit.stillMatches(query) else { return nil }
      return hit
    }
  }

  func contentSearchStamp() -> [ObjectIdentifier] {
    guard !LabTranscriptDiskCache.isDisabled else { return [] }
    let serverID = server.persistenceID
    return cachedTranscriptSnapshots.entries.compactMap { entry in
      entry.serverID == serverID && (!entry.isLoaded || !entry.items.isEmpty) ? ObjectIdentifier(entry.encodingToken) : nil
    }
  }

  func contentSearchSources() -> [SessionContentSource] {
    guard !LabTranscriptDiskCache.isDisabled else { return [] }
    let serverID = server.persistenceID
    let listed = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return cachedTranscriptSnapshots.entries.compactMap { entry in
      guard entry.serverID == serverID, !entry.isLoaded || !entry.items.isEmpty,
            let session = listed[entry.sessionID] ?? entry.session else { return nil }
      return SessionContentSource(
        session: session,
        deletedOnServer: listed[entry.sessionID] == nil && entry.deletedOnServerAt != nil,
        token: entry.encodingToken,
        items: entry.items,
        loadsFromDisk: !entry.isLoaded
      )
    }
  }

  /// Waiting sessions first, then newest.
  var catchUpSessions: [OpenCodeSession] { catchUpSessions(statusSnapshot()) }

  private func catchUpSessions(_ status: StatusSnapshot) -> [OpenCodeSession] {
    let attention = status.attention
    let archiving = archiveStatus.archivedIDs
    return sessions.filter { session in
      session.archivedMilliseconds == nil && !archiving.contains(session.id) && status.needsCatchUp(session)
    }.sorted { a, b in
      let aWaiting = attention.contains(a.id), bWaiting = attention.contains(b.id)
      if aWaiting != bWaiting { return aWaiting }
      return a.updatedAt > b.updatedAt
    }
  }

  /// Back to the session Catch Up was opened from, with the composer it
  /// set aside (or a draft).
  mutating func returnFromCatchUp() {
    guard let catchUp = catchUpState.consumeExitingStack() ?? catchUp else { return }
    self.catchUp = nil
    parkDraft(catchUp.returnComposer, for: catchUp.composerTargetSessionID)
    if let id = catchUp.returnSessionID, let session = sessions.first(where: { $0.id == id }) {
      sessionDetail = makeDetail(for: session, cachedItems: cachedTranscriptItems(for: session), reason: "you left Catch Up")
    } else {
      sessionDetail = makeDraft(reason: "you left Catch Up")
    }
    absorbSharedDrafts()
  }

  /// Leaving Catch Up any way but Exit: the composer it set aside goes
  /// back to its own session, waiting there like a shared item.
  mutating func leaveCatchUp() {
    guard let catchUp else { return }
    self.catchUp = nil
    parkDraft(catchUp.returnComposer, for: catchUp.composerTargetSessionID)
  }

  /// Opens the stack's top card without marking it read: reading is the
  /// reader's swipe, not the card appearing.
  @discardableResult
  mutating func openCatchUpCard() -> Bool {
    guard let id = catchUp?.queue.first,
          sessionDetail?.familyRootID != id || sessionDetail?.readsOnView != false,
          let session = sessions.first(where: { $0.id == id }) else { return false }
    let changedSession = sessionDetail?.session?.id != id
    var detail = makeDetail(for: session, cachedItems: cachedTranscriptItems(for: session), reason: "you opened it from Catch Up")
    detail.readsOnView = false
    detail.catchUpOpeningSeen = detail.newMessagesBaseline
    sessionDetail = detail
    return changedSession
  }

  /// Follows reads, answers, and new activity from any device. The open
  /// card stays until the reader moves it along.
  mutating func reconcileCatchUp() {
    guard var catchUp else { return }
    let status = statusSnapshot()
    let attention = status.attention
    let archiving = archiveStatus.archivedIDs
    let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    catchUp.syncQueue(
      sessionsByID: byID,
      candidates: catchUpSessions(status),
      needsCatchUp: { !archiving.contains($0.id) && status.needsCatchUp($0) },
      needsAttention: { attention.contains($0) }
    )
    guard catchUp != self.catchUp else { return }
    self.catchUp = catchUp
    openCatchUpCard()
  }

  mutating func cancelSelectedTranscriptFetch() {
    selectedTranscriptFetch?.preflight?.cancel()
    selectedTranscriptFetch = nil
  }

  mutating func markUnreadLocally(_ session: OpenCodeSession) {
    if sessionDetail?.session?.id == session.id { sessionDetail?.awaitsInitialViewReceipt = false }
    markAllReceipts[session.id] = nil
    locallyViewedMilliseconds[session.id] = nil
    pendingOpenReadState[session.id] = nil
    unopenedSeen[session.id] = nil
    if sessionSnapshots[session.id] != nil {
      sessionSnapshots[session.id]?.seenItemIDs = []
      sessionSnapshots[session.id]?.hasUnseenItems = true
    }
    clearSeenWatermark(for: session.id)
    $sessionReadDates.withLock { $0[sessionKey(session.id)] = session.updatedAt.addingTimeInterval(-1) }
    if session.idleMilliseconds != nil {
      $manuallyUnreadSessionKeys.withLock { _ = $0.insert(sessionKey(session.id)) }
    }
  }

  func readBackup(_ session: OpenCodeSession, idle: Int64) -> HomeFeature.ReadBackup {
    let key = sessionKey(session.id)
    return HomeFeature.ReadBackup(
      idle: idle,
      viewedMilliseconds: sessions.first(where: { $0.id == session.id })?.viewedMilliseconds,
      locallyViewedMilliseconds: locallyViewedMilliseconds[session.id],
      readDate: sessionReadDates[key],
      wasManuallyUnread: manuallyUnreadSessionKeys.contains(key)
    )
  }

  /// Undoes `markReadLocally` for a receipt the server refused.
  mutating func restoreRead(_ sessionID: String, from backup: HomeFeature.ReadBackup) {
    let key = sessionKey(sessionID)
    if let index = sessions.firstIndex(where: { $0.id == sessionID }),
       sessions[index].viewedMilliseconds == max(backup.viewedMilliseconds ?? 0, backup.idle) {
      sessions[index].viewedMilliseconds = backup.viewedMilliseconds
    }
    locallyViewedMilliseconds[sessionID] = backup.locallyViewedMilliseconds
    $sessionReadDates.withLock { $0[key] = backup.readDate }
    if backup.wasManuallyUnread {
      $manuallyUnreadSessionKeys.withLock { _ = $0.insert(key) }
    }
  }

  mutating func noteViewAcknowledged(sessionID: String, idle: Int64) {
    if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
      let next = max(sessions[index].viewedMilliseconds ?? 0, idle)
      if sessions[index].viewedMilliseconds != next {
        sessions[index].viewedMilliseconds = next
      }
    }
    let key = sessionKey(sessionID)
    if manuallyUnreadSessionKeys.contains(key) {
      $manuallyUnreadSessionKeys.withLock { _ = $0.remove(key) }
    }
  }

  func sessionKey(_ id: String) -> String { "\(server.persistenceID)|\(id)" }
  func isPinned(_ id: String) -> Bool { pinnedSessionKeys.contains(sessionKey(id)) }
  func isMuted(_ id: String) -> Bool { statusSnapshot().isMuted(id) }
  func isHidden(_ id: String) -> Bool { hiddenSessionKeys.contains(sessionKey(id)) }
  /// One implementation, in `StatusSnapshot`, so the drawer's bulk loops and
  /// a single question here can't drift (`statusSnapshot()` reads `@Shared`
  /// and `busySessionIDs` once).
  func isUnread(_ session: OpenCodeSession) -> Bool {
    statusSnapshot().isUnread(session)
  }

  func hasUnreadWatermark(_ session: OpenCodeSession) -> Bool {
    let key = sessionKey(session.id)
    if manuallyUnreadSessionKeys.contains(key) { return true }
    if let idle = session.idleMilliseconds {
      return idle > (session.viewedMilliseconds ?? -1)
    }
    if let readDate = sessionReadDates[key] {
      return readDate < session.updatedAt
    }
    return false
  }

  func unseenCutoffMilliseconds(for session: OpenCodeSession, wasUnread: Bool) -> Int64? {
    let key = sessionKey(session.id)
    guard !manuallyUnreadSessionKeys.contains(key),
          let viewed = sessions.first(where: { $0.id == session.id })?.viewedMilliseconds ?? session.viewedMilliseconds,
          viewed > 0 else { return nil }
    if let idle = sessions.first(where: { $0.id == session.id })?.idleMilliseconds ?? session.idleMilliseconds {
      guard viewed < idle || !wasUnread else { return nil }
    }
    return viewed
  }

  struct OpeningParameters: Equatable, Sendable {
    var seen: Set<String>?
    var viewedMilliseconds: Int64?
    var unread: Bool
  }

  func openingParameters(for session: OpenCodeSession, pending: PendingOpenReadState? = nil) -> OpeningParameters {
    let snapshot = sessionSnapshots[session.id]
    let serverViewed = pending != nil
      ? pending?.viewedMilliseconds
      : unseenCutoffMilliseconds(for: session, wasUnread: false)
    let snapshotSeen = snapshot?.seenItemIDs
    let unopened = unopenedSeen[session.id]
    let persisted = sessionSeenWatermarks[sessionKey(session.id)]
    let persistedIsStale = if let persisted, let serverViewed {
      persisted.isOlder(thanServerViewed: serverViewed)
    } else {
      false
    }
    let activePersisted = persistedIsStale ? nil : persisted
    let persistedHasUnseen = activePersisted?.acknowledgedViewedMilliseconds != nil
    let wasUnread = (pending?.wasUnread ?? hasUnreadWatermark(session))
      || snapshot?.hasUnseenItems == true
      || persistedHasUnseen
    let persistedSeen: Set<String>? = if let itemID = activePersisted?.itemID {
      [itemID]
    } else {
      nil
    }
    let viewedMilliseconds: Int64? = if wasUnread {
      if persistedHasUnseen {
        activePersisted?.viewedMilliseconds
      } else if let localViewed = activePersisted?.viewedMilliseconds {
        max(serverViewed ?? 0, localViewed)
      } else {
        serverViewed
      }
    } else {
      nil
    }
    let seen: Set<String>? = if let snapshotSeen, !snapshotSeen.isEmpty || snapshot?.hasUnseenItems == true {
      snapshotSeen
    } else if let unopened, !unopened.isEmpty {
      unopened
    } else if let persistedSeen, !persistedSeen.isEmpty {
      persistedSeen
    } else {
      nil
    }
    return OpeningParameters(
      seen: seen,
      viewedMilliseconds: viewedMilliseconds,
      unread: wasUnread
    )
  }

  func applyOpening(for session: OpenCodeSession, pending: PendingOpenReadState? = nil, to detail: inout SessionFeature.State) {
    let opening = openingParameters(for: session, pending: pending)
    detail.noteOpening(
      seen: opening.seen,
      viewedMilliseconds: opening.viewedMilliseconds,
      unread: opening.unread
    )
  }

  mutating func setSeenWatermark(_ watermark: SessionSeenWatermark, for sessionID: String) {
    let key = sessionKey(sessionID)
    guard sessionSeenWatermarks[key] != watermark || sessionSeenWatermarks.order.last != key else { return }
    $sessionSeenWatermarks.withLock { $0.set(watermark, for: key) }
  }

  mutating func clearSeenWatermark(for sessionID: String) {
    let key = sessionKey(sessionID)
    guard sessionSeenWatermarks[key] != nil else { return }
    $sessionSeenWatermarks.withLock { $0.removeValue(forKey: key) }
  }

  /// Clears any unseen baseline when a session is marked read from outside
  /// (the drawer, Catch Up, or another device's `session.viewed`).
  mutating func clearUnseenBaseline(for sessionID: String) {
    pendingOpenReadState[sessionID] = nil
    unopenedSeen[sessionID] = nil
    let items = (sessionDetail?.session?.id == sessionID ? sessionDetail?.items : nil)
      ?? transcriptCache[sessionID]
    let cachedIDs = items.map { Set($0.map(\.id)) }
    if sessionSnapshots[sessionID] != nil {
      sessionSnapshots[sessionID]?.seenItemIDs = cachedIDs ?? []
      sessionSnapshots[sessionID]?.hasUnseenItems = false
    }
    let lastCachedID = items?.last(where: { !$0.id.hasPrefix("info-") })?.id
      ?? items?.last?.id
    let session = sessions.first { $0.id == sessionID }
    let viewed = max(
      locallyViewedMilliseconds[sessionID] ?? 0,
      session?.viewedMilliseconds ?? 0,
      session?.idleMilliseconds ?? 0
    )
    let viewedMS = viewed > 0 ? viewed : nil
    if lastCachedID != nil || viewedMS != nil {
      setSeenWatermark(SessionSeenWatermark(itemID: lastCachedID, viewedMilliseconds: viewedMS), for: sessionID)
    } else {
      clearSeenWatermark(for: sessionID)
    }
    if sessionDetail?.session?.id == sessionID, sessionDetail?.readsOnView == true {
      sessionDetail?.noteOwnSend()
    }
    for id in subagentStack.ids where subagentStack[id: id]?.session?.id == sessionID && subagentStack[id: id]?.readsOnView == true {
      subagentStack[id: id]?.noteOwnSend()
    }
  }

  mutating func syncSeenItemsFromOpenDetail(sessionID: String) {
    guard let detail = sessionDetail, detail.session?.id == sessionID else { return }
    syncSeenWatermark(from: detail, sessionID: sessionID)
  }

  mutating func syncSeenWatermark(from detail: SessionFeature.State, sessionID: String) {
    guard detail.readsOnView, !detail.awaitsInitialViewReceipt else { return }
    let sessionViewed = max(
      locallyViewedMilliseconds[sessionID] ?? 0,
      detail.viewedIdle[sessionID] ?? 0,
      sessions.first(where: { $0.id == sessionID })?.viewedMilliseconds ?? 0,
      detail.session?.viewedMilliseconds ?? 0,
      detail.session?.idleMilliseconds ?? 0
    )
    let sessionViewedMS = sessionViewed > 0 ? sessionViewed : nil
    let lastSeenID: String?
    let viewedMS: Int64?
    let acknowledgedMS: Int64?
    if let mark = detail.newMessages,
       let index = detail.items.firstIndex(where: { $0.id == mark.itemID }) {
      let seenSlice = detail.items[..<index]
      lastSeenID = seenSlice.last(where: { !$0.id.hasPrefix("info-") })?.id ?? seenSlice.last?.id
      viewedMS = detail.newMessagesBaselineTimestamp
      acknowledgedMS = sessionViewedMS
    } else if let baseline = detail.newMessagesBaseline,
              !baseline.isEmpty || detail.newMessagesUnread || detail.newMessagesBaselineTimestamp != nil || detail.isTranscriptCovered || detail.isBackgrounded || detail.items.isEmpty {
      let seen = baseline.union(detail.newMessagesWatched)
      lastSeenID = detail.items.last(where: { seen.contains($0.id) && !$0.id.hasPrefix("info-") })?.id
        ?? detail.items.last(where: { seen.contains($0.id) })?.id
        ?? seen.max()
      let hasUnseen = detail.newMessagesUnread
        || detail.newMessagesBaselineTimestamp != nil
        || NewMessagesMark.firstUnseen(
          in: detail.items,
          seen: seen,
          watched: detail.newMessagesWatched,
          viewedMilliseconds: detail.newMessagesBaselineTimestamp,
          unread: detail.newMessagesUnread
        ) != nil
      viewedMS = hasUnseen ? detail.newMessagesBaselineTimestamp : sessionViewedMS
      acknowledgedMS = hasUnseen ? sessionViewedMS : nil
    } else {
      lastSeenID = detail.items.last(where: { !$0.id.hasPrefix("info-") })?.id ?? detail.items.last?.id
      viewedMS = sessionViewedMS
      acknowledgedMS = nil
    }
    guard lastSeenID != nil || viewedMS != nil || acknowledgedMS != nil else { return }
    setSeenWatermark(
      SessionSeenWatermark(
        itemID: lastSeenID,
        viewedMilliseconds: viewedMS,
        acknowledgedViewedMilliseconds: acknowledgedMS
      ),
      for: sessionID
    )
  }

  /// Moves a session to the top of Recents the moment the reader sends,
  /// rather than when the next list refresh carries the server's time. The
  /// reader's own send must not make the chat look unread.
  mutating func noteLocalActivity(sessionID: String, at date: Date) {
    guard let index = sessions.firstIndex(where: { $0.id == sessionID }), sessions[index].updatedAt < date else { return }
    let serverUpdatedAt = localActivity[sessionID]?.serverUpdatedAt ?? sessions[index].updatedAt
    localActivity[sessionID] = .init(serverUpdatedAt: serverUpdatedAt, sentAt: date)
    sessions[index].updatedAt = date
    $sessionReadDates.withLock { $0[sessionKey(sessionID)] = date }
  }

  mutating func markReadLocally(_ session: OpenCodeSession) {
    if sessionDetail?.session?.id != session.id,
       pendingOpenReadState[session.id] == nil {
      let current = sessions.first(where: { $0.id == session.id }) ?? session
      let wasUnread = hasUnreadWatermark(current)
      let viewed = unseenCutoffMilliseconds(for: current, wasUnread: false)
      pendingOpenReadState[session.id] = PendingOpenReadState(
        viewedMilliseconds: viewed,
        wasUnread: wasUnread
      )
    }
    let key = sessionKey(session.id)
    if markAllReceipts[session.id] != nil { markAllReceipts[session.id] = nil }
    if let index = sessions.firstIndex(where: { $0.id == session.id }),
       let idle = session.idleMilliseconds {
      let viewed = max(sessions[index].viewedMilliseconds ?? 0, idle)
      if sessions[index].viewedMilliseconds != viewed {
        sessions[index].viewedMilliseconds = viewed
      }
      let localViewed = max(locallyViewedMilliseconds[session.id] ?? 0, idle)
      if locallyViewedMilliseconds[session.id] != localViewed {
        locallyViewedMilliseconds[session.id] = localViewed
      }
    }
    if sessionReadDates[key] != session.updatedAt {
      $sessionReadDates.withLock { $0[key] = session.updatedAt }
    }
    if manuallyUnreadSessionKeys.contains(key) {
      $manuallyUnreadSessionKeys.withLock { _ = $0.remove(key) }
    }
  }

  /// Forgets a session the server has deleted: its row and every
  /// phone-local record keyed by it.
  mutating func purgeSession(_ sessionID: String) {
    if pendingRename?.sessionID == sessionID { pendingRename = nil }
    sessions.removeAll { $0.id == sessionID }
    sessionPages.search?.results.removeAll { $0.id == sessionID }
    if let index = sessionPages.content?.hits.firstIndex(where: { $0.session.id == sessionID }) {
      sessionPages.content?.hits[index].deletedOnServer = true
    }
    sessionPages.adoptedIDs.remove(sessionID)
    markGone(sessionID)
    archiveStatus.archived.remove(sessionID)
    activeSessionIDs.remove(sessionID)
    activeSessionParents[sessionID] = nil
    attentionSessionIDs.remove(sessionID)
    runChangesDuringRefresh[sessionID] = nil
    locallyViewedMilliseconds[sessionID] = nil
    pendingOpenReadState[sessionID] = nil
    unopenedSeen[sessionID] = nil
    localActivity[sessionID] = nil
    transcriptCache[sessionID] = nil
    backgroundTranscriptReads.removeValue(forKey: sessionID)?.cancel()
    dirtyCachedTranscriptIDs.removeAll { $0 == sessionID }
    transcriptReadAt[sessionID] = nil
    sessionSnapshots[sessionID] = nil
    for id in sessionSnapshots.keys {
      sessionSnapshots[id]?.family.removeAll { $0.id == sessionID }
      // A deleted subagent's requests leave the cached family too.
      sessionSnapshots[id]?.pruneRequests { $0.sessionID == sessionID }
    }
    sessionSnapshotOrder.removeAll { $0 == sessionID }
    let serverID = server.persistenceID
    @Dependency(\.homeSnapshotDate) var snapshotDate
    let deletedAt = snapshotDate.now
    var cached = cachedTranscriptSnapshots
    if cached.markDeletedOnServer(serverID: serverID, sessionID: sessionID, at: deletedAt) {
      $cachedTranscriptSnapshots.withLock { $0 = cached }
    }
    purgePersistedComposer(sessionID: sessionID)
    let key = sessionKey(sessionID)
    if pinnedSessionKeys.contains(key) { $pinnedSessionKeys.withLock { $0.removeAll { $0 == key } } }
    $sessionReadDates.withLock { $0[key] = nil }
    clearSeenWatermark(for: sessionID)
    $manuallyUnreadSessionKeys.withLock { _ = $0.remove(key) }
    if mutedSessionKeys.contains(key) { $mutedSessionKeys.withLock { _ = $0.remove(key) } }
    if hiddenSessionKeys.contains(key) { $hiddenSessionKeys.withLock { _ = $0.remove(key) } }
    if lastViewedSessionIDs[serverID] == sessionID {
      $lastViewedSessionIDs.withLock { $0[serverID] = nil }
    }
    if isOpenAtLaunch(sessionID) { setOpenAtLaunch(openAtLaunch.base.choice) }
  }

  nonisolated enum Indicator: Equatable, Sendable {
    case attention, running, unread, none

    /// The gauntlet pairs fixture actions with these names; unread and none
    /// are both "idle" because a finished run reads either way.
    var labMarkName: String {
      switch self {
      case .attention: "attention"
      case .running: "running"
      case .unread, .none: "idle"
      }
    }
  }

  /// Snapshots `@Shared` read/mute state and `busySessionIDs` once for bulk
  /// loops over `sessions` (drawer rendering, indicators, Catch Up, notices).
  nonisolated struct StatusSnapshot: Equatable, Sendable {
    var serverID: String
    var showsActivity: Bool
    var busy: Set<String>
    var attention: Set<String>
    var mutedKeys: Set<String>
    var manuallyUnreadKeys: Set<String>
    var readDates: [String: Date]

    func key(_ id: String) -> String { "\(serverID)|\(id)" }

    func isMuted(_ id: String) -> Bool {
      !mutedKeys.isEmpty && mutedKeys.contains(key(id))
    }

    func isUnread(_ session: OpenCodeSession) -> Bool {
      if !manuallyUnreadKeys.isEmpty, manuallyUnreadKeys.contains(key(session.id)) { return true }
      if let idle = session.idleMilliseconds {
        return idle > (session.viewedMilliseconds ?? -1)
      }
      return readDates[key(session.id)].map { $0 < session.updatedAt } ?? true
    }

    func indicator(for session: OpenCodeSession) -> Indicator {
      guard showsActivity else { return .none }
      if attention.contains(session.id) { return .attention }
      if busy.contains(session.id) { return .running }
      // A muted session's read state is kept, just never shown.
      if isUnread(session), !isMuted(session.id) { return .unread }
      return .none
    }

    /// Idle with something new, or waiting on the reader. Running sessions
    /// join once they finish. Muted and archived sessions never do, and a
    /// subagent's session never does: it reaches the reader from its parent,
    /// which a pending request inside it already lights (`attentionSessionIDs`
    /// holds family roots).
    func needsCatchUp(_ session: OpenCodeSession) -> Bool {
      guard session.parentID == nil, !session.isArchived, !isMuted(session.id) else { return false }
      return switch indicator(for: session) {
      case .attention, .unread: true
      case .running, .none: false
      }
    }
  }

  func statusSnapshot(busy: Set<String>? = nil) -> StatusSnapshot {
    // Reconnecting keeps the last-known state on screen while it is fresh
    // (live within `lastKnownActivityLifetime`), so a routine reconnect or a
    // quick relaunch doesn't blank every row. Older state, or an outage,
    // has nothing trustworthy to show.
    StatusSnapshot(
      serverID: server.persistenceID,
      showsActivity: isConnected || (connectionStatus == .reconnecting && lastKnownActivityDeadline != nil),
      busy: busy ?? busySessionIDs,
      attention: attentionSessionIDs,
      mutedKeys: mutedSessionKeys,
      manuallyUnreadKeys: manuallyUnreadSessionKeys,
      readDates: sessionReadDates
    )
  }

  func indicator(for session: OpenCodeSession) -> Indicator {
    statusSnapshot().indicator(for: session)
  }

  var sessionIndicators: [String: Indicator] {
    let status = statusSnapshot()
    return Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, status.indicator(for: $0)) })
  }

  var canShowInAppNotice: Bool {
    sessionDetail?.isVisible == true
      && sessionDetail?.isSceneActive == true
      && !connection.isInBackground
      && showsDrawerLabel
      && !isDrawerOpen
      && catchUp == nil
      && (!coversSessionWithPage || isTabDrawerButtonVisible)
  }

  /// The open session and its family's root.
  var openSessionIDs: Set<String> {
    Set([sessionDetail?.session?.id, sessionDetail?.familyRootID].compactMap { $0 })
  }

  var noticeExcludedSessionIDs: Set<String> {
    coversSessionWithPage ? [] : openSessionIDs
  }

  /// Every session with a screen, the open one and each pushed subagent:
  /// the event stream keeps all of their deltas under load.
  var streamFocusSessionIDs: Set<String> {
    Set([sessionDetail?.session?.id].compactMap { $0 } + subagentStack.compactMap { $0.session?.id })
  }

  /// The drawer button's dot: whether any session besides the open one
  /// needs input or is unread. Muted sessions never light it.
  func drawerBadge(excluding openID: String?) -> DrawerBadge? {
    guard isConnected || (connectionStatus == .reconnecting && lastKnownActivityDeadline != nil) else {
      return nil
    }
    let status = statusSnapshot()
    var unreadCandidateIDs: [String] = []
    for session in sessions where session.id != openID && !session.isArchived && !status.isMuted(session.id) {
      if status.attention.contains(session.id) { return .attention }
      if status.isUnread(session) { unreadCandidateIDs.append(session.id) }
    }
    guard !unreadCandidateIDs.isEmpty else { return nil }
    let busy = busySessionIDs
    return unreadCandidateIDs.contains { !busy.contains($0) } ? .unread : nil
  }

  /// Records local activity on the family root when `action` was an accepted
  /// send on `detail` (composer emptied and awaiting reply); returns the root
  /// ID. Mid-run `isAwaitingReply` is already true, so a send still waiting
  /// on uploads (files left in the composer) or an answer to a docked request
  /// must not count.
  @discardableResult
  mutating func noteScreenSendIfAccepted(
    detail: SessionFeature.State?,
    action: SessionFeature.Action,
    at date: @autoclosure () -> Date
  ) -> String? {
    guard let detail, detail.isAwaitingReply,
          action == .browser(.askSent)
            ? detail.browser.askDraft.isEmpty
            : action.sendsComposer && !detail.hasPromptContent && !detail.isAnsweringRequest,
          let rootID = sessionDetail?.familyRootID ?? sessionDetail?.session?.id ?? detail.familyRootID ?? detail.session?.id
    else { return nil }
    noteLocalActivity(sessionID: rootID, at: date())
    return rootID
  }

  mutating func noteRevert(sessionID: String, messageID: String?) {
    revertChangesDuringRefresh.insert(sessionID)
    if let index = sessions.firstIndex(where: { $0.id == sessionID }), sessions[index].revertMessageID != messageID {
      sessions[index].revertMessageID = messageID
    }
    if let snapshot = sessionSnapshots[sessionID], snapshot.session.revertMessageID != messageID {
      sessionSnapshots[sessionID]?.session.revertMessageID = messageID
    }
  }

  mutating func invalidateSnapshotFamilyReads(
    where matching: (SessionFeature.SwitchSnapshot) -> Bool = { _ in true }
  ) {
    for id in sessionSnapshots.keys
    where sessionSnapshots[id]?.familyReadAt != nil && sessionSnapshots[id].map(matching) == true {
      sessionSnapshots[id]?.familyReadAt = nil
    }
  }

  @discardableResult
  mutating func recordActiveAncestry(of sessionIDs: Set<String>, parents: [String: String]? = nil) -> Bool {
    guard !sessionIDs.isEmpty else { return false }
    let parents = parents ?? knownParents
    var changed = false
    for (childID, parentID) in SessionActivity.ancestry(of: sessionIDs, parents: parents)
    where activeSessionParents[childID] != parentID {
      activeSessionParents[childID] = parentID
      changed = true
    }
    return changed
  }
}

extension SessionFeature.Action {
  /// Every way the composer's draft goes out: Send and Queue, the dictation
  /// bar's Send and Queue, a send that waited on uploads, and a share.
  var sendsComposer: Bool {
    switch self {
    case .sendTapped, .queueTapped, .deferredSendReady, .sharedSendRequested: true
    case let .list(action): action.sends
    default: false
    }
  }
}
