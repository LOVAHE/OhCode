import ComposableArchitecture
import Foundation

/// Lab runs that measure a cold transcript set `OPENCODE_LAB_DISABLE_TRANSCRIPT_DISK_CACHE=1`.
nonisolated enum LabTranscriptDiskCache {
  static let isDisabled: Bool = {
#if DEBUG || PERF
    ProcessInfo.processInfo.environment["OPENCODE_LAB_DISABLE_TRANSCRIPT_DISK_CACHE"] == "1"
#else
    false
#endif
  }()
}

extension HomeFeature {
  /// How stale an unchanged idle snapshot's stamp may get before it's
  /// written again; well inside `lastKnownActivityLifetime`.
  static let snapshotStampInterval: TimeInterval = 30
}

extension HomeFeature.State {
  mutating func persistSnapshot(at now: Date) {
    let serverID = server.persistenceID
    let parents = SessionActivity.ancestry(of: activeSessionIDs, parents: knownParents)
    let snapshot = OpenCodeHomeSnapshot(
      projects: projects, sessions: sessions, activeSessionIDs: activeSessionIDs,
      activeSessionParents: parents.isEmpty ? nil : parents, defaultDirectory: defaultDirectory
    )
    let existing = cachedHomeSnapshots[serverID]
    let changed = existing?.snapshot != snapshot
    // An unchanged idle list re-stamps only now and then: each stamp
    // rewrites the whole file, icons included. Running state, shown on a
    // relaunch only while fresh, re-stamps every time.
    let stamps = isConnected && (
      changed
        || !activeSessionIDs.isEmpty
        || !(0..<HomeFeature.snapshotStampInterval).contains(existing?.capturedAt.map(now.timeIntervalSince) ?? .infinity)
    )
    let capturedAt = stamps ? now : existing?.capturedAt
    guard changed || existing?.capturedAt != capturedAt else { return }
    $cachedHomeSnapshots.withLock { $0[serverID] = CachedHomeSnapshot(serverID: serverID, snapshot: snapshot, capturedAt: capturedAt) }
  }

  mutating func initializeInbox() {
    guard !initializedInboxServerIDs.contains(server.persistenceID) else { return }
    let prefix = server.persistenceID + "|"
    $sessionReadDates.withLock { dates in
      for session in sessions { dates[prefix + session.id] = session.updatedAt }
    }
    $initializedInboxServerIDs.withLock { _ = $0.insert(server.persistenceID) }
  }

  mutating func restoreTranscriptCache() {
    let missingSessions = sessions.filter { transcriptCache[$0.id] == nil }
    guard !missingSessions.isEmpty,
          !LabTranscriptDiskCache.isDisabled else { return }
    @Dependency(\.homeSnapshotDate) var snapshotDate
    let restored = cachedTranscriptSnapshots.validItems(
      serverID: server.persistenceID,
      sessions: missingSessions,
      now: snapshotDate.now,
      maximumAge: conversationsMaximumAge
    )
    guard !restored.isEmpty else { return }
    let rememberedID = lastViewedSessionIDs[server.persistenceID]
    let entryUpdatedAt = Dictionary(
      cachedTranscriptSnapshots.entries
        .filter { $0.serverID == server.persistenceID }
        .map { ($0.sessionID, $0.updatedAt) },
      uniquingKeysWith: { first, _ in first }
    )
    for session in missingSessions {
      guard let items = restored[session.id], !items.isEmpty,
            unopenedSeen[session.id] == nil,
            sessionSnapshots[session.id] == nil,
            sessionSeenWatermarks[sessionKey(session.id)] == nil else { continue }
      if let serverViewed = unseenCutoffMilliseconds(for: session, wasUnread: false),
         let lastID = items.last(where: { !$0.id.hasPrefix("info-") })?.id ?? items.last?.id,
         TranscriptTimeStamps.isBefore(serverViewed, id: lastID) == true {
        continue
      }
      if session.id == rememberedID || entryUpdatedAt[session.id].map({ $0 < session.updatedAt }) == true {
        unopenedSeen[session.id] = Set(items.map(\.id))
      }
    }
    let adopted = Set(restored.keys.filter { transcriptCache[$0] == nil })
    transcriptCache.merge(restored) { current, _ in current }
    let serverID = server.persistenceID
    for entry in cachedTranscriptSnapshots.entries where entry.serverID == serverID && adopted.contains(entry.sessionID) {
      transcriptWatermarks[entry.sessionID] = entry.watermark
    }
    trimTranscriptCache()
  }

