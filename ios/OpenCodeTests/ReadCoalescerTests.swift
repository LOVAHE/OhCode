import ComposableArchitecture
import Foundation
import Synchronization
import Testing
@testable import OpenCode

struct ReadCoalescerTests {
  private let key = OpenCodeReadCoalescer.Key(serverID: "server", target: "/api/session/active?")

  nonisolated private static func answer(_ text: String) -> OpenCodeClient.MeasuredResponse {
    .init(data: Data(text.utf8), requestID: text, correlation: .init())
  }

  @Test func readsAskedTogetherShareOneRequest() async throws {
    let coalescer = OpenCodeReadCoalescer()
    let sent = LockIsolated(0)
    let gate = AsyncStream<Void>.makeStream()
    let operation: @Sendable () async -> OpenCodeReadCoalescer.Outcome = {
      sent.withValue { $0 += 1 }
      for await _ in gate.stream { break }
      return .success(Self.answer("one"))
    }
    async let first = coalescer.read(key, reusesAnswers: false, operation)
    #expect(await eventually(wallClock: true) { sent.value == 1 })
    async let second = coalescer.read(key, reusesAnswers: false, operation)
    try await Task.sleep(for: .milliseconds(50))
    gate.continuation.yield(); gate.continuation.finish()
    let answers = try await [first.get().requestID, second.get().requestID]
    #expect(answers == ["one", "one"])
    #expect(sent.value == 1)
  }

  @Test func anAnswerStandsForTheWindowOnlyWhileTheStreamIsLive() async throws {
    let now = Mutex(ContinuousClock.now)
    let coalescer = OpenCodeReadCoalescer(now: { now.withLock { $0 } })
    let sent = LockIsolated(0)
    let operation: @Sendable () async -> OpenCodeReadCoalescer.Outcome = {
      let count = sent.withValue { $0 += 1; return $0 }
      return .success(Self.answer("\(count)"))
    }
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "1")
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "1")
    #expect(try await coalescer.read(key, reusesAnswers: false, operation).get().requestID == "2")
    now.withLock { $0 = $0.advanced(by: OpenCodeReadCoalescer.window) }
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "3")
    #expect(sent.value == 3)
  }

  @Test func aChangeOnTheServerEndsTheEpoch() async throws {
    let coalescer = OpenCodeReadCoalescer()
    let sent = LockIsolated(0)
    let operation: @Sendable () async -> OpenCodeReadCoalescer.Outcome = {
      let count = sent.withValue { $0 += 1; return $0 }
      return .success(Self.answer("\(count)"))
    }
    _ = await coalescer.read(key, reusesAnswers: true, operation)
    coalescer.invalidate(serverID: "elsewhere")
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "1")
    coalescer.invalidate(serverID: key.serverID)
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "2")
    let other = OpenCodeReadCoalescer.Key(serverID: key.serverID, target: "/api/session/active?limit=1")
    #expect(try await coalescer.read(other, reusesAnswers: true, operation).get().requestID == "3")
  }

  @Test func aReadStartedBeforeAChangeIsNeverJoined() async throws {
    let coalescer = OpenCodeReadCoalescer()
    let sent = LockIsolated(0)
    let gate = AsyncStream<Void>.makeStream()
    let operation: @Sendable () async -> OpenCodeReadCoalescer.Outcome = {
      let count = sent.withValue { $0 += 1; return $0 }
      if count == 1 { for await _ in gate.stream { break } }
      return .success(Self.answer("\(count)"))
    }
    async let stale = coalescer.read(key, reusesAnswers: true, operation)
    #expect(await eventually(wallClock: true) { sent.value == 1 })
    coalescer.invalidate(serverID: key.serverID)
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "2")
    gate.continuation.yield(); gate.continuation.finish()
    #expect(try await stale.get().requestID == "1")
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "2")
  }

  @Test func aFailureIsNeverReused() async throws {
    let coalescer = OpenCodeReadCoalescer()
    let sent = LockIsolated(0)
    let operation: @Sendable () async -> OpenCodeReadCoalescer.Outcome = {
      let count = sent.withValue { $0 += 1; return $0 }
      return count == 1 ? .failure(.unreachable(.timedOut)) : .success(Self.answer("\(count)"))
    }
    await #expect(throws: OpenCodeClientError.self) { try await coalescer.read(key, reusesAnswers: true, operation).get() }
    #expect(try await coalescer.read(key, reusesAnswers: true, operation).get().requestID == "2")
  }

  @Test func turnedOffItAlwaysAsks() async throws {
    let coalescer = OpenCodeReadCoalescer(isEnabled: false)
    let sent = LockIsolated(0)
    let operation: @Sendable () async -> OpenCodeReadCoalescer.Outcome = {
      let count = sent.withValue { $0 += 1; return $0 }
      return .success(Self.answer("\(count)"))
    }
    _ = await coalescer.read(key, reusesAnswers: true, operation)
    _ = await coalescer.read(key, reusesAnswers: true, operation)
    #expect(sent.value == 2)
  }

  @Test func identicalGetsThroughTheClientShareOneRequestAndAMutationEndsTheWindow() async throws {
    let reads = LockIsolated(0)
    let fixture = WireFixture { request in
      switch (request.method, request.path) {
      case ("GET", "/api/session/active"):
        reads.withValue { $0 += 1 }
        return .json(status: 200, body: #"{"data":{"ses_1":{"type":"busy"}}}"#)
      default:
        return .status(204)
      }
    }
    defer { fixture.close() }
    let coalescer = OpenCodeReadCoalescer()
    try await withDependencies {
      $0.readCoalescer = coalescer
      $0.serverLink.streamIsOpen = { _ in true }
      $0.serverLink.streamSilence = { _ in .seconds(1) }
    } operation: {
      #expect(try await OpenCodeClient.liveValue.isSessionActive(fixture.server, "ses_1"))
      #expect(try await OpenCodeClient.liveValue.isSessionActive(fixture.server, "ses_1"))
      #expect(reads.value == 1)
      try await OpenCodeClient.liveValue.moveSession(fixture.server, "ses_1", "/work/repo")
      #expect(try await OpenCodeClient.liveValue.isSessionActive(fixture.server, "ses_1"))
      #expect(reads.value == 2)
    }
  }
}

