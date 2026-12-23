import ComposableArchitecture
import Foundation
extension SessionFeature.State {
  /// A read receipt: the session, and the idle watermark a read showed.
  nonisolated struct ViewReceipt: Equatable, Sendable {
    var sessionID: String
    var idle: Int64
  }

  nonisolated struct TranscriptWatermark: Equatable, Sendable {
    var serverID: String
    var sessionID: String
    var revertMessageID: String?
    var value: Int64
  }

  mutating func noteTranscriptWatermark(_ value: Int64?) {
    guard let value, let session = self.session else {
      transcriptWatermark = nil
      return
    }
    transcriptWatermark = TranscriptWatermark(
      serverID: server.persistenceID, sessionID: session.id, revertMessageID: session.revertMessageID, value: value
    )
  }

  func updatesWatermark(for reason: SessionFeature.RefreshReason) -> Int64? {
    guard let session = self.session,
          let watermark = transcriptWatermark,
          watermark.serverID == server.persistenceID,
          watermark.sessionID == session.id,
          watermark.revertMessageID == session.revertMessageID else { return nil }
    switch reason {
    case .invalidation, .settlement:
      guard missedEvents == nil, initialTranscriptIsFresh, !SessionFeature.holdsRunningCompaction(items) else { return nil }
    case .open:
      guard session.revertMessageID == nil, !items.isEmpty, !SessionFeature.holdsRunningCompaction(items) else { return nil }
    case .resume, .reconnect, .runState, .watchdog, .snapshot:
      guard initialTranscriptIsFresh, session.revertMessageID == nil, !items.isEmpty,
            !SessionFeature.holdsRunningCompaction(items) else { return nil }
    }
    return watermark.value
  }
}

extension SessionFeature {
  nonisolated enum RefreshReason: Equatable, Sendable {
    case open, resume, reconnect, runState, invalidation, settlement(messageID: String), watchdog, snapshot

    var label: String {
      switch self {
      case .open: "open"
      case .resume: "resume"
      case .reconnect: "reconnect"
      case .runState: "runState"
      case .invalidation: "invalidation"
      case .settlement: "settlement"
      case .watchdog: "watchdog"
      case .snapshot: "snapshot"
      }
    }

    var messageID: String? {
      guard case let .settlement(messageID) = self else { return nil }
      return messageID
    }

    var requiresFollowup: Bool {
      switch self {
      case .invalidation, .settlement, .runState: true
      default: false
      }
    }

    var readsWholeWindow: Bool {
      switch self {
      case .invalidation, .settlement: false
      default: true
      }
    }
  }

  nonisolated static func updatesAreUnsupported(_ error: OpenCodeClientError) -> Bool {
    if error.isUnsupported { return true }
    guard let status = error.statusCode else { return false }
    return (400..<500).contains(status) && ![401, 403, 408, 429].contains(status)
  }


  /// Reconciliation is only a watchdog when projection is healthy. Without a
  /// proven content event, active sessions retain the short fallback cadence.
  struct WatchdogSchedule: Equatable, Sendable {
    var sessionID: String
    var interval: Duration
    var deadline: AnyClock<Duration>.Instant
  }

  func watchdog(_ state: inout State) -> Effect<Action> {
    // Individual watchdog tests opt in through `sessionTimers` and inject a
    // TestClock. Other reducer tests do not inherit a perpetual timer.
    guard sessionTimers.watchdog, let watchdogClock else { return .none }
    // No session (a draft), a server that isn't answering, an app in the
    // background or a covered screen: no reconciliation timer. A reconnect,
    // the return or the uncover re-arms it.
    guard let session = state.session, state.pollsServer else {
      // Covered, what arrives still moves the deadline the watchdog would
      // have had, so the uncover reads only once it's truly due.
      if state.isPollingPaused, state.pausedWatchdogDeadline != nil, let session = state.session {
        state.pausedWatchdogDeadline = watchdogClock.now.advanced(by: watchdogInterval(state, session: session))
      }
      return stopWatchdog(&state)
    }
    let interval = watchdogInterval(state, session: session)
    let schedule = WatchdogSchedule(
      sessionID: session.id, interval: interval,
      deadline: watchdogClock.now.advanced(by: interval)
    )
    let previous = state.watchdogSchedule
    state.watchdogSchedule = schedule
    // Batches move the inactivity deadline without cancelling the sleeper.
    // Only a session/cadence transition replaces the outstanding effect.
    guard previous?.sessionID != schedule.sessionID || previous?.interval != interval else { return .none }
    state.watchdogGeneration &+= 1
    return sleepWatchdog(schedule, generation: state.watchdogGeneration)
  }

