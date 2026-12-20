import ComposableArchitecture
import Foundation
import Synchronization
import Testing
@testable import OpenCode

struct ReadCoalescerTests {
  private let key = OpenCodeReadCoalescer.Key(serverID: "server", target: "/api/session/ses_1/message?order=desc&limit=30")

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
    let other = OpenCodeReadCoalescer.Key(serverID: key.serverID, target: "/api/session/ses_1/message?order=desc&limit=1")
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

  @Test func identicalNewestPagesShareOneRequestAndAMutationEndsTheWindow() async throws {
    let reads = LockIsolated(0)
    let fixture = WireFixture { request in
      switch (request.method, request.path) {
      case ("GET", "/api/session/ses_1/message"):
        reads.withValue { $0 += 1 }
        return .json(status: 200, body: #"{"data":[{"id":"msg_1","type":"user","text":"Hi"}],"cursor":{"next":null}}"#)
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
      _ = try await OpenCodeClient.liveValue.transcript(fixture.server, "ses_1", 30)
      _ = try await OpenCodeClient.liveValue.transcript(fixture.server, "ses_1", 30)
      #expect(reads.value == 1)
      try await OpenCodeClient.liveValue.moveSession(fixture.server, "ses_1", "/work/repo")
      _ = try await OpenCodeClient.liveValue.transcript(fixture.server, "ses_1", 30)
      #expect(reads.value == 2)
    }
  }

  @Test func streamEventsInvalidateOnlyAffectedRoutesAndNeverCollideSessionPrefixes() async throws {
    let coalescer = OpenCodeReadCoalescer()
    let counts = LockIsolated<[String: Int]>([:])
    @Sendable func fetch(_ target: String) async throws -> String {
      let key = OpenCodeReadCoalescer.Key(serverID: "server", target: target)
      return try await coalescer.read(key, reusesAnswers: true) {
        let next = counts.withValue { map -> Int in
          let n = (map[target] ?? 0) + 1
          map[target] = n
          return n
        }
        return .success(Self.answer("\(target)#\(next)"))
      }.get().requestID
    }

    let targets = [
      "/api/shell?location[directory]=/p",
      "/api/experimental/job?sessionID=ses_1&descendants=true&status=running",
      "/api/form?location[directory]=/p",
      "/api/permission/request?location[directory]=/p",
      "/api/session/active?",
      "/api/session/ses_1?",
      "/api/session/ses_10?",
      "/api/session/ses_1/inbox?",
      "/api/session/ses_1/message?order=desc&limit=30",
      "/api/session/ses_10/message?order=desc&limit=30",
    ]
    for target in targets { _ = try await fetch(target) }
    for target in targets { _ = try await fetch(target) }
    #expect(counts.value.values.allSatisfy { $0 == 1 })

    coalescer.observe(.contentBatch(sessionID: "ses_1", events: [.reasoningDelta(messageID: "m1", ordinal: 0, delta: "...")]), serverID: "server")
    for target in targets { _ = try await fetch(target) }
    #expect(counts.value.values.allSatisfy { $0 == 1 })

    coalescer.observe(.contentBatch(sessionID: "ses_1", events: [.textDelta(messageID: "m1", ordinal: 0, delta: "hi")]), serverID: "server")
    for target in targets { _ = try await fetch(target) }
    #expect(counts.value["/api/session/ses_1/message?order=desc&limit=30"] == 2)
    #expect(counts.value["/api/session/ses_10/message?order=desc&limit=30"] == 1)
    #expect(counts.value["/api/shell?location[directory]=/p"] == 1)
    #expect(counts.value["/api/session/ses_1?"] == 1)

    coalescer.observe(.attentionChanged(askedSessionID: "ses_1"), serverID: "server")
    for target in targets { _ = try await fetch(target) }
    #expect(counts.value["/api/form?location[directory]=/p"] == 2)
    #expect(counts.value["/api/permission/request?location[directory]=/p"] == 2)
    #expect(counts.value["/api/shell?location[directory]=/p"] == 1)
    #expect(counts.value["/api/experimental/job?sessionID=ses_1&descendants=true&status=running"] == 1)

    coalescer.observe(.shellEnded(shellID: "sh_1"), serverID: "server")
    coalescer.observe(.jobUpdated(.init(id: "job_1", kind: .codemode, sessionID: "ses_1", isRunning: false)), serverID: "server")
    coalescer.observe(.inputEnqueued(sessionID: "ses_1", input: nil), serverID: "server")
    coalescer.observe(.executionEnded(sessionID: "ses_1"), serverID: "server")
    for target in targets { _ = try await fetch(target) }
    #expect(counts.value["/api/shell?location[directory]=/p"] == 2)
    #expect(counts.value["/api/experimental/job?sessionID=ses_1&descendants=true&status=running"] == 2)
    #expect(counts.value["/api/session/ses_1/inbox?"] == 2)
    #expect(counts.value["/api/session/active?"] == 2)
    #expect(counts.value["/api/session/ses_1?"] == 2)
    #expect(counts.value["/api/session/ses_10?"] == 1)
    #expect(counts.value["/api/session/ses_10/message?order=desc&limit=30"] == 1)

    coalescer.observe(.connected, serverID: "server")
    for target in targets { _ = try await fetch(target) }
    #expect(counts.value["/api/session/ses_10?"] == 2)
    #expect(counts.value["/api/session/ses_10/message?order=desc&limit=30"] == 2)
  }

  @Test func revertingAChildInvalidatesTheBatchedListingButNotAnotherTranscript() async throws {
    let now = ContinuousClock.now
    let coalescer = OpenCodeReadCoalescer(now: { now })
    let listing = OpenCodeReadCoalescer.Key(serverID: key.serverID, target: "/api/session/children?parentID=root&limit=100")
    @Sendable func fetch(_ key: OpenCodeReadCoalescer.Key, _ value: String) async throws -> String {
      try await coalescer.read(key, reusesAnswers: true) { .success(Self.answer(value)) }.get().requestID
    }
    #expect(try await fetch(listing, "before") == "before")
    #expect(try await fetch(key, "unrelated") == "unrelated")
    coalescer.observe(.revertChanged(sessionID: "child", messageID: "msg_1", committed: false), serverID: key.serverID)
    #expect(try await fetch(listing, "reverted") == "reverted")
    coalescer.observe(.revertChanged(sessionID: "child", messageID: nil, committed: false), serverID: key.serverID)
    #expect(try await fetch(listing, "restored") == "restored")
    #expect(try await fetch(key, "unexpected") == "unrelated")
  }

  @Test func stopAndPendingWorkReadsBypassCompletedAnswersEvenOnALiveStream() async throws {
    let now = Mutex(ContinuousClock.now)
    let coalescer = OpenCodeReadCoalescer(now: { now.withLock { $0 } })
    let sent = LockIsolated<[String: Int]>([:])
    let fixture = WireFixture { request in
      let count = sent.withValue { counts in
        counts[request.path, default: 0] += 1
        return counts[request.path, default: 0]
      }
      switch (request.method, request.path) {
      case ("GET", "/api/session/active"):
        return .json(status: 200, body: count == 1 ? #"{"data":{"ses_1":{"type":"busy"}}}"# : #"{"data":{}}"#)
      case ("GET", "/api/shell"):
        return .json(status: 200, body: #"{"data":[]}"#)
      case ("GET", "/api/experimental/job"):
        return .json(status: 200, body: #"{"data":[]}"#)
      case ("GET", "/api/form"):
        return .json(status: 200, body: #"{"data":[]}"#)
      case ("GET", "/api/permission/request"):
        return .json(status: 200, body: #"{"data":[]}"#)
      case ("GET", "/api/session/ses_1/inbox"):
        return .json(status: 200, body: #"{"data":[]}"#)
      case ("GET", "/api/session/ses_1"):
        return .json(status: 200, body: #"{"data":{"id":"ses_1","title":"One","projectID":"p","location":{"directory":"/p"},"time":{"updated":1000}}}"#)
      case ("GET", "/api/session/ses_1/message"):
        return .json(status: 200, body: #"{"data":[{"id":"msg_1","type":"user","text":"Hi"}],"cursor":{"next":null}}"#)
      case ("POST", "/api/session/ses_1/view"):
        return .status(204)
      default:
        return .status(404)
      }
    }
    defer { fixture.close() }
    let streamOpen = Mutex(true)
    try await withDependencies {
      $0.readCoalescer = coalescer
      $0.serverLink.streamIsOpen = { _ in streamOpen.withLock { $0 } }
      $0.serverLink.streamSilence = { _ in streamOpen.withLock { $0 ? .seconds(1) : nil } }
    } operation: {
      #expect(try await OpenCodeClient.liveValue.isSessionActive(fixture.server, "ses_1"))
      _ = try await OpenCodeClient.liveValue.runningShells(fixture.server, "/p")
      _ = try await OpenCodeClient.liveValue.runningJobs(fixture.server, "ses_1")
      _ = try await OpenCodeClient.liveValue.familyPendingRequests(fixture.server, ["ses_1"], "/p")
      _ = try await OpenCodeClient.liveValue.pendingInputs(fixture.server, "ses_1")
      _ = try await OpenCodeClient.liveValue.getSession(fixture.server, "ses_1")
      _ = try await OpenCodeClient.liveValue.transcript(fixture.server, "ses_1", 30)

      try await OpenCodeClient.liveValue.viewSession(fixture.server, "ses_1", 1_000)

      now.withLock { $0 = $0.advanced(by: .seconds(2)) }
      #expect(try await OpenCodeClient.liveValue.isSessionActive(fixture.server, "ses_1") == false)
      _ = try await OpenCodeClient.liveValue.runningShells(fixture.server, "/p")
      _ = try await OpenCodeClient.liveValue.runningJobs(fixture.server, "ses_1")
      _ = try await OpenCodeClient.liveValue.familyPendingRequests(fixture.server, ["ses_1"], "/p")
      _ = try await OpenCodeClient.liveValue.pendingInputs(fixture.server, "ses_1")
      _ = try await OpenCodeClient.liveValue.getSession(fixture.server, "ses_1")
      _ = try await OpenCodeClient.liveValue.transcript(fixture.server, "ses_1", 30)
      #expect(sent.value["/api/shell"] == 1)
      #expect(sent.value["/api/experimental/job"] == 1)
      #expect(sent.value["/api/session/active"] == 2)
      #expect(sent.value["/api/form"] == 2)
      #expect(sent.value["/api/permission/request"] == 2)
      #expect(sent.value["/api/session/ses_1/inbox"] == 2)
      #expect(sent.value["/api/session/ses_1"] == 2)
      #expect(sent.value["/api/session/ses_1/message"] == 1)

      now.withLock { $0 = $0.advanced(by: OpenCodeReadCoalescer.window) }
      _ = try await OpenCodeClient.liveValue.transcript(fixture.server, "ses_1", 30)
      _ = try await OpenCodeClient.liveValue.runningShells(fixture.server, "/p")
      _ = try await OpenCodeClient.liveValue.getSession(fixture.server, "ses_1")
      #expect(sent.value["/api/session/ses_1/message"] == 2)
      #expect(sent.value["/api/shell"] == 2)
      #expect(sent.value["/api/session/ses_1"] == 3)

      streamOpen.withLock { $0 = false }
      _ = try await OpenCodeClient.liveValue.getSession(fixture.server, "ses_1")
      _ = try await OpenCodeClient.liveValue.runningShells(fixture.server, "/p")
      #expect(sent.value["/api/session/ses_1"] == 4)
      #expect(sent.value["/api/shell"] == 3)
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