  /// Whether each screen's transcript is covered: everything but the top
  /// screen, and that one under its browser, Settings or Usage.
  private func coversTranscript(_ detail: SessionFeature.State, onTop: Bool) -> Bool {
    !onTop || coversSessionWithPage || detail.browser.isOpen
  }

  var transcriptCoverIsStale: Bool {
    if let detail = sessionDetail, detail.isTranscriptCovered != coversTranscript(detail, onTop: subagentStack.isEmpty) { return true }
    let top = subagentStack.last?.id
    return subagentStack.contains { $0.isTranscriptCovered != coversTranscript($0, onTop: $0.id == top) }
  }

  mutating func syncTranscriptCover() {
    if let detail = sessionDetail {
      let covered = coversTranscript(detail, onTop: subagentStack.isEmpty)
      sessionDetail?.setTranscriptCovered(covered)
    }
    let top = subagentStack.last?.id
    for detail in subagentStack {
      let covered = coversTranscript(detail, onTop: detail.id == top)
      subagentStack[id: detail.id]?.setTranscriptCovered(covered)
    }
  }

  /// Whether a screen's timed reads wait (`isPollingPaused`): its transcript
  /// is covered, and no Ask still under way in its browser needs it current.
  private func pausesPolling(_ detail: SessionFeature.State, onTop: Bool) -> Bool {
    // A draft has no timers; the session it becomes is paused on creation.
    guard detail.session != nil, coversTranscript(detail, onTop: onTop) else { return false }
    return !(onTop && !coversSessionWithPage && detail.browserAskIsLive)
  }

  var pollingPauseIsStale: Bool {
    if let detail = sessionDetail, detail.isPollingPaused != pausesPolling(detail, onTop: subagentStack.isEmpty) { return true }
    let top = subagentStack.last?.id
    return subagentStack.contains { $0.isPollingPaused != pausesPolling($0, onTop: $0.id == top) }
  }

  /// Marks each screen's pause, and tells each that changed so it stops or
  /// starts its timers.
  mutating func syncPollingPause() -> Effect<HomeFeature.Action> {
    var effects: [Effect<HomeFeature.Action>] = []
    if let detail = sessionDetail {
      let paused = pausesPolling(detail, onTop: subagentStack.isEmpty)
      if detail.isPollingPaused != paused {
        sessionDetail?.isPollingPaused = paused
        effects.append(.send(.sessionDetail(.presented(.pollingPauseChanged(paused)))))
      }
    }
    let top = subagentStack.last?.id
    for detail in subagentStack {
      let paused = pausesPolling(detail, onTop: detail.id == top)
      guard detail.isPollingPaused != paused else { continue }
      subagentStack[id: detail.id]?.isPollingPaused = paused
      effects.append(.send(.subagentStack(.element(id: detail.id, action: .pollingPauseChanged(paused)))))
    }
    return .merge(effects)
  }

  /// A background read is about to replace the copy a session not opened
  /// this run would open with: that copy stays what it's compared with.
  mutating func noteUnopenedCopy(sessionID: String) {
    guard sessionSnapshots[sessionID] == nil, unopenedSeen[sessionID] == nil,
          let session = sessions.first(where: { $0.id == sessionID }),
          let copy = cachedTranscriptItems(for: session), !copy.isEmpty else { return }
    unopenedSeen[sessionID] = Set(copy.map(\.id))
  }

  func cachedTranscriptItems(for session: OpenCodeSession) -> [OpenCodeTranscriptItem]? {
    guard !wasTranscriptCleared(session.id) else { return nil }
    if let items = transcriptCache[session.id] { return items }
    guard !LabTranscriptDiskCache.isDisabled else { return nil }
    @Dependency(\.homeSnapshotDate) var snapshotDate
    return cachedTranscriptSnapshots.validItems(
      serverID: server.persistenceID,
      session: session,
      now: snapshotDate.now,
      maximumAge: conversationsMaximumAge
    )
  }

  func wasTranscriptCleared(_ id: String) -> Bool {
    @SharedReader(.storageClearedSessions) var cleared
    return cleared.contains(StorageSessionKey(serverID: server.persistenceID, sessionID: id))
  }

