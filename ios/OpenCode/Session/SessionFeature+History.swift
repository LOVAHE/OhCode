import ComposableArchitecture
import Foundation

/// The window reset's wait on the clocks the glide runs on: slowed with
/// animation slow motion and the lab's jump slow motion, so it never cuts a
/// slowed glide short.
private enum WindowResetDelay {
  static func wall(_ virtual: Duration) -> Duration {
    let seconds = Double(virtual.components.seconds) + Double(virtual.components.attoseconds) / 1e18
    return .seconds(AnimationTimeScale.shared.wallSeconds(forVirtual: seconds * JumpGlide.slowmo))
  }
}

extension SessionFeature {

  /// The New divider, earlier history, and transcript reads.
  func reduceHistory(_ state: inout State, _ action: Action, _ passes: inout Bool) -> Effect<Action> {
    switch action {
    case let .newMessagesPassed(generation):
      if state.newMessages?.generation == generation {
        state.newMessages = nil
        state.newMessagesEarlierBaseline = nil
        state.noteReadToEnd()
      }
      return .none

    case let .newMessagesFit(generation):
      guard let mark = state.newMessages, mark.generation == generation else { return .none }
      state.newMessages = nil
      state.newMessagesEarlierBaseline = nil
      state.newMessagesFitThrough = mark.lastItemID ?? state.items.last?.id
      if state.watchesTranscript { state.absorbFittingNewMessages() }
      return .none

    case let .transcriptBrowsingChanged(isBrowsing):
      if isBrowsing {
        if state.browsingWindowStartID == nil {
          state.browsingWindowStartID = state.firstVisibleItemID
        }
        return .cancel(id: CancelID.windowReset)
      } else {
        let previousFirstID = state.visibleItems.first?.id
        state.browsingWindowStartID = nil
        state.retainRenderedWindowStart(previousFirstID: previousFirstID)
        return scheduleWindowReset(state)
      }

    case .renderedWindowSettled:
      guard state.browsingWindowStartID == nil, state.hasRenderedFirstContentFrame, !state.isLoadingEarlier else { return .none }
      let limit = state.settledVisibleLimit
      if limit < state.visibleLimit { state.visibleLimit = limit }
      return .none

    case .showEarlierTapped:
      guard !state.isLoadingEarlier, state.hasEarlierItems, state.session != nil else { return .none }
      state.visibleLimit = max(state.visibleLimit, state.items.count - state.windowStart) + 40
      state.pinBrowsingWindowIfNeeded()
      return .merge(.cancel(id: CancelID.windowReset), loadEarlierHistory(&state))

    case .fillEarlierHistory:
      return loadEarlierHistory(&state)

    case let .cachedHistoryLoaded(visit, generation, source, window):
      guard state.visit == visit, state.session?.id == source.key.sessionID,
            state.server.persistenceID == source.key.serverID, state.earlierHistoryGeneration == generation,
            state.cachedHistory?.edge == source.edge,
            case let .loading(cursor, reached) = state.earlierHistory else { return .none }
      state.earlierHistory = reached ? .paging(cursor: cursor) : .unknownEdge
      return applyCachedHistory(window, source: source, to: &state)

    case let .earlierHistoryResponse(sessionID, generation, cursor, result):
      guard state.session?.id == sessionID, state.earlierHistoryGeneration == generation,
            case let .loading(requestCursor, reachedLoadedItems) = state.earlierHistory,
            requestCursor == cursor else { return .none }
      let retryPhase: State.EarlierHistory = reachedLoadedItems
        ? .paging(cursor: cursor)
        : .seekingOverlap(cursor: cursor)
      state.earlierHistory = retryPhase
      // Home caches the newest rows and the read watermark; an older page
      // changes neither unless it lands among them or moves the divider.
      let cachedTail = Self.cacheTailIDs(state)
      let previousMark = state.newMessages
      // A divider at the top of the window: the page puts seen rows above
      // it, which moves Home's seen watermark.
      let markWasFirst = previousMark != nil && previousMark?.itemID == state.items.first?.id
      // Only rows this page added can link sessions not looked up yet.
      var added: [OpenCodeTranscriptItem] = []
      switch result {
      case let .failure(error):
        if error.statusCode == nil, error.isRetryableWaitError {
          state.earlierHistoryRetriesOnReconnect = true
        } else {
          state.earlierHistoryError = Self.earlierHistoryUserMessage(for: error)
        }
      case let .success(page):
        guard page.next == nil || page.next != cursor else {
          state.earlierHistoryError = "Couldn’t load earlier messages"
          return .none
        }
        if let merged = Self.mergeOlderPage(
          page.items, into: state.items, before: state.earlierHistoryInsertionID,
          reachedLoadedItems: reachedLoadedItems, id: \.id
        ) {
          if merged != state.items {
            added = page.items
            state.items = merged
            state.syncShellToolStatuses()
          }
          state.earlierHistoryInsertionID = page.items.first?.id ?? state.earlierHistoryInsertionID
          state.earlierHistory = page.next.map { .paging(cursor: $0) } ?? .exhausted
          if state.cacheableHistoryStartID != nil, let first = page.items.first {
            state.cacheableHistoryStartID = first.id == state.items.first?.id ? nil : first.id
          }
          if !added.isEmpty {
            state.recomputeNewMessagesAfterEarlierHistory()
          } else if state.earlierHistory == .exhausted {
            state.newMessagesEarlierBaseline = nil
          }
        } else {
          // A busy session can advance past the initial window while paging starts.
          // Walk back to an overlap before treating unknown rows as older content.
          if page.next == nil && !page.items.isEmpty {
            state.earlierHistory = .seekingOverlap(cursor: nil)
            state.earlierHistoryError = "Couldn’t load earlier messages"
            return .none
          }
          state.earlierHistory = page.next.map { .seekingOverlap(cursor: $0) } ?? .exhausted
        }
        state.earlierHistoryError = nil
        state.pinBrowsingWindowIfNeeded()
      }
      // The first cursor page mostly overlaps the newest REST window. Keep
      // filling the visible limit the user already requested instead of
      // relying on another top-edge callback during the prepend transition.
      let failed: Bool
      if case .success = result { failed = false } else { failed = true }
      PerfTimeline.olderPageApplied(sessionID, exhausted: state.earlierHistory == .exhausted, failed: failed)
      guard !failed else { return .none }
      let publishes = state.newMessages != previousMark || Self.cacheTailIDs(state) != cachedTail
        || (markWasFirst && state.newMessages != nil && state.newMessages?.itemID != state.items.first?.id)
      return .merge(
        sessionLinksIn(added),
        publishes ? .send(.acceptedTranscriptUpdated(sessionID: sessionID, items: state.cacheableItems)) : .none,
        state.needsEarlierHistoryPage
          ? .send(.fillEarlierHistory)
          : .none
      )

    case let .transcriptResponse(sessionID, .success(items), pageCursor):
      guard state.session?.id == sessionID else { return .none }
      let completedInitialRequest = state.initialTranscriptRequestIsExternal
      if completedInitialRequest || pageCursor != nil { state.initialTranscriptIsFresh = true }
      acceptWindow(items, pageCursor: pageCursor, into: &state)
      state.updateNewMessagesMark(settles: state.isVisible)
      return .merge(
        sessionLinksIn(items),
        .send(.acceptedTranscriptUpdated(sessionID: sessionID, items: state.cacheableItems)),
        // An empty transcript never renders a content frame of its own.
        completedInitialRequest && state.items.isEmpty ? .send(.firstContentFrameRendered) : .none
      )

    case let .transcriptResponse(sessionID, .failure(error), _):
      guard state.session?.id == sessionID else { return .none }
      state.initialTranscriptRequestIsExternal = false
      state.isLoading = false
      var retry: Effect<Action> = .none
      if state.cacheableItems.isEmpty, !state.initialTranscriptIsFresh {
        state.loadError = error.message
        retry = retryOpening(&state, after: error)
      }
      return state.items.isEmpty ? .merge(.send(.firstContentFrameRendered), retry) : retry

    default:
      // Every other action matched a case earlier in the chain.
      return .none
    }
  }