  private func watchdogInterval(_ state: State, session: OpenCodeSession) -> Duration {
    let seconds = state.watchdogSeconds
    // Stable per-session jitter avoids synchronized clients while remaining
    // deterministic within one process and friendly to TestClock.
    let jitter = abs(session.id.hashValue % max(1, seconds / 5 + 1))
    return .seconds(seconds + jitter)
  }

  func watchdogElapsed(_ state: inout State, generation: Int) -> Effect<Action> {
    guard let watchdogClock, generation == state.watchdogGeneration, var schedule = state.watchdogSchedule,
          schedule.sessionID == state.session?.id else { return .none }
    let due = watchdogClock.now >= schedule.deadline
    if due {
      schedule.deadline = watchdogClock.now.advanced(by: schedule.interval)
      state.watchdogSchedule = schedule
    }
    // If content arrived during the sleep, wait just its remaining quiet
    // time. This keeps the exact trailing inactivity deadline, not a rounded
    // polling tick, while effect starts are bounded by timer wakes.
    let reads = due && !streamCarriesContent(state)
    return .merge(
      reads ? .send(.refreshRequested(.watchdog)) : .none,
      sleepWatchdog(schedule, generation: generation)
    )
  }

  private func streamCarriesContent(_ state: State) -> Bool {
    guard state.missedEvents == nil, state.streamIsHealthy, state.isSettled || state.streamSupportsProjection,
          let silence = serverLink.streamSilence(state.server.persistenceID) else { return false }
    return silence < HomeConnectionFeature.foregroundSilence
  }

  func streamCoveredAbsence(_ state: State) -> Bool {
    state.refresh == nil && !state.owedReads.owes(.transcript) && !state.refreshFailed && state.initialTranscriptIsFresh
      && serverLink.streamIsOpen(state.server.persistenceID) && streamCarriesContent(state)
  }

  func streamRestartsOnReturn(_ state: State) -> Bool {
    let id = state.server.persistenceID
    guard serverLink.streamIsOpen(id), let silence = serverLink.streamSilence(id) else { return true }
    return silence >= HomeConnectionFeature.foregroundSilence
  }

  func stopWatchdog(_ state: inout State) -> Effect<Action> {
    if state.watchdogSchedule != nil {
      state.watchdogSchedule = nil
      state.watchdogGeneration &+= 1
    }
    return .cancel(id: CancelID.watchdog)
  }

  private func sleepWatchdog(_ schedule: WatchdogSchedule, generation: Int) -> Effect<Action> {
    guard let clock = watchdogClock else { return .none }
    return .run { send in
      try await clock.sleep(until: schedule.deadline)
      await send(.watchdogElapsed(generation: generation))
    }
    .cancellable(id: CancelID.watchdog, cancelInFlight: true)
  }

  /// Sends the read receipt for an idle watermark the visible screen has just
  /// shown from an accepted authoritative read. Hidden by a glance at Control
  /// Center, it waits for the return (`glanceReceipt`).
  func acknowledgeViewed(_ observed: OpenCodeSession, in state: inout State) -> Effect<Action> {
    guard state.readsOnView,
          !state.awaitsInitialViewReceipt,
          let idle = observed.idleMilliseconds,
          idle > (observed.viewedMilliseconds ?? -1) else { return .none }
    let receipt = State.ViewReceipt(sessionID: observed.id, idle: idle)
    if state.isHiddenForGlance {
      if idle > (state.glanceReceipt?.idle ?? -1) { state.glanceReceipt = receipt }
      return .none
    }
    return sendViewReceipt(receipt, in: state)
  }

  /// Back from a glance: the receipt a read accepted meanwhile was owed.
  /// Only what that read showed is marked, never Home's newer metadata.
  func sendGlanceReceipt(_ state: inout State) -> Effect<Action> {
    guard let receipt = state.glanceReceipt else { return .none }
    state.glanceReceipt = nil
    guard receipt.sessionID == state.session?.id else { return .none }
    return sendViewReceipt(receipt, in: state)
  }

