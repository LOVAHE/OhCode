import ComposableArchitecture
import Foundation
import Synchronization
import Testing
import XCTest
@testable import OpenCode

struct OpenCodeClientFamilyTests {
  @Test
  func overlapsActiveStatusAndBoundsThirtyChildRequests() async throws {
    let children = (1...30).map { "child-\($0)" }
    let fixture = FamilyHTTPFixture(
      children: ["root": children],
      active: ["child-2", "unrelated"],
      held: Set(["root", "active"] + children)
    )
    defer { fixture.close() }
    let load = Task { try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root) }
    defer { load.cancel() }

    // Neither request is allowed to finish until both have started. This is
    // the regression gate: the old serial traversal cannot get past it.
    try await fixture.waitForStarts(["root", "active"])
    fixture.release(["root"])
    for start in stride(from: 0, to: 30, by: 6) {
      let batch = Array(children[start..<(start + 6)])
      try await fixture.waitForStarts(batch)
      fixture.release(batch)
    }
    fixture.release(["active"])

    let family = try await load.value
    #expect(family.sessions.map(\.id) == ["root"] + children)
    #expect(family.activeSessionIDs == ["child-2", "unrelated"])
    #expect(fixture.requests.count == 34) // batch probe + root + 30 leaves + active status + unrelated's parent
    #expect(fixture.peakChildRequests == 6)
    #expect(fixture.peakRequests == 7) // six child lookups plus active status
    #expect(fixture.outstandingRequests == 0)
  }

  @Test
  func discoversAllDepthsInStableBreadthFirstOrderDespiteCyclesAndDuplicateIDs() async throws {
    let fixture = FamilyHTTPFixture(children: [
      "root": ["a", "b", "a"],
      "a": ["root", "shared", "a-leaf"],
      "b": ["shared", "b-leaf"],
      "shared": ["a"],
      "b-leaf": ["deep"],
    ], held: ["a", "b"])
    defer { fixture.close() }
    let load = Task { try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root) }
    defer { load.cancel() }

    try await fixture.waitForStarts(["a", "b"])
    fixture.release(["b"])
    fixture.release(["a"])
    let family = try await load.value

    #expect(family.sessions.map(\.id) == ["root", "a", "b", "shared", "a-leaf", "b-leaf", "deep"])
    #expect(family.sessions.first == fixture.root)
    let shared = try #require(family.sessions.first { $0.id == "shared" })
    #expect(shared.title == "a/shared") // first parent in traversal order wins
    #expect(shared.parentID == "a")
    #expect(shared.model == OpenCodeModelRef(id: "model", providerID: "provider"))
    #expect(shared.agent == "explore")
    #expect(shared.updatedAt == Date(timeIntervalSince1970: 1))
    let requests = fixture.requests
    #expect(requests.count == 9)
    #expect(Set(requests.map(FamilyHTTPFixture.key)) == ["batch:root", "root", "a", "b", "shared", "a-leaf", "b-leaf", "deep", "active"])
    for request in requests where FamilyHTTPFixture.key(request) != "active" && !FamilyHTTPFixture.key(request).hasPrefix("batch:") {
      let url = try #require(request.url)
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      #expect(request.httpMethod == "GET")
      #expect(query.contains(URLQueryItem(name: "order", value: "desc")))
      #expect(query.contains(URLQueryItem(name: "limit", value: "100")))
    }
  }

  @Test
  func emptyFamilyRetainsRoot() async throws {
    let fixture = FamilyHTTPFixture(children: [:])
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    #expect(family.sessions == [fixture.root])
    #expect(family.activeSessionIDs.isEmpty)
    #expect(fixture.requests.count == 3)
  }

  @Test
  func retainsWholeResponseAtTraversalCapWithoutRequestingMoreChildren() async throws {
    let children = (1...100).map { "child-\($0)" }
    let fixture = FamilyHTTPFixture(children: ["root": children])
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    #expect(family.sessions.map(\.id) == ["root"] + children)
    #expect(fixture.requests.count == 3)
  }

  @Test
  func capStopsAtTheSameParentAndCancelsSpeculativeRequests() async throws {
    let children = (1...98).map { "child-\($0)" }
    let fixture = FamilyHTTPFixture(
      children: ["root": children, "child-1": ["grandchild-1", "grandchild-2"]],
      held: Set(children.prefix(6)),
      overrides: ["child-2": .init(status: 503, body: Data())]
    )
    defer { fixture.close() }
    let load = Task { try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root) }
    defer { load.cancel() }

    try await fixture.waitForStarts(Array(children.prefix(6)))
    // This error arrives first but belongs beyond the serial traversal's cap.
    fixture.release(["child-2"])
    fixture.release(["child-1"])
    let family = try await load.value

    #expect(family.sessions.map(\.id) == ["root"] + children + ["grandchild-1", "grandchild-2"])
    #expect(fixture.requests.count == 9) // batch probe + root + active + bounded speculation
    try await fixture.waitForIdle()
    #expect(fixture.outstandingRequests == 0) // four held lookups were cancelled
  }

  /// A root past 100 subagents, or a running grandchild under a parent the
  /// walk never listed: the TUI counts them, so the family must include them.
  @Test
  func runningSessionsPastTheWalkJoinThroughTheirParents() async throws {
    let children = (1...100).map { "child-\($0)" }
    let fixture = FamilyHTTPFixture(
      children: ["root": children],
      active: ["root", "late", "grandchild", "deep", "elsewhere"],
      overrides: [
        "/api/session/late": .session("late", parent: "root"),
        "/api/session/grandchild": .session("grandchild", parent: "child-7"),
        "/api/session/deep": .session("deep", parent: "mid"),
        "/api/session/mid": .session("mid", parent: "root"),
        "/api/session/elsewhere": .session("elsewhere", parent: "other-root"),
        "/api/session/other-root": .session("other-root", parent: nil),
      ]
    )
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)

    // Ancestors before descendants, so every member's parent is known.
    #expect(family.sessions.map(\.id) == ["root"] + children + ["grandchild", "late", "mid", "deep"])
    #expect(family.sessions.suffix(4).map(\.parentID) == ["child-7", "root", "root", "mid"])
    #expect(family.activeSessionIDs == ["root", "late", "grandchild", "deep", "elsewhere"])
    let lookups = { fixture.requests.map(FamilyHTTPFixture.key).filter { $0.hasPrefix("/api/session/") } }
    #expect(lookups().sorted() == ["deep", "elsewhere", "grandchild", "late", "mid", "other-root"].map { "/api/session/\($0)" })

    // Parents are remembered: another family's session costs nothing next time.
    let again = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    #expect(Set(again.sessions.map(\.id)) == Set(family.sessions.map(\.id)))
    #expect(lookups().dropFirst(6).sorted() == ["deep", "grandchild", "late", "mid"].map { "/api/session/\($0)" })
  }

  @Test
  func aFailedAncestryLookupKeepsTheWalksFamily() async throws {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a"]],
      active: ["late"],
      overrides: ["/api/session/late": .init(status: 503, body: Data())]
    )
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    #expect(family.sessions.map(\.id) == ["root", "a"])
    #expect(family.activeSessionIDs == ["late"])
  }

  @Test(arguments: ["root", "a", "active"])
  func propagatesHTTPFailuresFromEveryRequiredEndpoint(_ endpoint: String) async {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a"]],
      overrides: [endpoint: .init(status: 503, body: Data())]
    )
    defer { fixture.close() }
    await expectFailure("The server returned HTTP 503.") {
      try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    }
  }

  @Test
  func malformedChildResponseFailsInsteadOfReturningAPartialFamily() async {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a"]],
      overrides: ["a": .init(body: Data(#"{"data":[{"id":"broken"}]}"#.utf8))]
    )
    defer { fixture.close() }
    await expectFailure("The server response does not match the current OpenCode V2 contract.") {
      try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    }
  }

  @Test
  func requiredFailureCancelsUnfinishedSiblingAndActiveRequests() async throws {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a", "b"]],
      held: ["a", "b", "active"],
      overrides: ["a": .init(status: 503, body: Data())]
    )
    defer { fixture.close() }
    let load = Task { try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root) }
    defer { load.cancel() }
    try await fixture.waitForStarts(["a", "b", "active"])
    fixture.release(["a"])
    await expectFailure("The server returned HTTP 503.") {
      try await load.value
    }
    try await fixture.waitForIdle()
    #expect(fixture.outstandingRequests == 0)
  }

  @Test
  func callerCancellationCancelsHeldHTTPRequests() async throws {
    let fixture = FamilyHTTPFixture(children: [:], held: ["root", "active"])
    defer { fixture.close() }
    let load = Task { try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root) }
    defer { load.cancel() }
    try await fixture.waitForStarts(["root", "active"])
    load.cancel()
    await #expect(throws: OpenCodeClientError.self) { try await load.value }
    try await fixture.waitForIdle()
    #expect(fixture.outstandingRequests == 0)
  }

  @Test
  func batchedFamilyListsEachLevelInOneRequest() async throws {
    let fixture = FamilyHTTPFixture(children: [
      "root": ["a", "b", "c"],
      "a": ["a1"],
      "b": ["b1"],
      "a1": ["deep"],
    ], batched: true)
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)

    #expect(family.sessions.map(\.id) == ["root", "a", "b", "c", "a1", "b1", "deep"])
    #expect(family.sessions.first { $0.id == "deep" }?.parentID == "a1")
    #expect(fixture.batchRequests == ["batch:root", "batch:a,b,c", "batch:a1,b1", "batch:deep"])
    #expect(fixture.perParentRequests.isEmpty)
    for request in fixture.requests where FamilyHTTPFixture.key(request).hasPrefix("batch:") {
      let url = try #require(request.url)
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      #expect(request.httpMethod == "GET")
      #expect(query.contains(URLQueryItem(name: "limit", value: "100")))
      #expect(!query.contains { $0.name == "order" || $0.name == "cursor" })
    }
  }

  @Test
  func batchedWalkKeepsTheTraversalCap() async throws {
    let children = (1...98).map { "child-\($0)" }
    let fixture = FamilyHTTPFixture(
      children: ["root": children, "child-1": ["grandchild-1", "grandchild-2"], "child-2": ["past-the-cap"]],
      batched: true
    )
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)

    #expect(family.sessions.map(\.id) == ["root"] + children + ["grandchild-1", "grandchild-2"])
    #expect(fixture.batchRequests == ["batch:root", "batch:" + children.joined(separator: ",")])
  }

  @Test
  func serversWithoutTheBatchRouteFallBackAndAreRemembered() async throws {
    let fixture = FamilyHTTPFixture(children: ["root": ["a", "b"], "a": ["a1"]])
    defer { fixture.close() }
    let (first, second) = try await withDependencies {
      $0.childListings = OpenCodeChildListings()
    } operation: {
      (
        try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root),
        try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
      )
    }

    #expect(first.sessions.map(\.id) == ["root", "a", "b", "a1"])
    #expect(second.sessions == first.sessions)
    #expect(fixture.batchRequests == ["batch:root"])
    #expect(fixture.perParentRequests.sorted() == ["a", "a", "a1", "a1", "b", "b", "root", "root"])
  }

  @Test(arguments: [400, 405, 501])
  func otherUnsupportedAnswersFallBackToo(_ status: Int) async throws {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a"]],
      overrides: ["batch:root": .init(status: status, body: Data())],
      batched: true
    )
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    #expect(family.sessions.map(\.id) == ["root", "a"])
    #expect(fixture.batchRequests == ["batch:root"])
    #expect(fixture.perParentRequests.sorted() == ["a", "root"])
  }

  @Test
  func aServerReadingTheRouteAsASessionIDFallsBack() async throws {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a"]],
      overrides: ["batch:root": .session("children", parent: nil)],
      batched: true
    )
    defer { fixture.close() }
    let family = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    #expect(family.sessions.map(\.id) == ["root", "a"])
    #expect(fixture.perParentRequests.sorted() == ["a", "root"])
  }

  @Test
  func aMalformedBatchedChildFailsTheRead() async {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a"]],
      overrides: ["batch:root": .init(body: Data(#"{"data":{"root":[{"id":"broken"}]}}"#.utf8))],
      batched: true
    )
    defer { fixture.close() }
    await expectFailure("The server response does not match the current OpenCode V2 contract.") {
      try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    }
    #expect(fixture.perParentRequests.isEmpty)
  }

  @Test
  func aFailingBatchFailsTheReadWithoutFallingBack() async {
    let fixture = FamilyHTTPFixture(
      children: ["root": ["a"]],
      overrides: ["batch:root": .init(status: 503, body: Data())],
      batched: true
    )
    defer { fixture.close() }
    await expectFailure("The server returned HTTP 503.") {
      try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    }
    #expect(fixture.perParentRequests.isEmpty)
  }

  @Test
  func unchangedParentsAreNotListedAgainWhileTheStreamIsLive() async throws {
    let fixture = FamilyHTTPFixture(children: ["root": ["a", "b"], "a": ["a1"]], batched: true)
    defer { fixture.close() }
    let serverID = fixture.server.persistenceID
    let listings = OpenCodeChildListings()
    try await withDependencies {
      $0.childListings = listings
      $0.serverLink.streamSilence = { _ in .zero }
    } operation: {
      listings.observe(.connected, serverID: serverID)
      let first = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
      #expect(first.sessions.map(\.id) == ["root", "a", "b", "a1"])
      #expect(fixture.batchRequests == ["batch:root", "batch:a,b", "batch:a1"])

      let again = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
      #expect(again.sessions == first.sessions)
      #expect(fixture.batchRequests.count == 3)

      listings.observe(.sessionCreated(sessionID: "a2", parentID: "a"), serverID: serverID)
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
      #expect(fixture.batchRequests.dropFirst(3) == ["batch:a"])

      listings.observe(.sessionRenamed(sessionID: "a1", title: "Renamed"), serverID: serverID)
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
      #expect(fixture.batchRequests.dropFirst(4) == ["batch:a"])

      var touched = fixture.root
      touched.updatedAt = Date(timeIntervalSince1970: 5)
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, touched)
      #expect(fixture.batchRequests.dropFirst(5) == ["batch:root"])

      listings.observe(.connected, serverID: serverID)
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, touched)
      #expect(fixture.batchRequests.dropFirst(6) == ["batch:root", "batch:a,b", "batch:a1"])
    }
    #expect(fixture.perParentRequests.isEmpty)
  }

  @Test
  func listingsAreReadAgainWithoutAnObservedStream() async throws {
    let fixture = FamilyHTTPFixture(children: ["root": ["a"]], batched: true)
    defer { fixture.close() }
    try await withDependencies {
      $0.childListings = OpenCodeChildListings()
      $0.serverLink.streamSilence = { _ in .zero }
    } operation: {
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    }
    #expect(fixture.batchRequests == ["batch:root", "batch:a", "batch:root", "batch:a"])
  }

  @Test
  func listingsAreReadAgainWhenTheStreamWentQuiet() async throws {
    let fixture = FamilyHTTPFixture(children: ["root": ["a"]], batched: true)
    defer { fixture.close() }
    let listings = OpenCodeChildListings()
    listings.observe(.connected, serverID: fixture.server.persistenceID)
    try await withDependencies {
      $0.childListings = listings
      $0.serverLink.streamSilence = { _ in .seconds(60) }
    } operation: {
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
      _ = try await OpenCodeClient.liveValue.sessionFamily(fixture.server, fixture.root)
    }
    #expect(fixture.batchRequests == ["batch:root", "batch:a", "batch:root", "batch:a"])
  }

  @Test
  func overlappingReadsShareOneWalk() async throws {
    let listings = OpenCodeChildListings()
    let gate = WalkGate()
    let calls = WalkCounter()
    let operation: @Sendable () async -> OpenCodeChildListings.WalkResult = {
      let call = calls.next()
      await gate.wait()
      return .success([Self.session("walk-\(call)")])
    }
    let first = listings.join(serverID: "server", rootID: "root", operation)
    let second = listings.join(serverID: "server", rootID: "root", operation)
    let otherRoot = listings.join(serverID: "server", rootID: "other", operation)
    gate.open()

    let shared = try await first.value.get()
    #expect(try await second.value.get() == shared)
    #expect(try await otherRoot.value.get() != shared)
    #expect(calls.value == 2)
  }

  @Test
  func aChangeArrivingMidWalkStartsAnotherWalk() async throws {
    let listings = OpenCodeChildListings()
    let gate = WalkGate()
    let calls = WalkCounter()
    let operation: @Sendable () async -> OpenCodeChildListings.WalkResult = {
      let call = calls.next()
      await gate.wait()
      return .success([Self.session("walk-\(call)")])
    }
    let first = listings.join(serverID: "server", rootID: "root", operation)
    listings.observe(.sessionCreated(sessionID: "new", parentID: "root"), serverID: "server")
    let second = listings.join(serverID: "server", rootID: "root", operation)
    gate.open()

    #expect(try await first.value.get() != second.value.get())
    #expect(calls.value == 2)
  }

  @Test
  func aFinishedWalkIsNotReused() async throws {
    let listings = OpenCodeChildListings()
    let calls = WalkCounter()
    let operation: @Sendable () async -> OpenCodeChildListings.WalkResult = {
      let call = calls.next()
      return .success([Self.session("walk-\(call)")])
    }
    let first = await listings.walk(serverID: "server", rootID: "root", operation)
    let second = await listings.walk(serverID: "server", rootID: "root", operation)
    #expect(try first.get().map(\.id) == ["walk-1"])
    #expect(try second.get().map(\.id) == ["walk-2"])
  }

  @Test
  func aCancelledReaderLeavesTheSharedWalkToTheOthers() async throws {
    let listings = OpenCodeChildListings()
    let gate = WalkGate()
    let operation: @Sendable () async -> OpenCodeChildListings.WalkResult = {
      await gate.wait()
      return Task.isCancelled ? .failure(OpenCodeClientError(message: "cancelled")) : .success([Self.session("walk")])
    }
    let first = listings.join(serverID: "server", rootID: "root", operation)
    let second = listings.join(serverID: "server", rootID: "root", operation)
    let leaving = Task { await first.value }
    leaving.cancel()
    gate.open()

    #expect(try await second.value.get().map(\.id) == ["walk"])
  }

  @Test
  func theLastCancelledReaderCancelsTheWalk() async {
    let listings = OpenCodeChildListings()
    let operation: @Sendable () async -> OpenCodeChildListings.WalkResult = {
      try? await Task.sleep(for: .seconds(30))
      return Task.isCancelled ? .failure(OpenCodeClientError(message: "cancelled")) : .success([])
    }
    let ticket = listings.join(serverID: "server", rootID: "root", operation)
    let reader = Task { await ticket.value }
    reader.cancel()
    let result = await reader.value
    #expect(result == .failure(OpenCodeClientError(message: "cancelled")))
  }

  @Test
  func batchRequestsStayWithinTheContractAndTheURLBudget() {
    let short = (0..<450).map { Self.session("s\($0)") }
    #expect(OpenCodeChildListings.requestChunks(short).map(\.count) == [200, 200, 50])

    let long = (0..<100).map { Self.session(String(repeating: "x", count: 90) + "\($0)") }
    let chunks = OpenCodeChildListings.requestChunks(long)
    #expect(chunks.flatMap { $0 }.map(\.id) == long.map(\.id))
    #expect(chunks.count == 2)
    for chunk in chunks {
      #expect(chunk.reduce(0) { $0 + $1.id.utf8.count + 10 } <= OpenCodeChildListings.batchQueryBudget)
    }
    #expect(OpenCodeChildListings.requestChunks([]).isEmpty)
  }

  nonisolated private static func session(_ id: String) -> OpenCodeSession {
    OpenCodeSession(id: id, title: id, projectID: "project", directory: "/fixture", updatedAt: .distantPast)
  }

  private func expectFailure(_ message: String, operation: () async throws -> OpenCodeSessionFamily) async {
    do {
      _ = try await operation()
      Issue.record("Expected the client to fail: \(message)")
    } catch let error as OpenCodeClientError {
      #expect(error.message == message)
    } catch {
      Issue.record("Expected OpenCodeClientError, received \(type(of: error))")
    }
  }
}