struct RunWatchTests {
  @Test func theRunsEndReleasesAWait() async throws {
    let watch = OpenCodeRunWatch()
    #expect(watch.mark(serverID: "s", sessionID: "ses_1") == nil)
    watch.streamOpened(serverID: "s")
    watch.observe(.executionStarted(sessionID: "ses_1"), serverID: "s")
    let mark = try #require(watch.mark(serverID: "s", sessionID: "ses_1"))
    #expect(mark == .init(ends: 0, isRunning: true))
    async let outcome = watch.waitForEnd(serverID: "s", sessionID: "ses_1", after: mark)
    try? await Task.sleep(for: .milliseconds(50))
    watch.observe(.executionEnded(sessionID: "ses_2"), serverID: "s")
    watch.observe(.executionEnded(sessionID: "ses_1"), serverID: "s")
    #expect(await outcome == .idle)
  }

  @Test func anEndBeforeTheWaitBeganReleasesItAtOnce() async throws {
    let watch = OpenCodeRunWatch()
    watch.streamOpened(serverID: "s")
    let mark = try #require(watch.mark(serverID: "s", sessionID: "ses_1"))
    watch.observe(.executionStarted(sessionID: "ses_1"), serverID: "s")
    watch.observe(.executionEnded(sessionID: "ses_1"), serverID: "s")
    #expect(await watch.waitForEnd(serverID: "s", sessionID: "ses_1", after: mark) == .idle)
  }

  @Test func theNextRunKeepsTheWaitUntilItEndsToo() async throws {
    let watch = OpenCodeRunWatch()
    watch.streamOpened(serverID: "s")
    let mark = try #require(watch.mark(serverID: "s", sessionID: "ses_1"))
    watch.observe(.executionStarted(sessionID: "ses_1"), serverID: "s")
    watch.observe(.executionEnded(sessionID: "ses_1"), serverID: "s")
    watch.observe(.executionStarted(sessionID: "ses_1"), serverID: "s")
    let done = LockIsolated(false)
    let waiting = Task {
      let outcome = await watch.waitForEnd(serverID: "s", sessionID: "ses_1", after: mark)
      done.setValue(true)
      return outcome
    }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(!done.value)
    watch.observe(.executionEnded(sessionID: "ses_1"), serverID: "s")
    #expect(await waiting.value == .idle)
  }

