import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
extension SessionFeatureTests {
  nonisolated private func countPendingWorkReads(_ values: inout DependencyValues, log: LockIsolated<[String]>) {
    values.openCodeClient.familyPendingRequests = { _, _, _ in
      log.withValue { $0.append("requests") }
      return .init(permissions: [], forms: [])
    }
    values.openCodeClient.pendingInputs = { _, _ in
      log.withValue { $0.append("inbox") }
      return []
    }
  }

  nonisolated private func reads(_ name: String, in log: LockIsolated<[String]>) -> Int {
    log.value.filter { $0 == name }.count
  }

  private func pacedState(_ id: String) -> SessionFeature.State {
    pacedState(testSession(id: id, title: "Paced"))
  }

  private func pacedState(_ session: OpenCodeSession) -> SessionFeature.State {
    var state = makeState(session: session, hasRenderedFirstContentFrame: true)
    state.streamIsHealthy = true
    state.streamSupportsProjection = true
    return state
  }

  @Test func streamEventsReadPendingWorkAtOnceAndAtMostOnceASecondPerKind() async {
    let clock = TestClock()
    let log = LockIsolated<[String]>([])
    let store = TestStore(initialState: pacedState("ses_events")) { SessionFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.sessionTimers.pendingWorkPacing = true
      countPendingWorkReads(&$0, log: log)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.requestsChanged)
    #expect(await eventually { self.reads("requests", in: log) == 1 })
    #expect(reads("inbox", in: log) == 0)
    await store.send(.inputEnqueued(nil))
    #expect(await eventually { self.reads("inbox", in: log) == 1 })
    #expect(reads("requests", in: log) == 1)

    for _ in 0..<3 { await store.send(.requestsChanged) }
    await store.send(.pendingInputsRequested(sessionID: "ses_events"))
    #expect(store.state.pendingWorkPacing.phases == [.requests: .owed, .inbox: .owed])
    await clock.advance(by: .milliseconds(999))
    #expect(reads("requests", in: log) == 1)
    #expect(reads("inbox", in: log) == 1)

    await clock.advance(by: .milliseconds(1))
    #expect(await eventually { self.reads("requests", in: log) == 2 && self.reads("inbox", in: log) == 2 })
    await clock.advance(by: .seconds(1))
    #expect(await eventually { store.state.pendingWorkPacing.phases.isEmpty })
    #expect(reads("requests", in: log) == 2)
    #expect(reads("inbox", in: log) == 2)

    await store.send(.requestsChanged)
    #expect(await eventually { self.reads("requests", in: log) == 3 })
    #expect(reads("inbox", in: log) == 2)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aFamilyThatGrowsAfterARequestEventReadsRequestsOnceMore() async {
    let clock = TestClock()
    let log = LockIsolated<[String]>([])
    let root = testSession(id: "ses_root", title: "Root")
    let child = testSession(id: "ses_child", title: "Child", parentID: root.id)
    let other = testSession(id: "ses_other", title: "Other", parentID: root.id)
    var state = pacedState(root)
    state.familyRootID = root.id
    state.familySessions = [root]
    state.pendingWorkPollSeconds = SessionFeature.State.safetyPendingWorkSeconds
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.sessionTimers.pendingWorkPacing = true
      countPendingWorkReads(&$0, log: log)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.familyResponse(.success(.init(sessions: [root, child], activeSessionIDs: [child.id]))))
    #expect(store.state.familySessions.map(\.id) == [root.id, child.id])
    #expect(store.state.pendingWorkPacing.phases.isEmpty, "No request event since: nothing to re-read")

    await store.send(.requestsChanged)
    #expect(await eventually { self.reads("requests", in: log) == 1 })
    await clock.advance(by: .seconds(1))
    #expect(await eventually { store.state.pendingWorkPacing.phases.isEmpty })

    await store.send(.familyResponse(.success(.init(sessions: [child, root], activeSessionIDs: [child.id]))))
    #expect(store.state.pendingWorkPacing.phases.isEmpty, "The same members in another order")
    #expect(store.state.pendingWorkPacing.requestsEventSinceFamilyGrew)