/// Exercises the live client, including request construction and decoding.
/// Every test has its own host; this protocol never intercepts other traffic.
/// Held responses and request-start expectations provide ordering, not sleeps.
nonisolated private final class FamilyHTTPFixture: @unchecked Sendable {
  struct Response: Sendable {
    var status = 200
    var body: Data

    /// `GET /api/session/{id}`.
    static func session(_ id: String, parent: String?) -> Response {
      var session: [String: Any] = [
        "id": id, "title": id, "projectID": "project",
        "location": ["directory": "/fixture"], "time": ["updated": 1_000],
      ]
      session["parentID"] = parent
      return Response(body: try! JSONSerialization.data(withJSONObject: ["data": session]))
    }
  }

  let host = "family-\(UUID().uuidString.lowercased()).invalid"
  var server: OpenCodeServer { OpenCodeServer(url: "https://\(host)", username: "", password: "") }
  let root = OpenCodeSession(
    id: "root", title: "Root", projectID: "project", directory: "/fixture", updatedAt: .distantPast
  )

  private let responses: [String: Response]
  private let lists: [String: [[String: Any]]]
  private let batched: Bool
  private let lock = NSLock()
  private var held: Set<String>
  private var started: [URLRequest] = []
  private var running: [ObjectIdentifier: FamilyURLProtocol] = [:]
  private var waiters: [String: [XCTestExpectation]] = [:]
  private var idleWaiters: [XCTestExpectation] = []
  private var peakChildren = 0
  private var peakAll = 0

  init(
    children: [String: [String]], active: [String] = [], held: Set<String> = [],
    overrides: [String: Response] = [:], batched: Bool = false
  ) {
    self.held = held
    self.batched = batched
    var responses: [String: Response] = [:]
    var lists: [String: [[String: Any]]] = [:]
    for id in Set(["root"] + Array(children.keys) + children.values.flatMap { $0 }) {
      let sessions = (children[id] ?? []).map { child -> [String: Any] in
        [
          "id": child, "title": "\(id)/\(child)", "projectID": "project", "parentID": id,
          "location": ["directory": "/fixture"], "time": ["updated": 1_000],
          "model": ["id": "model", "providerID": "provider"], "agent": "explore",
        ]
      }
      lists[id] = sessions
      responses[id] = Response(body: try! JSONSerialization.data(withJSONObject: ["data": sessions]))
    }
    self.lists = lists
    responses["active"] = Response(body: try! JSONSerialization.data(withJSONObject: [
      "data": Dictionary(uniqueKeysWithValues: active.map { ($0, ["type": "running"]) }),
    ]))
    responses.merge(overrides) { _, override in override }
    self.responses = responses
    FamilyURLProtocol.register(self)
  }

  var requests: [URLRequest] { lock.withLock { started } }
  var peakChildRequests: Int { lock.withLock { peakChildren } }
  var peakRequests: Int { lock.withLock { peakAll } }
  var outstandingRequests: Int { lock.withLock { running.count } }

  static func key(_ request: URLRequest) -> String {
    guard let url = request.url else { return "invalid" }
    if url.path == "/api/session/active" { return "active" }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if url.path == "/api/session/children" {
      return "batch:" + items.filter { $0.name == "parentID" }.compactMap(\.value).joined(separator: ",")
    }
    guard url.path == "/api/session" else { return url.path }
    return items.first(where: { $0.name == "parentID" })?.value ?? "missing-parent"
  }

  static func batchParents(_ request: URLRequest) -> [String] {
    let batch = Self.key(request)
    guard batch.hasPrefix("batch:") else { return [] }
    return batch.dropFirst("batch:".count).split(separator: ",").map(String.init)
  }

  var batchRequests: [String] { requests.map(Self.key).filter { $0.hasPrefix("batch:") } }
  var perParentRequests: [String] {
    requests.map(Self.key).filter { $0 != "active" && !$0.hasPrefix("batch:") && !$0.hasPrefix("/") }
  }

  func start(_ connection: FamilyURLProtocol) {
    let key = Self.key(connection.request)
    let (waiters, respond) = lock.withLock {
      started.append(connection.request)
      running[ObjectIdentifier(connection)] = connection
      peakAll = max(peakAll, running.count)
      peakChildren = max(peakChildren, running.values.filter { Self.key($0.request) != "active" }.count)
      return (self.waiters.removeValue(forKey: key) ?? [], !held.contains(key))
    }
    for waiter in waiters { waiter.fulfill() }
    if respond { finish(connection) }
  }

  func stop(_ connection: FamilyURLProtocol) {
    _ = remove(connection)
  }

  private func finish(_ connection: FamilyURLProtocol) {
    guard remove(connection) else { return }
    let key = Self.key(connection.request)
    let response = responses[key] ?? batchResponse(connection.request) ?? Response(status: 404, body: Data())
    connection.respond(response)
  }

  private func batchResponse(_ request: URLRequest) -> Response? {
    guard batched, Self.key(request).hasPrefix("batch:") else { return nil }
    var data: [String: [[String: Any]]] = [:]
    for parent in Self.batchParents(request) { data[parent] = lists[parent] ?? [] }
    return Response(body: try! JSONSerialization.data(withJSONObject: ["data": data]))
  }

  private func remove(_ connection: FamilyURLProtocol) -> Bool {
    let (removed, waiters) = lock.withLock {
      let removed = running.removeValue(forKey: ObjectIdentifier(connection)) != nil
      let waiters = running.isEmpty ? idleWaiters : []
      if running.isEmpty { idleWaiters.removeAll() }
      return (removed, waiters)
    }
    for waiter in waiters { waiter.fulfill() }
    return removed
  }

  func release(_ keys: [String]) {
    let connections = lock.withLock {
      held.subtract(keys)
      return running.values.filter { keys.contains(Self.key($0.request)) }
    }
    for connection in connections { finish(connection) }
  }

  func waitForStarts(_ keys: [String]) async throws {
    let expectations = lock.withLock {
      keys.compactMap { key -> XCTestExpectation? in
        guard !started.contains(where: { Self.key($0) == key }) else { return nil }
        let expectation = XCTestExpectation(description: "Started \(key)")
        waiters[key, default: []].append(expectation)
        return expectation
      }
    }
    guard !expectations.isEmpty else { return }
    // Timeout is a deadlock guard, not a performance assertion.
    let result = await XCTWaiter.fulfillment(of: expectations, timeout: 5)
    try #require(result == .completed)
  }

  func waitForIdle() async throws {
    let expectation = lock.withLock { () -> XCTestExpectation? in
      guard !running.isEmpty else { return nil }
      let expectation = XCTestExpectation(description: "All HTTP requests completed or cancelled")
      idleWaiters.append(expectation)
      return expectation
    }
    guard let expectation else { return }
    let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 5)
    try #require(result == .completed)
  }

  func close() {
    let connections = lock.withLock {
      let connections = Array(running.values)
      running.removeAll()
      return connections
    }
    for connection in connections { connection.fail() }
    FamilyURLProtocol.unregister(host)
  }
}

