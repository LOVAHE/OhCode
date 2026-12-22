import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@Suite(.serialized)
struct UsageCacheTests {
  private static let hour = 3_600_000.0
  private static let start = 1_800_000_000_000.0
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private static let usageBody = #"{"data":{"generatedAt":1800000000000,"reports":[]}}"#
  private static let usage = OMPUsage(generatedAt: 1_800_000_000_000, reports: [])

  @Test
  func incrementalHistoryAppendsAndKeepsStoredPoints() {
    var cache = OMPUsageCache(forecast: Self.forecast(resetsAt: Self.start + 100 * Self.hour, history: [0, 1, 2]))

    cache.merge(Self.forecast(resetsAt: Self.start + 100 * Self.hour, history: [2, 3], used: 0.9))

    let window = cache.forecast?.window(provider: "anthropic", limitID: "anthropic:7d")
    #expect(window?.history.map(\.t) == [0, 1, 2, 3].map { Self.start + $0 * Self.hour })
    #expect(window?.history.last?.used == 0.9)
    #expect(window?.forecast?.points.first?.used == 0.9)
  }

  @Test
  func fullResponseNeverDropsStoredHistory() {
    var cache = OMPUsageCache(forecast: Self.forecast(resetsAt: Self.start + 100 * Self.hour, history: [0, 1, 2]))

    cache.merge(Self.forecast(resetsAt: Self.start + 100 * Self.hour, history: [2]))

    let window = cache.forecast?.window(provider: "anthropic", limitID: "anthropic:7d")
    #expect(window?.history.map(\.t) == [0, 1, 2].map { Self.start + $0 * Self.hour })
  }

  @Test
  func resetStartsAFreshSeries() {
    let oldReset = Self.start + 10 * Self.hour
    var cache = OMPUsageCache(forecast: Self.forecast(resetsAt: oldReset, history: [0, 5, 9]))

    cache.merge(Self.forecast(resetsAt: oldReset + 168 * Self.hour, history: [9, 11, 12]))

    let window = cache.forecast?.window(provider: "anthropic", limitID: "anthropic:7d")
    #expect(window?.history.map(\.t) == [11, 12].map { Self.start + $0 * Self.hour })
    #expect(cache.windowStarts[OMPUsageCache.windowKey(provider: "anthropic", limitID: "anthropic:7d")] == oldReset)

    cache.merge(Self.forecast(resetsAt: oldReset + 168 * Self.hour, history: [8, 13]))

    let next = cache.forecast?.window(provider: "anthropic", limitID: "anthropic:7d")
    #expect(next?.history.map(\.t) == [11, 12, 13].map { Self.start + $0 * Self.hour })
  }

  @Test
  func resetJitterIsNotAReset() {
    let reset = Self.start + 10 * Self.hour
    var cache = OMPUsageCache(forecast: Self.forecast(resetsAt: reset, history: [0, 1]))

    cache.merge(Self.forecast(resetsAt: reset + 30_000, history: [2]))

    let window = cache.forecast?.window(provider: "anthropic", limitID: "anthropic:7d")
    #expect(window?.history.count == 3)
  }

  @Test
  func notModifiedKeepsTheCacheAndBumpsItsTime() {
    let stored = Self.forecast(resetsAt: Self.start + 10 * Self.hour, history: [0, 1])
    var cache = OMPUsageCache(forecast: stored, forecastETag: "\"v1\"", forecastFetchedAt: Self.now.addingTimeInterval(-600))

    cache.storeForecast(.notModified, at: Self.now)

    #expect(cache.forecast == stored)
    #expect(cache.forecastETag == "\"v1\"")
    #expect(cache.forecastFetchedAt == Self.now)
  }

