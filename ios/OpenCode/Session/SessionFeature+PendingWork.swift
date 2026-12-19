import ComposableArchitecture
import Foundation

extension SessionFeature.State {
  nonisolated enum PendingWorkKind: Hashable, Sendable {
    case requests, inbox
  }

  nonisolated struct PendingWorkPacing: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
      case due, cooling, owed
    }

    var phases: [PendingWorkKind: Phase] = [:]
    var generation = 0
    var requestsEventSinceFamilyGrew = false
  }
}

extension SessionFeature {
  static let pendingWorkReadSpacing: Duration = .seconds(1)

  /// Stops every timed read of the server: the pending-work polls and the
  /// watchdog. Requests that answer the person (replies, sends) carry on.
  func quietServerPolling(_ state: inout State) -> Effect<Action> {
    state.pendingWorkPollSeconds = nil
    return .merge(
      [CancelID.requests, .inbox, .inboxFetch, .requestsRetry, .requestsChanged].map { Effect.cancel(id: $0) }
        + [resetPendingWorkPacing(&state), stopWatchdog(&state)]
    )
  }

  /// Back in front (or uncovered) with the server reachable: polls and the
  /// watchdog start again at once, and a request read that was owed its
  /// retry gets it. Back from the background, the timer starts without a
  /// read when the stream brought every change meanwhile, or when Home
  /// starts a stream that was healthy over (its connection reads them).
  func resumeServerPolling(_ state: inout State, fromBackground: Bool = false) -> Effect<Action> {
    guard state.pollsServer, state.session != nil else { return .none }
    let watchdog = watchdog(&state)
    guard state.hasRenderedFirstContentFrame else { return watchdog }
    let owesRetry = state.requestFailureAwaitingReconnect && state.requestLoadAttempt == nil
    guard !owesRetry else { return .merge(watchdog, startPendingWork(&state, attempt: .reconnect)) }
    let streamReads = fromBackground
      && (streamCoveredAbsence(state) || (state.streamIsHealthy && streamRestartsOnReturn(state)))
    return .merge(watchdog, pollPendingWork(&state, readsNow: !streamReads))
  }

  /// Permission/question prompts and queued input are both ephemeral server
  /// state. The stream's events read them when they change
  /// (`requestPendingWork`); one timer re-reads both while the session is
  /// open, as a safety net for an event the stream lost (or, on a stream not
  /// yet proven, as their only source). (Re)starting it reads at once and
  /// adopts the cadence the session warrants (`pendingWorkPollCadence`).
  /// Nothing reads while the server isn't answering; in the background (a
  /// reconnect during a call) or under a cover it reads once, and the return
  /// or the uncover starts the timer. Each loop waits for its own read
  /// before the next tick, so a slow server isn't asked again over it.
  func pollPendingWork(_ state: inout State, readsNow: Bool = true) -> Effect<Action> {
    guard let session = state.session, state.requestsConnectionIsAvailable else {
      state.pendingWorkPollSeconds = nil
      return .none
    }
    let seconds = state.pendingWorkPollCadence
    let repeats = state.pollsServer
    state.pendingWorkPollSeconds = repeats ? seconds : nil
    let paced = sessionTimers.pendingWorkPacing
    let immediate: Effect<Action> = paced && readsNow
      ? .merge(requestPendingWork(.requests, &state), requestPendingWork(.inbox, &state))
      : .none
    let server = state.server
    let family = state.familySessions.map(\.id)
    let extraDirectories = Self.activeChildDirectories(in: state, rootDirectory: session.directory)
    // Tests that drive the watchdog's TestClock drive these sleeps too.
    let clock = watchdogClock ?? AnyClock(ContinuousClock())
    let requests = Effect<Action>.run { send in
      var reads = !paced && readsNow
      while !Task.isCancelled {
        if reads {
          await readPendingRequests(server: server, session: session, family: family, extraDirectories: extraDirectories, send: send)
        }
        reads = true
        guard repeats else { return }
        try await clock.sleep(for: .seconds(seconds))
      }
    }
    .cancellable(id: CancelID.requests, cancelInFlight: true)
    let inbox = Effect<Action>.run { send in
      var reads = !paced && readsNow
      while !Task.isCancelled {
        if reads {
          await readQueuedInputs(server: server, sessionID: session.id, send: send)
        }
        reads = true
        guard repeats else { return }
        try await clock.sleep(for: .seconds(seconds))
      }
    }
    .cancellable(id: CancelID.inbox, cancelInFlight: true)
    return .merge(immediate, requests, inbox)
  }