nonisolated private final class FamilyURLProtocol: URLProtocol, @unchecked Sendable {
  private static let registryLock = NSLock()
  nonisolated(unsafe) private static var fixtures: [String: FamilyHTTPFixture] = [:]
  private static let registered = URLProtocol.registerClass(FamilyURLProtocol.self)
  private let completionLock = NSRecursiveLock()
  private var finished = false

  static func register(_ fixture: FamilyHTTPFixture) {
    _ = registered
    TestNetworkBlock.registerMockHost(fixture.host)
    registryLock.withLock { fixtures[fixture.host] = fixture }
  }

  static func unregister(_ host: String) {
    TestNetworkBlock.unregisterMockHost(host)
    _ = registryLock.withLock { fixtures.removeValue(forKey: host) }
  }

  private static func fixture(for request: URLRequest) -> FamilyHTTPFixture? {
    registryLock.withLock { fixtures[request.url?.host ?? ""] }
  }

  override class func canInit(with request: URLRequest) -> Bool { fixture(for: request) != nil }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() { Self.fixture(for: request)?.start(self) }
  override func stopLoading() {
    completionLock.withLock { finished = true }
    Self.fixture(for: request)?.stop(self)
  }

  func respond(_ response: FamilyHTTPFixture.Response) {
    completionLock.withLock {
      guard !finished, let url = request.url else { return }
      finished = true
      let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: response.body)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  func fail() {
    completionLock.withLock {
      guard !finished else { return }
      finished = true
      client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
  }
}

nonisolated private final class WalkCounter: Sendable {
  private let count = Mutex(0)

  var value: Int { count.withLock { $0 } }

  func next() -> Int {
    count.withLock { count in
      count += 1
      return count
    }
  }
}

nonisolated private final class WalkGate: Sendable {
  private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

  func wait() async {
    await withCheckedContinuation { continuation in
      let isOpen = state.withLock { state -> Bool in
        if !state.isOpen { state.waiters.append(continuation) }
        return state.isOpen
      }
      if isOpen { continuation.resume() }
    }
  }

  func open() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.isOpen = true
      let waiters = state.waiters
      state.waiters = []
      return waiters
    }
    for waiter in waiters { waiter.resume() }
  }
}