  @Test
  func requestAsksOnlyForPointsAfterTheOldestLatestPoint() {
    let cache = OMPUsageCache(
      forecast: Self.forecast(resetsAt: Self.start + 10 * Self.hour, history: [0, 3], fiveHour: [0, 2]),
      forecastETag: "\"v1\""
    )

    #expect(cache.forecastRequest == OMPUsageForecastRequest(since: Self.start + 2 * Self.hour, etag: "\"v1\""))
    #expect(OMPUsageCache().forecastRequest == OMPUsageForecastRequest())
    let empty = OMPUsageCache(forecast: Self.forecast(resetsAt: Self.start, history: [0], fiveHour: []), forecastETag: "\"v1\"")
    #expect(empty.forecastRequest.since == nil)
  }

  @Test
  func cacheIsFreshForFiveMinutes() {
    let fetched = Self.now
    let cache = OMPUsageCache(usage: Self.usage, usageFetchedAt: fetched, forecastFetchedAt: fetched)

    #expect(cache.isFresh(at: fetched.addingTimeInterval(4 * 60 + 59)))
    #expect(!cache.isFresh(at: fetched.addingTimeInterval(5 * 60)))
    #expect(!cache.isFresh(at: fetched.addingTimeInterval(-60)))
    #expect(!OMPUsageCache(usage: Self.usage, usageFetchedAt: fetched).isFresh(at: fetched))
    var stale = cache
    stale.forecastFetchedAt = fetched.addingTimeInterval(-6 * 60)
    #expect(!stale.isFresh(at: fetched))
  }

  @Test
  func reopeningWithinFiveMinutesMakesNoRequests() async {
    let fixture = WireFixture { _ in .status(500) }
    defer { fixture.close() }
    let server = fixture.server
    let id = server.persistenceID
    let fetched = Self.now.addingTimeInterval(-2 * 60)
    let seeded = DrawerUsageFeature.State()
    seeded.$cacheByServer.withLock {
      $0[id] = OMPUsageCache(
        usage: Self.usage,
        usageFetchedAt: fetched,
        forecast: Self.forecast(resetsAt: Self.start + 10 * Self.hour, history: [0]),
        forecastFetchedAt: fetched
      )
    }

    let store = TestStore(initialState: DrawerUsageFeature.State()) {
      DrawerUsageFeature()
    } withDependencies: {
      $0.ompExtras = .liveValue
      $0.date = .constant(Self.now)
    }

    await store.send(.opened(server)) {
      $0.serverID = id
    }

    #expect(store.state.usage == Self.usage)
    #expect(store.state.forecast != nil)
    #expect(fixture.requests.isEmpty)
  }

  @Test
  func staleCacheFetchesUsageThenForecastIncrementally() async throws {
    let fixture = WireFixture { request in
      switch request.path {
      case "/api/omp/usage": .json(status: 200, body: Self.usageBody)
      case "/api/omp/usage/forecast": .status(304)
      default: .status(404)
      }
    }
    defer { fixture.close() }
    let server = fixture.server
    let id = server.persistenceID
    let stale = Self.now.addingTimeInterval(-6 * 60)
    let stored = Self.forecast(resetsAt: Self.start + 10 * Self.hour, history: [0, 1])
    let seeded = DrawerUsageFeature.State()
    seeded.$cacheByServer.withLock {
      $0[id] = OMPUsageCache(
        usage: Self.usage,
        usageFetchedAt: stale,
        forecast: stored,
        forecastETag: "\"v1\"",
        forecastFetchedAt: stale
      )
    }

    let store = TestStore(initialState: DrawerUsageFeature.State()) {
      DrawerUsageFeature()
    } withDependencies: {
      $0.ompExtras = .liveValue
      $0.date = .constant(Self.now)
    }

    await store.send(.opened(server)) {
      $0.serverID = id
      $0.isLoading = true
    }
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.$cacheByServer.withLock { $0[id]?.usageFetchedAt = Self.now }
    }
    await store.receive(\.forecastLoaded) {
      $0.$cacheByServer.withLock { $0[id]?.forecastFetchedAt = Self.now }
    }