  func requestPendingWork(_ kind: State.PendingWorkKind, _ state: inout State) -> Effect<Action> {
    guard state.session != nil else { return .none }
    guard sessionTimers.pendingWorkPacing else { return readPendingWork(kind, state) }
    switch state.pendingWorkPacing.phases[kind] {
    case nil:
      state.pendingWorkPacing.phases[kind] = .due
      return .send(.pendingWorkDue(kind))
    case .cooling:
      state.pendingWorkPacing.phases[kind] = .owed
      return .none
    case .due, .owed:
      return .none
    }
  }

  func pendingWorkDue(_ kind: State.PendingWorkKind, _ state: inout State) -> Effect<Action> {
    guard state.pendingWorkPacing.phases[kind] == .due else { return .none }
    return startPacedRead(kind, &state)
  }

  func pendingWorkCooled(_ kind: State.PendingWorkKind, generation: Int, _ state: inout State) -> Effect<Action> {
    guard generation == state.pendingWorkPacing.generation,
          let phase = state.pendingWorkPacing.phases[kind] else { return .none }
    guard phase == .owed else {
      state.pendingWorkPacing.phases[kind] = nil
      return .none
    }
    return startPacedRead(kind, &state)
  }

  private func startPacedRead(_ kind: State.PendingWorkKind, _ state: inout State) -> Effect<Action> {
    state.pendingWorkPacing.phases[kind] = .cooling
    let generation = state.pendingWorkPacing.generation
    let clock = clock
    return .merge(
      readPendingWork(kind, state),
      .run { send in
        try await clock.sleep(for: Self.pendingWorkReadSpacing)
        await send(.pendingWorkCooled(kind, generation: generation))
      }
      .cancellable(id: CancelID.pendingWorkCooldown(kind), cancelInFlight: true)
    )
  }

  private func resetPendingWorkPacing(_ state: inout State) -> Effect<Action> {
    guard !state.pendingWorkPacing.phases.isEmpty else { return .none }
    state.pendingWorkPacing.phases = [:]
    state.pendingWorkPacing.generation &+= 1
    return .merge(.cancel(id: CancelID.pendingWorkCooldown(.requests)), .cancel(id: CancelID.pendingWorkCooldown(.inbox)))
  }

  private func readPendingWork(_ kind: State.PendingWorkKind, _ state: State) -> Effect<Action> {
    guard let session = state.session else { return .none }
    switch kind {
    case .requests: return refreshRequests(state)
    case .inbox: return fetchQueuedInputs(server: state.server, sessionID: session.id)
    }
  }

  func fetchQueuedInputs(server: OpenCodeServer, sessionID: String) -> Effect<Action> {
    .run { send in await readQueuedInputs(server: server, sessionID: sessionID, send: send) }
      .cancellable(id: CancelID.inboxFetch, cancelInFlight: true)
  }

  private func readQueuedInputs(server: OpenCodeServer, sessionID: String, send: Send<Action>) async {
    if let inputs = try? await openCodeClient.pendingInputs(server, sessionID) {
      guard !Task.isCancelled else { return }
      await send(.pendingInputsResponse(sessionID: sessionID, inputs))
    }
  }