  private func sendViewReceipt(_ receipt: State.ViewReceipt, in state: State) -> Effect<Action> {
    let (sessionID, idle) = (receipt.sessionID, receipt.idle)
    guard state.isVisible, idle > (state.viewedIdle[sessionID] ?? -1) else { return .none }
    let server = state.server
    return .run { send in
      do {
        try await openCodeClient.viewSession(server, sessionID, idle)
        await send(.viewAcknowledged(sessionID: sessionID, idle: idle))
      } catch {
        AppLog.network.notice("Couldn’t mark session viewed: \(OpenCodeClient.logDescription(error))")
      }
    }
    .cancellable(id: CancelID.viewReceipt, cancelInFlight: true)
  }

  private enum RefreshTarget: Sendable {
    case message(String)
    case updates(Int64, coalesces: Bool, readsContext: Bool)
    case page(OpenCodeClient.PreflightTranscript?)
  }

  @concurrent
  nonisolated private static func fetchAuthoritativeRefresh(
    client: OpenCodeClient,
    clock: any Clock<Duration>,
    server: OpenCodeServer,
    session: OpenCodeSession,
    target: RefreshTarget,
    contextStepMessageID: String?
  ) async throws(OpenCodeClientError) -> AuthoritativeRefresh? {
    switch target {
    case let .message(messageID):
      // A short trailing coalescing window absorbs text/tool/step endings
      // for the same durable assistant message into one authoritative GET.
      do { try await clock.sleep(for: .milliseconds(200)) }
      catch { return nil }
      // A settled message changes the context only when its step ended.
      let items: [OpenCodeTranscriptItem]
      let context: OpenCodeContextReading
      if contextStepMessageID == messageID {
        let read = try await client.messageWithContextUsage(server, session.id, messageID)
        items = read.items
        if let own = read.context {
          context = own
        } else {
          context = (try? await client.contextUsage(server, session.id)) ?? .inconclusive
        }
      } else if contextStepMessageID != nil {
        async let reading: OpenCodeContextReading = (try? await client.contextUsage(server, session.id)) ?? .inconclusive
        items = try await client.message(server, session.id, messageID)
        context = await reading
      } else {
        items = try await client.message(server, session.id, messageID)
        context = .inconclusive
      }
      return .init(
        observed: session,
        items: items,
        scope: .message(messageID),
        context: context,
        observedIsRead: false,
        pageCursor: nil,
        contextStepMessageID: contextStepMessageID
      )
    case let .updates(watermark, coalesces, readsContext):
      if coalesces {
        do { try await clock.sleep(for: .milliseconds(200)) }
        catch { return nil }
      }
      async let sessionRead: OpenCodeSession? = try? await client.getSession(server, session.id)
      let answered: OpenCodeTranscriptUpdates?
      do throws(OpenCodeClientError) {
        answered = try await client.transcriptUpdates(server, session.id, watermark, Self.initialFetchLimit)
      } catch {
        guard Self.updatesAreUnsupported(error) else { throw error }
        answered = nil
      }
      guard let updates = answered, !updates.hasMore, updates.watermark >= watermark else {
        let loaded = try await client.transcriptWithContextUsageAndCursor(server, session.id, Self.initialFetchLimit)
        let read = await sessionRead
        return .init(
          observed: read ?? session,
          items: loaded.items,
          scope: .page,
          context: loaded.context,
          observedIsRead: read != nil,
          pageCursor: loaded.pageCursor,
          contextStepMessageID: contextStepMessageID
        )
      }
      let context: OpenCodeContextReading
      if let latest = updates.messages.last(where: { $0.context != nil })?.context {
        context = latest
      } else if readsContext || contextStepMessageID != nil {
        context = (try? await client.contextUsage(server, session.id)) ?? .inconclusive
      } else {
        context = .inconclusive
      }
      let read = await sessionRead
      return .init(
        observed: read ?? session,
        items: updates.messages.flatMap(\.items),
        scope: .updates(watermark: updates.watermark, messageIDs: updates.messages.map(\.id)),
        context: context,
        observedIsRead: read != nil,
        pageCursor: nil,
        contextStepMessageID: contextStepMessageID
      )
    case let .page(preflight):
      let read: OpenCodeSession?
      let items: [OpenCodeTranscriptItem]
      let context: OpenCodeContextReading
      let pageCursor: AuthoritativeRefresh.PageCursor?
      if let preflight {
        let outcome = await preflight.value()
        items = try outcome.result.get()
        context = outcome.context
        pageCursor = outcome.pageCursor
        read = outcome.observedSession
      } else {
        async let sessionRead: OpenCodeSession? = try? await client.getSession(server, session.id)
        let loaded = try await client.transcriptWithContextUsageAndCursor(server, session.id, Self.initialFetchLimit)
        read = await sessionRead
        items = loaded.items
        context = loaded.context
        pageCursor = loaded.pageCursor
      }
      return .init(
        observed: read ?? session,
        items: items,
        scope: .page,
        context: context,
        observedIsRead: read != nil,
        pageCursor: pageCursor,
        contextStepMessageID: contextStepMessageID
      )
    }
  }