    #expect(fixture.requests.map(\.route) == ["GET /api/omp/usage", "GET /api/omp/usage/forecast"])
    let forecastRequest = try #require(fixture.requests.last)
    #expect(forecastRequest.queryValue("since") == String(Int64(Self.start + Self.hour)))
    #expect(forecastRequest.headers["If-None-Match"] == "\"v1\"")
    #expect(store.state.forecast == stored)

    await store.send(.opened(server))
    #expect(fixture.requests.count == 2)
  }

  @Test
  func refreshAlwaysFetchesAndMergesNewHistory() async throws {
    let reset = Self.start + 10 * Self.hour
    let fresh = Self.forecast(resetsAt: reset, history: [1, 2], used: 0.7)
    let body = try Self.envelope(fresh)
    let fixture = WireFixture { request in
      switch request.path {
      case "/api/omp/usage": .json(status: 200, body: Self.usageBody)
      case "/api/omp/usage/forecast": .json(status: 200, body: body, headers: ["ETag": "\"v2\""])
      default: .status(404)
      }
    }
    defer { fixture.close() }
    let server = fixture.server
    let id = server.persistenceID
    let fetched = Self.now.addingTimeInterval(-60)
    let seeded = DrawerUsageFeature.State()
    seeded.$cacheByServer.withLock {
      $0[id] = OMPUsageCache(
        usage: Self.usage,
        usageFetchedAt: fetched,
        forecast: Self.forecast(resetsAt: reset, history: [0, 1], used: 0.7),
        forecastETag: "\"v1\"",
        forecastFetchedAt: fetched
      )
    }

    let store = TestStore(initialState: DrawerUsageFeature.State()) {
      DrawerUsageFeature()
    } withDependencies: {
      $0.ompExtras = .liveValue
      $0.date = .constant(Self.now)
    }

    await store.send(.refreshTapped(server)) {
      $0.serverID = id
      $0.isLoading = true
      $0.isRefreshing = true
    }
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.isRefreshing = false
      $0.replays = 1
      $0.$cacheByServer.withLock { $0[id]?.usageFetchedAt = Self.now }
    }
    await store.receive(\.forecastLoaded) {
      $0.$cacheByServer.withLock {
        $0[id]?.forecast = Self.forecast(resetsAt: reset, history: [0, 1, 2], used: 0.7)
        $0[id]?.forecastETag = "\"v2\""
        $0[id]?.forecastFetchedAt = Self.now
      }
    }

    #expect(fixture.requests.map(\.route) == ["GET /api/omp/usage", "GET /api/omp/usage/forecast"])
    #expect(fixture.requests.first?.queryValue("refresh") == "1")
    #expect(fixture.requests.last?.queryValue("since") == String(Int64(Self.start + Self.hour)))
  }

  private static func forecast(
    resetsAt: Double,
    history: [Double],
    used: Double = 0.5,
    fiveHour: [Double]? = nil
  ) -> OMPUsageForecast {
    var windows = [
      OMPUsageForecast.Window(
        limitId: "anthropic:7d",
        label: "7 Day",
        usedFraction: used,
        resetsAt: resetsAt,
        history: history.map { .init(t: start + $0 * hour, used: used) },
        forecast: .init(points: [.init(t: start, used: used), .init(t: resetsAt, used: min(used + 0.2, 1))])
      ),
    ]
    if let fiveHour {
      windows.append(OMPUsageForecast.Window(
        limitId: "anthropic:5h",
        label: "5 Hour",
        usedFraction: used,
        resetsAt: resetsAt,
        history: fiveHour.map { .init(t: start + $0 * hour, used: used) }
      ))
    }
    return OMPUsageForecast(
      generatedAt: start,
      providers: [.init(provider: "anthropic", label: "Claude", windows: windows)]
    )
  }

  private static func envelope(_ forecast: OMPUsageForecast) throws -> String {
    struct Envelope: Encodable { let data: OMPUsageForecast }
    return String(decoding: try JSONEncoder().encode(Envelope(data: forecast)), as: UTF8.self)
  }
}