    await store.send(.familyResponse(.success(.init(sessions: [root, child, other], activeSessionIDs: [child.id, other.id]))))
    #expect(await eventually { self.reads("requests", in: log) == 2 })
    #expect(!store.state.pendingWorkPacing.requestsEventSinceFamilyGrew)
    await clock.advance(by: .seconds(1))
    #expect(await eventually { store.state.pendingWorkPacing.phases.isEmpty })
    #expect(reads("requests", in: log) == 2)
    #expect(reads("inbox", in: log) == 0)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func runAndSessionEventsReadNoPendingWork() async {
    let clock = TestClock()
    let log = LockIsolated<[String]>([])
    let root = testSession(id: "ses_runs", title: "Runs")
    let child = testSession(id: "ses_a", title: "A", parentID: root.id)
    var state = pacedState(root)
    state.familySessions = [root, child]
    state.requestsConnectionIsAvailable = false
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.sessionTimers.pendingWorkPacing = true
      countPendingWorkReads(&$0, log: log)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.requestsConnectionChanged(true))
    #expect(store.state.pendingWorkPollSeconds == SessionFeature.State.safetyPendingWorkSeconds)
    #expect(await eventually { self.reads("requests", in: log) == 1 && self.reads("inbox", in: log) == 1 })
    await clock.advance(by: .seconds(1))
    #expect(await eventually { store.state.pendingWorkPacing.phases.isEmpty })

    await store.send(.familyRunStateChanged(sessionID: child.id, isRunning: true))
    await store.send(.familyRunStateChanged(sessionID: "ses_unrelated", isRunning: true))
    await store.send(.activeSessionsRead([child.id]))
    await store.send(.contentBatch(sessionID: root.id, events: [.stepStarted(messageID: "msg_1")]))
    await store.send(.familyRunStateChanged(sessionID: "ses_unrelated", isRunning: false))
    await store.send(.familyRunStateChanged(sessionID: child.id, isRunning: false))
    await store.send(.familySessionDeleted(child.id))
    #expect(store.state.pendingWorkPacing.phases.isEmpty)
    await clock.advance(by: .seconds(1))
    #expect(reads("requests", in: log) == 1)
    #expect(reads("inbox", in: log) == 1)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aHealthyStreamReadsPendingWorkOnATimerOnlyEveryTwoMinutes() async {
    let clock = TestClock()
    let log = LockIsolated<[String]>([])
    var state = pacedState("ses_safety")
    state.requestsConnectionIsAvailable = false
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.sessionTimers.watchdog = true
      $0.sessionTimers.pendingWorkPacing = true
      $0.serverLink.streamSilence = { _ in Duration.zero }
      countPendingWorkReads(&$0, log: log)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.requestsConnectionChanged(true))
    #expect(store.state.pendingWorkPollSeconds == 120)
    #expect(await eventually { self.reads("requests", in: log) == 1 && self.reads("inbox", in: log) == 1 })

    await store.send(.familyRunStateChanged(sessionID: "ses_child", isRunning: true))
    #expect(store.state.pendingWorkPollSeconds == 120, "A run keeps the safety cadence")
    await clock.advance(by: .seconds(119))
    #expect(reads("requests", in: log) == 1)
    #expect(reads("inbox", in: log) == 1)

    await clock.advance(by: .seconds(1))
    #expect(await eventually { self.reads("requests", in: log) == 2 && self.reads("inbox", in: log) == 2 })
    await clock.advance(by: .seconds(119))
    #expect(reads("requests", in: log) == 2)
    #expect(reads("inbox", in: log) == 2)
    await clock.advance(by: .seconds(1))
    #expect(await eventually { self.reads("requests", in: log) == 3 && self.reads("inbox", in: log) == 3 })
    await store.skipInFlightEffects(strict: false)
  }

  @Test func theBackgroundReadsNothingOnATimerAndTheReturnReadsAtOnce() async {
    let clock = TestClock()
    let log = LockIsolated<[String]>([])
    var state = pacedState("ses_background")
    state.requestsConnectionIsAvailable = false
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.sessionTimers.watchdog = true
      $0.sessionTimers.pendingWorkPacing = true
      $0.serverLink.streamSilence = { _ in Duration.zero }
      countPendingWorkReads(&$0, log: log)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.requestsConnectionChanged(true))
    #expect(await eventually { self.reads("requests", in: log) == 1 && self.reads("inbox", in: log) == 1 })
    await store.send(.requestsChanged)
    #expect(store.state.pendingWorkPacing.phases[.requests] == .owed)

    await store.send(.sceneActiveChanged(false))
    await store.send(.sceneEnteredBackground)
    #expect(store.state.pendingWorkPollSeconds == nil)
    #expect(store.state.pendingWorkPacing.phases.isEmpty)
    #expect(store.state.watchdogSchedule == nil)
    await clock.advance(by: .seconds(600))
    #expect(reads("requests", in: log) == 1)
    #expect(reads("inbox", in: log) == 1)

    await store.send(.sceneActiveChanged(true))
    #expect(store.state.pendingWorkPollSeconds == 120)
    #expect(await eventually { self.reads("requests", in: log) == 2 && self.reads("inbox", in: log) == 2 })
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aStreamReconnectReadsPendingWorkAtOnce() async {
    let clock = TestClock()
    let log = LockIsolated<[String]>([])
    var state = pacedState("ses_reconnect")
    state.pendingWorkPollSeconds = SessionFeature.State.safetyPendingWorkSeconds
    state.nextRefreshID = 1
    state.refresh = .init(id: 1, reason: .open)
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.sessionTimers.pendingWorkPacing = true
      $0.openCodeClient.runningShells = { _, _ in [] }
      countPendingWorkReads(&$0, log: log)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.eventStreamConnected(testServer))
    #expect(store.state.pendingWorkPollSeconds == SessionFeature.State.safetyPendingWorkSeconds)
    #expect(await eventually { self.reads("requests", in: log) == 1 && self.reads("inbox", in: log) == 1 })
    await store.skipInFlightEffects(strict: false)
  }
}