  nonisolated static func earlierHistoryUserMessage(for error: OpenCodeClientError) -> String {
    let trimmed = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          !trimmed.hasPrefix("The server returned HTTP "),
          !trimmed.localizedCaseInsensitiveContains("the operation couldn")
    else {
      return "Couldn’t load earlier messages"
    }
    return trimmed
  }

  /// The IDs of the newest rows, enough to cover Home's cached
  /// `initialFetchLimit` rows of `cacheableItems` (each send left out of it
  /// is at most three rows).
  static func cacheTailIDs(_ state: State) -> [String] {
    let excluded = state.optimisticPromptIDs.count + state.failedSends.count
    return state.items.suffix(initialFetchLimit + 3 * excluded).map(\.id)
  }

  /// O(loaded + page) reconciliation. Index IDs once, splice through integer
  /// links, then materialize once. Older values never replace newer ones, and
  /// unknown rows after the last known anchor remain ignored. Indexing newly
  /// inserted nodes also preserves the reverse-scan rule for repeated page IDs.
  /// `nil` means a disjoint page must keep seeking overlap.
  nonisolated static func mergeOlderPage<Item, ID: Hashable>(
    _ page: [Item], into existing: [Item], before anchor: ID?,
    reachedLoadedItems: Bool, id: (Item) -> ID
  ) -> [Item]? {
    var positions: [ID: Int] = [:]
    positions.reserveCapacity(existing.count + page.count)
    for (index, item) in existing.enumerated() {
      let key = id(item)
      if positions[key] == nil { positions[key] = index }
    }
    let pageIDs = page.map(id)
    guard pageIDs.contains(where: { positions[$0] != nil }) else {
      guard reachedLoadedItems || existing.isEmpty else { return nil }
      guard !page.isEmpty else { return existing }
      let insertion = anchor.flatMap { positions[$0] } ?? 0
      return Array(existing[..<insertion]) + page + existing[insertion...]
    }
    guard pageIDs.contains(where: { positions[$0] == nil }) else { return existing }
    var values = existing
    var previous = existing.indices.map { $0 - 1 }
    var next = existing.indices.map { $0 + 1 < existing.count ? $0 + 1 : -1 }
    var first = existing.isEmpty ? -1 : 0
    var insertion = anchor.flatMap { positions[$0] }
    for index in page.indices.reversed() {
      if let known = positions[pageIDs[index]] {
        insertion = known
      } else if let anchor = insertion {
        let node = values.count
        let predecessor = previous[anchor]
        values.append(page[index])
        previous.append(predecessor)
        next.append(anchor)
        if predecessor < 0 { first = node } else { next[predecessor] = node }
        previous[anchor] = node
        positions[pageIDs[index]] = node
        // The old reverse loop inserted at the same numeric index, so the
        // next unknown row belongs immediately before this inserted row.
        insertion = node
      }
    }
    guard values.count != existing.count else { return existing }
    var result: [Item] = []
    result.reserveCapacity(values.count)
    var node = first
    while node >= 0 {
      result.append(values[node])
      node = next[node]
    }
    return result
  }