  @Test func theStreamEndingHandsTheWaitBack() async throws {
    let watch = OpenCodeRunWatch()
    watch.streamOpened(serverID: "s")
    watch.streamOpened(serverID: "s")
    let mark = try #require(watch.mark(serverID: "s", sessionID: "ses_1"))
    async let outcome = watch.waitForEnd(serverID: "s", sessionID: "ses_1", after: mark)
    try? await Task.sleep(for: .milliseconds(50))
    watch.streamEnded(serverID: "s")
    #expect(watch.mark(serverID: "s", sessionID: "ses_1") != nil, "Another stream to the server is still open")
    watch.streamEnded(serverID: "s")
    #expect(await outcome == .streamLost)
    #expect(watch.mark(serverID: "s", sessionID: "ses_1") == nil)
  }

  @Test func withAStreamOpenTheWaitNeverLongPolls() async throws {
    let waits = LockIsolated(0)
    let probes = LockIsolated(0)
    let fixture = WireFixture { request in
      switch (request.method, request.path) {
      case ("POST", "/api/experimental/session/ses_1/wait"):
        waits.withValue { $0 += 1 }
        return .status(204)
      case ("GET", "/api/session/active"):
        probes.withValue { $0 += 1 }
        return .json(status: 200, body: #"{"data":{"ses_1":{"type":"busy"}}}"#)
      default:
        return .status(404)
      }
    }
    defer { fixture.close() }
    let watch = OpenCodeRunWatch()
    let serverID = fixture.server.persistenceID
    watch.streamOpened(serverID: serverID)
    try await withDependencies {
      $0.runWatch = watch
      $0.continuousClock = ImmediateClock()
    } operation: {
      async let waited: Void = OpenCodeClient.liveValue.waitForIdle(fixture.server, "ses_1")
      #expect(await eventually(wallClock: true) { probes.value == 1 })
      try await Task.sleep(for: .milliseconds(50))
      watch.observe(.executionEnded(sessionID: "ses_1"), serverID: serverID)
      try await waited
    }
    #expect(waits.value == 0)
    #expect(probes.value == 1)
  }

  @Test func withAStreamOpenAnIdleSessionNeedsNoWait() async throws {
    let waits = LockIsolated(0)
    let fixture = WireFixture { request in
      switch (request.method, request.path) {
      case ("POST", "/api/experimental/session/ses_1/wait"):
        waits.withValue { $0 += 1 }
        return .status(204)
      case ("GET", "/api/session/active"):
        return .json(status: 200, body: #"{"data":{}}"#)
      default:
        return .status(404)
      }
    }
    defer { fixture.close() }
    let watch = OpenCodeRunWatch()
    watch.streamOpened(serverID: fixture.server.persistenceID)
    try await withDependencies {
      $0.runWatch = watch
    } operation: {
      try await OpenCodeClient.liveValue.waitForIdle(fixture.server, "ses_1")
    }
    #expect(waits.value == 0)
  }

  @Test func theStreamDroppingMidWaitFallsBackToTheLongPoll() async throws {
    let waits = LockIsolated(0)
    let fixture = WireFixture { request in
      switch (request.method, request.path) {
      case ("POST", "/api/experimental/session/ses_1/wait"):
        waits.withValue { $0 += 1 }
        return .status(204)
      case ("GET", "/api/session/active"):
        return .json(status: 200, body: #"{"data":{"ses_1":{"type":"busy"}}}"#)
      default:
        return .status(404)
      }
    }
    defer { fixture.close() }
    let watch = OpenCodeRunWatch()
    let serverID = fixture.server.persistenceID
    watch.streamOpened(serverID: serverID)
    try await withDependencies {
      $0.runWatch = watch
      $0.continuousClock = ImmediateClock()
    } operation: {
      async let waited: Void = OpenCodeClient.liveValue.waitForIdle(fixture.server, "ses_1")
      try await Task.sleep(for: .milliseconds(100))
      #expect(waits.value == 0)
      watch.streamEnded(serverID: serverID)
      try await waited
    }
    #expect(waits.value == 1)
  }
}