  func refreshTranscript(
    _ state: inout State,
    session: OpenCodeSession,
    requestID: Int,
    reason: RefreshReason
  ) -> Effect<Action> {
    if let source = state.cachedHistory, source.needsTail {
      if state.items.isEmpty, !state.initialTranscriptIsFresh, let entry = state.historyEntry(for: source) {
        let visit = state.visit
        let persistence = transcriptCachePersistence
        return .run { send in
          let window = await persistence.loadWindow(entry, nil)
          guard !Task.isCancelled else { return }
          await send(.cachedTailLoaded(visit: visit, requestID: requestID, source, window))
        }
        .cancellable(id: CancelID.freshness)
      }
      state.cachedHistory = nil
    }
    let opening = !state.initialTranscriptIsFresh && state.cachedHistory != nil && reason.readsWholeWindow
    return authoritativeRefresh(
      server: state.server,
      session: session,
      requestID: requestID,
      reason: reason,
      messageIsInWindow: state.missedEvents == nil && reason.messageID.map {
        Self.containsMessage($0, in: state.items)
      } ?? false,
      updatesWatermark: state.updatesWatermark(for: opening ? .open : reason),
      readsContext: state.contextUsage == nil,
      contextStepMessageID: state.contextStepMessageID
    )
  }

  func authoritativeRefresh(
    server: OpenCodeServer,
    session: OpenCodeSession,
    requestID: Int,
    reason: RefreshReason,
    messageIsInWindow: Bool,
    updatesWatermark: Int64?,
    readsContext: Bool,
    contextStepMessageID: String?
  ) -> Effect<Action> {
    let client = openCodeClient
    let clock = clock
    let target: RefreshTarget = if let messageID = reason.messageID, messageIsInWindow {
      .message(messageID)
    } else if let updatesWatermark {
      .updates(updatesWatermark, coalesces: !reason.readsWholeWindow, readsContext: reason.readsWholeWindow && readsContext)
    } else {
      .page(client.beginTranscript(server, session.id, Self.initialFetchLimit, true))
    }
    return .run(priority: .userInitiated) { send in
      do throws(OpenCodeClientError) {
        guard let refresh = try await Self.fetchAuthoritativeRefresh(
          client: client,
          clock: clock,
          server: server,
          session: session,
          target: target,
          contextStepMessageID: contextStepMessageID
        ), !Task.isCancelled else { return }
        await send(.refreshResponse(
          sessionID: session.id,
          requestID: requestID,
          .success(refresh)
        ))
      } catch {
        guard !Task.isCancelled else { return }
        await send(.refreshResponse(sessionID: session.id, requestID: requestID, .failure(error)))
      }
    }
    .cancellable(id: CancelID.freshness)
  }

  func retryOpening(_ state: inout State, after error: OpenCodeClientError) -> Effect<Action> {
    guard state.pollsServer, state.openingRetries < 5, case .transient = error.retryVerdict(.idempotent) else { return .none }
    state.openingRetries += 1
    state.isLoading = true
    let delay = Duration.seconds(state.openingRetries * 2)
    return .run { [clock] send in
      try await clock.sleep(for: delay)
      await send(.refreshRequested(.open))
    }
    .cancellable(id: CancelID.openingRetry, cancelInFlight: true)
  }

  func applyAuthoritative(
    _ items: [OpenCodeTranscriptItem],
    pageCursor: AuthoritativeRefresh.PageCursor? = nil,
    to state: inout State,
    preserveProjection: Bool,
    closesMissedEvents: Bool = false
  ) {
    state.initialTranscriptIsFresh = true
    state.openingRetries = 0
    acceptWindow(
      items, pageCursor: pageCursor, into: &state,
      preserveProjection: preserveProjection, closesMissedEvents: closesMissedEvents
    )
    // Events received before this request began may describe an unfinished
    // value absent from the REST projection. Reapply by semantic part ID.
    for (id, text) in state.liveText { upsertLiveText(id: id, text: text, streaming: true, in: &state) }
  }