  func cachedTranscriptEntry(for session: OpenCodeSession) -> CachedTranscriptSnapshots.Entry? {
    guard !LabTranscriptDiskCache.isDisabled,
          cachedTranscriptSnapshots.version == CachedTranscriptSnapshots.currentVersion,
          !wasTranscriptCleared(session.id) else { return nil }
    @Dependency(\.homeSnapshotDate) var snapshotDate
    guard let entry = cachedTranscriptSnapshots.entries.first(where: {
            $0.serverID == server.persistenceID && $0.sessionID == session.id
          }),
          entry.deletedOnServerAt == nil, !(session.updatedAt < entry.updatedAt),
          conversationsMaximumAge.map({
            let cutoff = snapshotDate.now.addingTimeInterval(-$0)
            return snapshotDate.now <= Date(timeIntervalSince1970: 0) || !(entry.recencyDate < cutoff) || entry.effectivePriority.isProtected
          }) ?? true
    else { return nil }
    return entry
  }

  var conversationsMaximumAge: TimeInterval? {
    @SharedReader(.storageAutoRemove(.conversations)) var autoRemove
    return autoRemove.interval
  }

  func cachedTranscriptWatermark(for session: OpenCodeSession, items: [OpenCodeTranscriptItem]) -> Int64? {
    if let cached = transcriptCache[session.id] {
      return cached == items ? transcriptWatermarks[session.id] : nil
    }
    guard !LabTranscriptDiskCache.isDisabled,
          let entry = cachedTranscriptSnapshots.entries.first(where: {
            $0.serverID == server.persistenceID && $0.sessionID == session.id
          }), entry.isLoaded else { return nil }
    return CachedTranscriptSnapshots.restorable(entry.items) == items ? entry.watermark : nil
  }

  func cacheWatermark(of detail: SessionFeature.State) -> Int64? {
    guard detail.missedEvents == nil, let session = detail.session, session.revertMessageID == nil,
          let watermark = detail.transcriptWatermark,
          watermark.serverID == server.persistenceID,
          watermark.sessionID == session.id,
          watermark.revertMessageID == nil else { return nil }
    return watermark.value
  }

  func transcriptCachePriority(
    for session: OpenCodeSession,
    status: StatusSnapshot
  ) -> CachedTranscriptSnapshots.Priority {
    .init(
      needsInput: status.attention.contains(session.id),
      isWorking: status.busy.contains(session.id),
      isPinned: isPinned(session.id),
      isUnread: status.isUnread(session) && !status.isMuted(session.id)
    )
  }

  mutating func touchCachedTranscript(for session: OpenCodeSession) {
    guard !LabTranscriptDiskCache.isDisabled else { return }
    @Dependency(\.homeSnapshotDate) var snapshotDate
    let now = snapshotDate.now
    guard now > Date(timeIntervalSince1970: 0) else { return }
    let priority = transcriptCachePriority(for: session, status: statusSnapshot())
    var updated = cachedTranscriptSnapshots
    guard updated.touch(
      serverID: server.persistenceID, sessionID: session.id, priority: priority, at: now, maximumAge: conversationsMaximumAge
    ) else { return }
    $cachedTranscriptSnapshots.withLock { $0 = updated }
  }

  mutating func publishTranscript(sessionID: String, items: [OpenCodeTranscriptItem], watermark: Int64? = nil) {
    dirtyCachedTranscriptIDs.removeAll { $0 == sessionID }
    if transcriptWatermarks[sessionID] != watermark { transcriptWatermarks[sessionID] = watermark }
    let bounded = CachedTranscriptSnapshots.restorable(items)
    guard transcriptCache[sessionID] != bounded else { return }
    transcriptCache[sessionID] = bounded
    trimTranscriptCache()
  }

  mutating func noteDirtyCachedTranscript(_ sessionID: String) {
    guard sessionID != topDetail?.session?.id,
          sessionID != sessionDetail?.session?.id,
          transcriptCache[sessionID] != nil,
          sessions.contains(where: { $0.id == sessionID }),
          !recentlyDeletedIDs.contains(sessionID) else { return }
    if !dirtyCachedTranscriptIDs.contains(sessionID) {
      dirtyCachedTranscriptIDs.append(sessionID)
      if dirtyCachedTranscriptIDs.count > Self.dirtyCachedTranscriptLimit {
        dirtyCachedTranscriptIDs.removeFirst(dirtyCachedTranscriptIDs.count - Self.dirtyCachedTranscriptLimit)
      }
    }
  }