  private func applyCachedHistory(
    _ window: CachedTranscriptSnapshots.Window?,
    source: CachedTranscriptSnapshots.History,
    to state: inout State
  ) -> Effect<Action> {
    guard state.cachedHistory?.token === source.token else { return .send(.fillEarlierHistory) }
    guard let window, let edge = source.edge, window.canPrepend(to: state.items, at: edge),
          state.historyEntry(for: source) != nil else {
      state.cachedHistory = nil
      return state.initialTranscriptIsFresh ? .send(.fillEarlierHistory) : .none
    }
    let previousMark = state.newMessages
    let markWasFirst = previousMark?.itemID == edge.id
    state.items.insert(contentsOf: window.items, at: 0)
    state.syncShellToolStatuses()
    state.cachedHistory?.edge = window.edge
    if source.joinedAtID == nil { state.cachedHistory?.joinedAtID = edge.id }
    if window.edge == nil, let first = source.exhaustedFirstID, first == state.items.first?.id {
      state.earlierHistory = .exhausted
      state.earlierHistoryInsertionID = nil
    }
    state.recomputeNewMessagesAfterEarlierHistory()
    state.pinBrowsingWindowIfNeeded()
    let publishes = state.initialTranscriptIsFresh && (previousMark != state.newMessages || markWasFirst)
    let needsMore = state.visibleLimit > state.items.count && state.earlierHistory != .exhausted
      && (window.edge != nil || state.initialTranscriptIsFresh)
    return .merge(
      sessionLinksIn(window.items),
      publishes ? .send(.acceptedTranscriptUpdated(sessionID: source.key.sessionID, items: state.cacheableItems)) : .none,
      needsMore ? .send(.fillEarlierHistory) : .none
    )
  }