  /// Adopts a newest-messages window and settles the prompts it echoes.
  func acceptWindow(
    _ items: [OpenCodeTranscriptItem],
    pageCursor: AuthoritativeRefresh.PageCursor? = nil,
    into state: inout State,
    preserveProjection: Bool? = nil,
    closesMissedEvents: Bool = false
  ) {
    // A newest window can pass a pending prompt using assistant messages
    // alone. Keep that prompt in paged history rather than appending its
    // targeted echo below the newer replies. Compare messages, not parts:
    // replacing a projected part or removing a notice is not a window jump.
    let windowItemIDs = Set(items.map(\.id))
    let windowIDs = Self.windowMessageIDs(in: items)
    for (id, position) in state.pendingPromptPositions {
      state.pendingPromptPositions[id]?.isBeforeWindow = !windowIDs.isEmpty && !position.precedingMessageIDs.isEmpty
        && windowIDs.isDisjoint(with: position.precedingMessageIDs.union(position.precedingPromptIDs))
    }
    let nonDurableIDs = state.projectedMessageIDs.union(state.echoedPromptIDs).union(state.optimisticPromptIDs).union(state.failedSends.ids)
    let pendingNoticeIDs = state.pendingNoticeIDs
    func isDurable(_ item: OpenCodeTranscriptItem) -> Bool {
      !item.isInProgressText && !item.id.hasPrefix("info-") && !pendingNoticeIDs.contains(item.id)
        && (nonDurableIDs.isEmpty || !nonDurableIDs.contains(Self.messageID(for: item)))
    }
    let complete = pageCursor != nil && pageCursor?.next == nil
    if let history = state.cachedHistory {
      let current = !complete && !items.isEmpty && state.session?.revertMessageID == nil
        && state.historyEntry(for: history)?.updatedAt == state.session?.updatedAt
        && (state.transcriptWatermark == nil || state.transcriptWatermark?.value == pageCursor?.watermark)
        && state.items.suffix(items.count).elementsEqual(items)
      if !current { state.invalidateCachedHistory() }
    }
    let cut = heldRowsCutAtGap(by: windowItemIDs, messages: windowIDs, in: state)
    let dropsUnjoinedRows = cut != nil
    let available = cut?.rows ?? state.items
    let held = complete ? available.filter { windowItemIDs.contains($0.id) || !isDurable($0) } : available
    for id in cut?.dropped ?? [] where state.liveText[id] != nil { state.liveText[id] = nil }
    // From the top until a durable row outside the window: in a long
    // session that's the first row, not every row.
    var hasDurableRows = false
    var allDurableRowsInWindow = true
    var scanned = 0
    for item in held {
      scanned += 1
      guard isDurable(item) else { continue }
      hasDurableRows = true
      if !windowItemIDs.contains(item.id) {
        allDurableRowsInWindow = false
        break
      }
    }
    // The window's first row is near the end: looked for from there.
    let firstFetchedIsDurable = items.first.map { first in
      held.reversed().contains { scanned += 1; return $0.id == first.id && isDurable($0) }
    } ?? false
    TranscriptScan.record(scanned)
    let preserveProjection = preserveProjection ?? (state.isRunning || state.refresh?.followup == .runState)
    if !preserveProjection { state.resetLiveProjection() }
    LabMarks.mark("session_data", sessionID: state.session?.id)
    if let pageCursor { state.noteTranscriptWatermark(pageCursor.watermark) }
    state.initialTranscriptRequestIsExternal = false
    state.isLoading = false
    state.loadError = nil
    if dropsUnjoinedRows || (hasDurableRows && !items.isEmpty && !firstFetchedIsDurable) {
      // Reaching the oldest message once doesn't mean future refreshes can't
      // skip an interval. Reopen the cursor chain so browsing fills that gap.
      if dropsUnjoinedRows || !allDurableRowsInWindow || state.earlierHistory != .unknownEdge {
        state.earlierHistoryGeneration += 1
      }
      state.earlierHistory = .unknownEdge
      state.earlierHistoryInsertionID = nil
      state.earlierHistoryError = nil
    }
    let previousFirstID = state.firstVisibleItemID
    let merged = Self.mergeTranscript(
      fetched: items, into: held,
      preserveInProgressText: preserveProjection,
      optimisticPromptIDs: state.optimisticPromptIDs,
      projectedMessageIDs: preserveProjection ? state.projectedMessageIDs : [],
      echoedPromptIDs: state.echoedPromptIDs,
      pendingNoticeIDs: state.pendingNoticeIDs
    )
    if complete || dropsUnjoinedRows {
      state.cacheableHistoryStartID = nil
    } else if hasDurableRows, let first = items.first, !firstFetchedIsDurable {
      state.cacheableHistoryStartID = merged.first?.id == first.id ? nil : first.id
    }
    if complete && state.isLoadingEarlier {
      state.earlierHistoryGeneration += 1
      state.earlierHistory = .exhausted
      state.earlierHistoryInsertionID = nil
    }
    if !state.isLoadingEarlier, let pageCursor,
       merged.first?.id == items.first?.id,
       !merged.contains(where: { isDurable($0) && !windowItemIDs.contains($0.id) }) {
      if let next = pageCursor.next {
        state.earlierHistory = .paging(cursor: next)
        state.earlierHistoryInsertionID = items.first?.id
      } else {
        state.earlierHistory = .exhausted
        state.earlierHistoryInsertionID = nil
      }
    }
    reconcilePromptEchoes(in: items, state: &state)
    if merged != state.items {
      state.items = merged
      state.syncShellToolStatuses()
    }
    state.joinMissedEvents(through: items, closes: closesMissedEvents)
    state.retainRenderedWindowStart(previousFirstID: previousFirstID)
    state.pinBrowsingWindowIfNeeded()
    settleFailedSends(Self.promptIDs(in: items), in: &state)
    if let revision = PerfTimeline.snapshotApplied(state.session?.id) { state.perfSnapshotRevision = revision }
  }