  func startPendingWork(_ state: inout State, attempt: State.RequestLoadAttempt) -> Effect<Action> {
    guard state.session != nil else { return .none }
    state.requestLoadAttempt = attempt
    state.requestLoadError = nil
    state.requestArrivalsAreLive = false
    return .merge(resetPendingWorkPacing(&state), pollPendingWork(&state))
  }

  /// A running poll keeps the cadence it started with; restart it when the
  /// stream's health warrants another. `timedReadCadence`'s watch calls this.
  func retunePendingWork(_ state: inout State) -> Effect<Action> {
    guard let running = state.pendingWorkPollSeconds, running != state.pendingWorkPollCadence else { return .none }
    return pollPendingWork(&state)
  }

  /// The stream connected (again): what it may have missed while it was down
  /// is read now, as `requestsConnectionChanged(true)` does after an outage,
  /// and a running poll restarts at the cadence the healthy stream warrants.
  func pendingWorkAfterStreamConnected(_ state: inout State) -> Effect<Action> {
    state.pendingWorkPollSeconds == nil ? .none : pollPendingWork(&state)
  }

  func requestsEventArrived(_ state: inout State) -> Effect<Action> {
    state.pendingWorkPacing.requestsEventSinceFamilyGrew = true
    return requestPendingWork(.requests, &state)
  }

  func pendingWorkAfterFamilyGrew(_ state: inout State) -> Effect<Action> {
    guard state.pendingWorkPacing.requestsEventSinceFamilyGrew else { return .none }
    state.pendingWorkPacing.requestsEventSinceFamilyGrew = false
    return requestPendingWork(.requests, &state)
  }

  private static func activeChildDirectories(in state: State, rootDirectory: String) -> [String] {
    let hotIDs = state.activeFamilySessionIDs.union(state.waitingSessionIDs)
    var seen: Set<String> = [rootDirectory]
    var result: [String] = []
    for member in state.familySessions where hotIDs.contains(member.id) {
      if !member.directory.isEmpty, seen.insert(member.directory).inserted {
        result.append(member.directory)
      }
    }
    for dir in state.formRequests.compactMap(\.locationDirectory) where !dir.isEmpty {
      if seen.insert(dir).inserted {
        result.append(dir)
      }
    }
    return result
  }

  func refreshRequests(_ state: State) -> Effect<Action> {
    guard let session = state.session else { return .none }
    let server = state.server
    let family = state.familySessions.map(\.id)
    let extraDirectories = Self.activeChildDirectories(in: state, rootDirectory: session.directory)
    return .run { send in await readPendingRequests(server: server, session: session, family: family, extraDirectories: extraDirectories, send: send) }
      .cancellable(id: CancelID.requestsChanged, cancelInFlight: true)
  }

  /// Reads the requests pending anywhere in the selected session's family,
  /// including active subagents running in a secondary worktree directory.
  private func readPendingRequests(
    server: OpenCodeServer,
    session: OpenCodeSession,
    family: [String],
    extraDirectories: [String] = [],
    send: Send<Action>
  ) async {
    do throws(OpenCodeClientError) {
      var requests = try await openCodeClient.familyPendingRequests(server, family, session.directory)
      for dir in extraDirectories {
        let extra: OpenCodePendingRequests
        do throws(OpenCodeClientError) {
          extra = try await openCodeClient.familyPendingRequests(server, family, dir)
        } catch {
          if error.isLocationMissing { continue }
          throw error
        }
        for perm in extra.permissions where !requests.permissions.contains(where: { $0.id == perm.id }) {
          requests.permissions.append(perm)
        }
        for form in extra.forms where !requests.forms.contains(where: { $0.id == form.id }) {
          requests.forms.append(form)
        }
      }
      await send(.pendingRequestsResponse(sessionID: session.id, .success(requests)))
    } catch {
      await send(.pendingRequestsResponse(sessionID: session.id, .failure(error)))
    }
  }
}