  mutating func trimTranscriptCache() {
    guard transcriptCache.count > HomeFeature.transcriptMemoryLimit else { return }
    let hot = sessionsByPriority()
    let priority = [sessionDetail?.session?.id].compactMap { $0 }
      + (catchUp?.queue ?? [])
      + hot.prefix(HomeFeature.prefetchCount).map(\.id)
      + sessionSnapshotOrder.reversed()
      + hot.map(\.id)
    var retained: Set<String> = []
    retained.reserveCapacity(HomeFeature.transcriptMemoryLimit)
    for id in priority where transcriptCache[id] != nil {
      retained.insert(id)
      if retained.count == HomeFeature.transcriptMemoryLimit { break }
    }
    transcriptCache = transcriptCache.filter { retained.contains($0.key) }
    transcriptWatermarks = transcriptWatermarks.filter { retained.contains($0.key) }
    unopenedSeen = unopenedSeen.filter { retained.contains($0.key) }
  }

  mutating func persistTranscriptCache(including sessionID: String, loaded: [OpenCodeTranscriptItem]? = nil) {
    guard !LabTranscriptDiskCache.isDisabled else { return }
    @Dependency(\.homeSnapshotDate) var snapshotDate
    let now = snapshotDate.now
    let validNow = now > Date(timeIntervalSince1970: 0) ? now : nil
    let status = statusSnapshot()
    let openID = sessionDetail?.session?.id
    let serverID = server.persistenceID
    let key = StorageSessionKey(serverID: serverID, sessionID: sessionID)
    guard !wasTranscriptCleared(sessionID), !recentlyDeletedIDs.contains(sessionID) else { return }
    let detail = openID == sessionID ? sessionDetail : nil
    if let source = detail?.cachedHistory,
       cachedTranscriptSnapshots.entries.first(where: { $0.key == key })?.itemsToken !== source.token {
      return
    }
    let replacing = loaded != nil && detail?.cachedHistory == nil
      && (detail?.initialTranscriptIsFresh == true || detail?.missedEvents != nil)
    let pinnedKeys = Set(pinnedSessionKeys)
    var listed: [String: OpenCodeSession] = [:]
    listed.reserveCapacity(sessions.count)
    var priorities: [String: CachedTranscriptSnapshots.Priority] = [:]
    priorities.reserveCapacity(sessions.count)
    for session in sessions {
      listed[session.id] = session
      priorities[session.id] = CachedTranscriptSnapshots.Priority(
        needsInput: status.attention.contains(session.id),
        isWorking: status.busy.contains(session.id),
        isPinned: pinnedKeys.contains("\(serverID)|\(session.id)"),
        isUnread: status.isUnread(session) && !status.isMuted(session.id)
      )
    }
    let updates = sessions.first { $0.id == sessionID }.flatMap { session in
      (loaded ?? transcriptCache[sessionID]).map { items -> [CachedTranscriptSnapshots.Entry] in
        // Reading the open session again and finding nothing new keeps the
        // access time opening it stamped (`touchCachedTranscript`): a fresh
        // stamp on every read rewrote its entry each time.
        let existing = session.id == openID
          ? cachedTranscriptSnapshots.entries.first { $0.serverID == serverID && $0.sessionID == session.id }
          : nil
        let savedItems = existing.flatMap { entry -> [OpenCodeTranscriptItem]? in
          guard entry.awaitsItems, let source = detail?.cachedHistory, source.token === entry.itemsToken,
                let tail = source.diskTail, items.count >= tail.count,
                items.suffix(tail.count).elementsEqual(tail) else { return nil }
          return entry.items
        } ?? items
        let itemsUnchanged = existing.map { (replacing ? savedItems : CachedTranscriptSnapshots.merged($0.items, savedItems)) == $0.items } ?? false
        let stamps = session.id == openID && !itemsUnchanged
        return [CachedTranscriptSnapshots.Entry(
          serverID: serverID,
          sessionID: session.id,
          updatedAt: session.updatedAt,
          items: savedItems,
          lastAccessedAt: stamps ? validNow : nil,
          priority: priorities[session.id]?.nonEmpty,
          watermark: transcriptWatermarks[sessionID],
          session: session
        )]
      }
    } ?? []
    var updated = cachedTranscriptSnapshots
    guard updated.upsertEntries(
      for: serverID,
      with: updates,
      replacingHistory: replacing,
      listed: listed,
      priorities: priorities,
      now: validNow,
      maximumAge: conversationsMaximumAge
    ) else { return }
    $cachedTranscriptSnapshots.withLock { $0 = updated }
    if let history = detail?.cachedHistory, history.key == key,
       let saved = updated.entries.first(where: { $0.key == key }), saved.itemsToken !== history.token {
      sessionDetail?.cachedHistory?.token = saved.itemsToken
      sessionDetail?.cachedHistory?.diskTail = nil
    }
  }

  /// Sessions that need you or are running first, then newest.
}