  private func heldRowsCutAtGap(
    by windowItemIDs: Set<String>,
    messages windowMessageIDs: Set<String>,
    in state: State
  ) -> (rows: [OpenCodeTranscriptItem], dropped: [String])? {
    guard !windowItemIDs.isEmpty, let end = state.missedEventsIndex(in: state.items) else { return nil }
    var scanned = 0
    let joins = state.items[...end].reversed().contains { scanned += 1; return windowItemIDs.contains($0.id) }
    TranscriptScan.record(scanned)
    guard !joins else { return nil }
    let clientMessageIDs = state.optimisticPromptIDs.union(state.echoedPromptIDs).union(state.failedSends.ids)
    let pendingNoticeIDs = state.pendingNoticeIDs
    let newestWindowMessageID = windowMessageIDs.filter { $0.hasPrefix("msg_") }.max()
    var rows: [OpenCodeTranscriptItem] = []
    var dropped: [String] = []
    for (index, item) in state.items.enumerated() {
      let messageID = Self.messageID(for: item)
      let isClientRow = item.id.hasPrefix("info-") || pendingNoticeIDs.contains(item.id) || clientMessageIDs.contains(messageID)
      let outlivesGap = index > end && (
        windowMessageIDs.contains(messageID)
          || newestWindowMessageID.map { messageID.hasPrefix("msg_") && messageID > $0 } == true
      )
      if isClientRow || outlivesGap {
        rows.append(item)
      } else {
        dropped.append(item.id)
      }
    }
    return (rows, dropped)
  }

  /// A send reported as failed reached the server after all: its failed
  /// state goes, here and in `UndeliveredPrompts` (even if this screen never
  /// showed it). A transcript echo has already replaced the bubble's rows;
  /// one still in the inbox keeps its bubble until its echo.
  func settleFailedSends(_ messageIDs: Set<String>, in state: inout State) {
    guard !messageIDs.isEmpty else { return }
    undeliveredPrompts.resolve(messageIDs: messageIDs)
    for id in messageIDs where state.failedSends[id: id] != nil {
      state.failedSends.remove(id: id)
    }
    // Settle any failed send the server turned out to have after all.
    promptOutbox.settle(messageIDs)
  }