  private func loadEarlierHistory(_ state: inout State) -> Effect<Action> {
    guard !state.isLoadingEarlier, state.hasEarlierItems,
          let sessionID = state.session?.id,
          state.needsEarlierHistoryPage else { return .none }
    let cursor: String?
    let reachedLoadedItems: Bool
    switch state.earlierHistory {
    case .unknownEdge:
      cursor = nil
      reachedLoadedItems = false
    case let .seekingOverlap(next):
      cursor = next
      reachedLoadedItems = false
    case let .paging(next):
      cursor = next
      reachedLoadedItems = true
    case .loading, .exhausted:
      return .none
    }
    let generation = state.earlierHistoryGeneration
    if let source = state.cachedHistory, let edge = source.edge,
       state.items.first?.id == edge.id, state.cacheableHistoryStartID == nil,
       state.earlierHistory == .unknownEdge || reachedLoadedItems,
       let entry = state.historyEntry(for: source) {
      state.earlierHistory = .loading(cursor: cursor, reachedLoadedItems: reachedLoadedItems)
      state.earlierHistoryError = nil
      let visit = state.visit
      let persistence = transcriptCachePersistence
      return .run { send in
        let window = await persistence.loadWindow(entry, edge)
        guard !Task.isCancelled else { return }
        await send(.cachedHistoryLoaded(visit: visit, generation: generation, source, window))
      }
      .cancellable(id: CancelID.earlierHistory, cancelInFlight: true)
    }
    if state.cachedHistory != nil {
      guard state.initialTranscriptIsFresh else { return .none }
      state.cachedHistory = nil
    }
    state.earlierHistory = .loading(cursor: cursor, reachedLoadedItems: reachedLoadedItems)
    state.earlierHistoryError = nil
    PerfTimeline.olderPageRequested(sessionID)
    let server = state.server
    return .run { send in
      do throws(OpenCodeClientError) {
        let page = try await openCodeClient.historyPage(server, sessionID, cursor)
        guard !Task.isCancelled else { return }
        await send(.earlierHistoryResponse(sessionID: sessionID, generation: generation, cursor: cursor, .success(page)))
      } catch {
        guard !Task.isCancelled else { return }
        await send(.earlierHistoryResponse(sessionID: sessionID, generation: generation, cursor: cursor, .failure(error)))
      }
    }
    .cancellable(id: CancelID.earlierHistory, cancelInFlight: true)
  }

  /// The window keeps the rows a returning reader glides past; once they've
  /// been at the end a moment it lets go of the history paged in above
  /// (`renderedWindowSettled`), so every later update works on a screen or
  /// two of rows rather than everything they paged through.
  func scheduleWindowReset(_ state: State) -> Effect<Action> {
    guard sessionTimers.windowReset, state.visibleLimit > Self.baseVisibleLimit else { return .none }
    let delay = WindowResetDelay.wall(Self.windowResetDelay)
    return .run { send in
      try await clock.sleep(for: delay)
      await send(.renderedWindowSettled)
    }
    .cancellable(id: CancelID.windowReset, cancelInFlight: true)
  }

  /// Drops the in-flight read and its resync cue. A late response no longer
  /// matches `refresh` and is rejected as stale.
  func abandonRefresh(_ state: inout State) -> Effect<Action> {
    state.refresh = nil
    state.resync = nil
    return .merge(
      .cancel(id: CancelID.freshness),
      .cancel(id: CancelID.openingRetry),
      .cancel(id: CancelID.resyncDelay),
      .cancel(id: CancelID.resyncMinimum)
    )
  }

  /// Drops entries whose keys are no longer in `live`.
  static func prune<Value>(_ values: inout [String: Value], to live: Set<String>) {
    if values.keys.contains(where: { !live.contains($0) }) {
      values = values.filter { live.contains($0.key) }
    }
  }

  /// Bar drafts are keyed by request or "request/field" (`answerTarget`).
  static func pruneAnswerDrafts(_ drafts: inout [String: String], to live: Set<String>) {
    func isLive(_ key: String) -> Bool {
      live.contains(key) || key.firstIndex(of: "/").map { live.contains(String(key[..<$0])) } == true
    }
    if drafts.keys.contains(where: { !isLive($0) }) {
      drafts = drafts.filter { isLive($0.key) }
    }
  }

  /// A quick read never shows the cue; once shown it holds long enough to
  /// read as one breath rather than a flicker.
  static let resyncCueDelay: Duration = .milliseconds(350)
  static let resyncCueMinimum: Duration = .milliseconds(900)

  func beginResync(_ state: inout State, refreshID: Int) -> Effect<Action> {
    guard state.session != nil else { return .none }
    // A read starting while the title breathes keeps it breathing: it now
    // waits on this read, and its minimum still counts from when it showed.
    if var resync = state.resync, resync.isShown {
      resync.refreshID = refreshID
      resync.responseReceived = false
      state.resync = resync
      return .none
    }
    state.resync = .init(refreshID: refreshID)
    return .run { send in
      try await clock.sleep(for: Self.resyncCueDelay)
      await send(.resyncDelayElapsed(refreshID: refreshID))
    }
    .cancellable(id: CancelID.resyncDelay, cancelInFlight: true)
  }

  func settleResync(_ state: inout State, refreshID: Int) -> Effect<Action> {
    guard var resync = state.resync, resync.refreshID == refreshID else { return .none }
    if !resync.isShown || resync.minimumElapsed {
      state.resync = nil
      return .merge(.cancel(id: CancelID.resyncDelay), .cancel(id: CancelID.resyncMinimum))
    } else {
      resync.responseReceived = true
      state.resync = resync
      return .none
    }
  }
}