  func applyAuthoritativeMessage(
    _ fetched: [OpenCodeTranscriptItem],
    messageID: String,
    to state: inout State,
    preserveProjection: Bool? = nil
  ) {
    LabMarks.mark("session_data", sessionID: state.session?.id)
    let rows = MessageRows(messageID)
    let indexes = state.items.indices.filter { rows.contains(state.items[$0]) }
    guard let insertion = indexes.first else { return }
    // A durable boundary belongs to a part, not the whole message. A sibling
    // tool can have started before this read (so it is not in racedEvents)
    // and still have no REST payload. Use the same protection as page reads.
    let preserveProjection = preserveProjection ?? (state.isRunning || state.refresh?.followup == .runState)
    let replacement: [OpenCodeTranscriptItem]
    if preserveProjection && state.projectedMessageIDs.contains(messageID) {
      replacement = Self.mergeTranscript(
        fetched: fetched, into: indexes.map { state.items[$0] }, projectedMessageIDs: [messageID]
      )
    } else if preserveProjection {
      replacement = Self.preservingInProgressText(fetched, from: indexes.map { state.items[$0] })
    } else {
      replacement = fetched
    }
    if !preserveProjection { state.resetLiveProjection() }
    // A notice shown between this message's parts (a shell finishing after a
    // read, with the next paragraph streamed below it) stays after the part
    // it followed, inside that Used N group. Moved below the whole message it
    // would be an Updates row of its own until a page read placed it.
    var notices: [(after: String, item: OpenCodeTranscriptItem)] = []
    var part = state.items[insertion].id
    for item in state.items[insertion...(indexes.last ?? insertion)] {
      if rows.contains(item) { part = item.id }
      else if case .notice = item { notices.append((part, item)) }
    }
    let noticeIDs = Set(notices.map(\.item.id))
    let replacementIDs = Set(replacement.map(\.id))
    let placed = replacement.flatMap { item in [item] + notices.filter { $0.after == item.id }.map(\.item) }
      + notices.filter { !replacementIDs.contains($0.after) }.map(\.item)
    let previousFirstID = state.firstVisibleItemID
    let replacesInsertionAnchor = state.earlierHistoryInsertionID.map { anchor in
      indexes.contains { state.items[$0].id == anchor }
    } ?? false
    let range = insertion...indexes.last!
    if !state.items[range].elementsEqual(placed) {
      state.items.removeAll { rows.contains($0) || noticeIDs.contains($0.id) }
      state.items.insert(contentsOf: placed, at: min(insertion, state.items.endIndex))
      state.syncShellToolStatuses()
    }
    if replacesInsertionAnchor {
      let target = min(insertion, state.items.endIndex)
      state.earlierHistoryInsertionID = placed.first?.id
        ?? (state.items.indices.contains(target) ? state.items[target].id : nil)
    }
    reconcilePromptEchoes(in: fetched, state: &state)
    for (id, text) in state.liveText where id.hasPrefix("\(messageID)-") {
      upsertLiveText(id: id, text: text, streaming: true, in: &state)
    }
    state.retainRenderedWindowStart(previousFirstID: previousFirstID)
    state.pinBrowsingWindowIfNeeded()
  }

  nonisolated enum UpdatePlacement: Equatable, Sendable {
    case replace
    case before(String)
    case append
  }

  nonisolated struct UpdateStep: Equatable, Sendable {
    var id: String
    var rows: [OpenCodeTranscriptItem]
    var placement: UpdatePlacement
  }

  nonisolated static func holdsRunningCompaction(_ items: [OpenCodeTranscriptItem]) -> Bool {
    items.contains { item in
      if case let .compaction(_, info) = item { info?.status == .running } else { false }
    }
  }

  nonisolated static func planUpdates(
    _ items: [OpenCodeTranscriptItem],
    messageIDs: [String],
    into held: [OpenCodeTranscriptItem],
    isServerRow: (OpenCodeTranscriptItem) -> Bool
  ) -> [UpdateStep]? {
    guard !items.contains(where: { if case .compaction = $0 { true } else { false } }) else { return nil }
    let oldestHeld = held.first(where: isServerRow).map(Self.messageID(for:))
    let newestHeld = held.last(where: isServerRow).map(Self.messageID(for:))
    let isHeld = messageIDs.map { Self.containsMessage($0, in: held) }
    var plan: [UpdateStep] = []
    var anchored = false
    for (index, id) in messageIDs.enumerated() {
      let rows = items.filter(MessageRows(id).contains)
      if isHeld[index] {
        plan.append(UpdateStep(id: id, rows: rows, placement: .replace))
        anchored = true
        continue
      }
      guard !rows.isEmpty else { continue }
      let isOrdered = id.hasPrefix("msg_")
      if !anchored, isOrdered, let oldestHeld, oldestHeld.hasPrefix("msg_"), id < oldestHeld { continue }
      if let next = messageIDs.indices.dropFirst(index + 1).first(where: { isHeld[$0] }) {
        plan.append(UpdateStep(id: id, rows: rows, placement: .before(messageIDs[next])))
      } else if anchored || newestHeld == nil
                  || (isOrdered && newestHeld.map { $0.hasPrefix("msg_") && id > $0 } == true) {
        plan.append(UpdateStep(id: id, rows: rows, placement: .append))
        anchored = true
      } else {
        return nil
      }
    }
    return plan
  }

  nonisolated static func mergingTranscriptUpdates(
    _ updates: OpenCodeTranscriptUpdates,
    into held: [OpenCodeTranscriptItem]
  ) -> [OpenCodeTranscriptItem]? {
    guard !updates.hasMore, !held.isEmpty, !holdsRunningCompaction(held),
          let plan = planUpdates(
            updates.messages.flatMap(\.items), messageIDs: updates.messages.map(\.id), into: held,
            isServerRow: { !$0.id.hasPrefix("info-") }
          ) else { return nil }
    var result = held
    for step in plan {
      switch step.placement {
      case .replace:
        let rows = MessageRows(step.id)
        guard let first = result.firstIndex(where: rows.contains) else { continue }
        result.removeAll(where: rows.contains)
        result.insert(contentsOf: step.rows, at: min(first, result.endIndex))
      case let .before(nextID):
        let index = result.firstIndex(where: MessageRows(nextID).contains) ?? result.endIndex
        result.insert(contentsOf: step.rows, at: index)
      case .append:
        let end = result.lastIndex { !$0.id.hasPrefix("info-") }.map { $0 + 1 } ?? result.startIndex
        result.insert(contentsOf: step.rows, at: end)
      }
    }
    return result
  }

  func applyAuthoritativeUpdates(
    _ items: [OpenCodeTranscriptItem],
    messageIDs: [String],
    to state: inout State,
    preserveProjection: Bool,
    closesMissedEvents: Bool
  ) -> Bool {
    let clientMessageIDs = state.optimisticPromptIDs.union(state.echoedPromptIDs).union(state.failedSends.ids)
    let pendingNoticeIDs = state.pendingNoticeIDs
    func isServerRow(_ item: OpenCodeTranscriptItem) -> Bool {
      !item.id.hasPrefix("info-") && !pendingNoticeIDs.contains(item.id)
        && !clientMessageIDs.contains(Self.messageID(for: item))
    }
    if state.missedEvents != nil {
      guard let end = state.missedEventsIndex(in: state.items), end == state.items.count - 1 else { return false }
    }
    guard let plan = Self.planUpdates(items, messageIDs: messageIDs, into: state.items, isServerRow: isServerRow),
          (state.missedEvents == nil && state.cachedHistory == nil) || plan.count == messageIDs.count else { return false }
    let optimisticPromptIDs = state.optimisticPromptIDs
    for step in plan {
      switch step.placement {
      case .replace:
        applyAuthoritativeMessage(step.rows, messageID: step.id, to: &state, preserveProjection: preserveProjection)
      case let .before(nextID):
        let previousFirstID = state.firstVisibleItemID
        let anchor = MessageRows(nextID)
        let index = state.items.firstIndex(where: anchor.contains) ?? state.items.endIndex
        state.items.insert(contentsOf: step.rows, at: index)
        state.retainRenderedWindowStart(previousFirstID: previousFirstID)
      case .append:
        let previousFirstID = state.firstVisibleItemID
        let end = state.items.lastIndex { item in
          !item.id.hasPrefix("info-")
            && TranscriptEntry.promptID(for: item).map(optimisticPromptIDs.contains) != true
        }.map { $0 + 1 } ?? state.items.startIndex
        state.items.insert(contentsOf: step.rows, at: end)
        state.retainRenderedWindowStart(previousFirstID: previousFirstID)
      }
      if case .replace = step.placement { continue }
      LabMarks.mark("session_data", sessionID: state.session?.id)
      reconcilePromptEchoes(in: step.rows, state: &state)
      state.syncShellToolStatuses()
    }
    if state.missedEvents != nil {
      if closesMissedEvents {
        state.missedEvents = nil
      } else {
        state.joinMissedEvents(through: items, closes: false)
      }
    }
    if let edge = state.cachedHistory?.edge, state.items.first?.id != edge.id {
      state.invalidateCachedHistory()
    }
    state.initialTranscriptIsFresh = true
    state.initialTranscriptRequestIsExternal = false
    state.isLoading = false
    state.loadError = nil
    state.pinBrowsingWindowIfNeeded()
    settleFailedSends(Self.promptIDs(in: items), in: &state)
    return true
  }
}
