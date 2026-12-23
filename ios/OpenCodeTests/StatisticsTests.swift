import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@Suite(.serialized)
struct StatisticsTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)
  private static let nowMilliseconds = 1_800_000_000_000.0

  private static let body = #"""
  {
    "data": {
      "generatedAt": 1800000000000,
      "range": "7d",
      "device": "all",
      "futureField": {"nested": [1, 2, 3]},
      "devices": [
        {"id": "a", "name": "studio", "platform": "linux", "current": true, "dataUntil": 1799999940000},
        {"id": "b", "name": "desk", "platform": "win32", "current": false, "dataUntil": null, "error": "unreachable"}
      ],
      "overall": {
        "totalRequests": 12, "successfulRequests": 9, "failedRequests": 3, "errorRate": 0.25,
        "totalInputTokens": 100, "totalOutputTokens": 20, "totalCacheReadTokens": 3000000000, "totalCacheWriteTokens": 5,
        "cacheRate": 0.9, "cacheSavings": 4.5, "totalCost": 12.5, "unpricedRequests": 2,
        "totalPremiumRequests": 0, "totalAiuNano": null, "avgDuration": null, "avgTtft": null,
        "avgTokensPerSecond": null, "firstTimestamp": 1799990000000, "lastTimestamp": 1799999940000
      },
      "byModel": [
        {"model": "small", "provider": "openai-codex", "totalRequests": 2, "totalInputTokens": 1, "totalOutputTokens": 1,
         "totalCacheReadTokens": 0, "totalCacheWriteTokens": 0, "totalCost": 0, "unpricedRequests": 2, "avgTtft": null},
        {"model": "large", "provider": "anthropic", "totalRequests": 10, "totalInputTokens": 99, "totalOutputTokens": 19,
         "totalCacheReadTokens": 0, "totalCacheWriteTokens": 0, "totalCost": 12.5, "unpricedRequests": 0}
      ],
      "byFolder": [
        {"folder": "/home/kit/app", "totalRequests": 4, "totalCost": 1},
        {"folder": "C:\\Users\\kit\\site", "totalRequests": 8, "totalCost": 11.5}
      ],
      "byAgentType": [
        {"agentType": "subagent", "totalRequests": 6, "totalInputTokens": 1, "totalOutputTokens": 1,
         "totalCacheReadTokens": 0, "totalCacheWriteTokens": 0, "totalCost": 2.5},
        {"agentType": "main", "totalRequests": 6, "totalInputTokens": 1, "totalOutputTokens": 1,
         "totalCacheReadTokens": 0, "totalCacheWriteTokens": 0, "totalCost": 10}
      ],
      "bySideChannel": [{"category": "title", "decision": false, "totalRequests": 1}],
      "timeSeries": [{"timestamp": 1799999000000, "requests": 12, "errors": 3, "tokens": 125, "cost": 12.5}],
      "costSeries": [{"timestamp": 1799999000000, "model": "large", "cost": 12.5}],
      "providers": [
        {"provider": "anthropic", "totalRequests": 10, "totalTokens": 118, "totalCost": 12.5, "plan": {"name": "Max"}}
      ],
      "tools": [{"tool": "read", "calls": 10, "errors": 1}, {"tool": "bash", "calls": 40, "errors": 0}]
    }
  }
  """#

  @Test
  func decodesAReportWithUnknownFieldsAndNulls() throws {
    let report = try JSONDecoder().decode(OpenCodeClient.DataPayload<OMPReport>.self, from: Data(Self.body.utf8)).data

    #expect(report.devices.map(\.id) == ["a", "b"])
    #expect(report.devices[0].dataDate == Date(timeIntervalSince1970: 1_799_999_940))
    #expect(report.devices[1].dataDate == nil)
    #expect(report.devices[1].error == "unreachable")
    #expect(report.overall.totalTokens == 3_000_000_125)
    #expect(report.overall.avgTokensPerSecond == nil)
    #expect(report.overall.unpricedRequests == 2)
    #expect(report.timeSeries.map(\.tokens) == [125])

    let stored = try JSONDecoder().decode(OMPReport.self, from: JSONEncoder().encode(report))
    #expect(stored == report)
  }

  @Test
  func listsPutTheLargestFirstAndNameTheirRows() throws {
    let report = try JSONDecoder().decode(OpenCodeClient.DataPayload<OMPReport>.self, from: Data(Self.body.utf8)).data

    let models = StatisticsList.models.rows(in: report)
    #expect(models.map(\.title) == ["large", "small"])
    #expect(models.last?.value == "No Price")
    let projects = StatisticsList.projects.rows(in: report)
    #expect(projects.map(\.title) == ["site", "app"])
    #expect(projects.last?.subtitle == "/home/kit/app")
    #expect(StatisticsList.tools.rows(in: report).map(\.title) == ["bash", "read"])
    #expect(StatisticsList.agents.rows(in: report).map(\.title) == ["Main Agent", "Subagents"])
    #expect(StatisticsFigure.details(of: report.overall).map(\.value) == ["12", "90%", "25%", "—"])
    #expect(StatisticsText.footer(unpriced: 0, updated: "Updated now") == "Updated now")
    #expect(StatisticsText.unpriced(0) == nil)
    #expect(StatisticsText.unpriced(1)?.hasPrefix("1 request has no price") == true)
    #expect(StatisticsText.unpriced(2)?.hasPrefix("2 requests have no price") == true)
  }

  @Test
  func devicesAreNamedByPlatformUntilTwoShareOne() {
    let linux = OMPReport.Device(id: "a", name: "studio", platform: "linux")
    let windows = OMPReport.Device(id: "b", name: "desk", platform: "win32")
    let mac = OMPReport.Device(id: "c", name: "book", platform: "darwin")
    let secondLinux = OMPReport.Device(id: "d", name: "rack", platform: "linux")

    let distinct = [linux, windows, mac]
    #expect(distinct.map { StatisticsText.deviceLabel($0, among: distinct) } == ["Linux", "Windows", "Mac"])
    let shared = [linux, windows, secondLinux]
    #expect(shared.map { StatisticsText.deviceLabel($0, among: shared) } == ["studio", "Windows", "rack"])
    #expect(StatisticsText.dataStatus(windows, now: Self.now) == "No data yet")
    let broken = OMPReport.Device(id: "e", name: "old", platform: "linux", dataUntil: 1, error: "unreachable")
    #expect(StatisticsText.dataStatus(broken, now: Self.now) == "Couldn’t read this computer’s data")
  }

  @Test
  func longHistoriesAreGroupedWithoutLosingTotals() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let day = 86_400_000.0
    var report = Self.report(requests: 1)
    report.timeSeries = (0..<400).map { index in
      OMPReport.Point(timestamp: Self.nowMilliseconds - Double(index) * day, tokens: 2, cost: 1)
    }

    let all = try #require(StatisticsTimeline(report: report, range: .all, calendar: calendar))
    #expect(all.bars.count <= StatisticsTimeline.barLimit)
    #expect(all.bars.reduce(0) { $0 + $1.tokens } == 800)
    #expect(Set(all.bars.map(\.start)).count == all.bars.count)

    report.timeSeries = Array(report.timeSeries.prefix(3))
    let week = try #require(StatisticsTimeline(report: report, range: .week, calendar: calendar))
    #expect(week.bars.count == 3)
    #expect(week.domain.lowerBound == Self.now.addingTimeInterval(-7 * 86_400))

    report.timeSeries = [OMPReport.Point(timestamp: Self.nowMilliseconds, tokens: 2, cost: 1)]
    let today = try #require(StatisticsTimeline(report: report, range: .today, calendar: calendar))
    #expect(today.domain.lowerBound == calendar.startOfDay(for: Self.now))
    #expect(today.bars.map { $0.end.timeIntervalSince($0.start) } == [3_600])

    report.timeSeries = []
    #expect(StatisticsTimeline(report: report, range: .week, calendar: calendar) == nil)
  }

  @Test
  func openingShowsTheCacheThenConfirmsItWithItsETag() async throws {
    let fixture = WireFixture { _ in .status(304) }
    defer { fixture.close() }
    let server = fixture.server
    let id = server.persistenceID
    let selection = OMPReportSelection()
    let stored = Self.report(requests: 7)
    var cache = StatisticsCache()
    cache.store(stored, etag: "\"v1\"", for: selection, at: Self.now.addingTimeInterval(-3_600))
    let seededCache = cache
    let seeded = StatisticsFeature.State(server: server)
    seeded.$cacheByServer.withLock { $0[id] = seededCache }

    let store = TestStore(initialState: StatisticsFeature.State(server: server)) {
      StatisticsFeature()
    } withDependencies: {
      $0.ompExtras = .liveValue
      $0.date = .constant(Self.now)
    }

    await store.send(.task) {
      $0.hasOpened = true
      $0.isLoading = true
    }
    #expect(store.state.entry?.report == stored)

    cache.confirm(selection, at: Self.now)
    let confirmedCache = cache
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.$cacheByServer.withLock { $0[id] = confirmedCache }
    }
    #expect(store.state.entry?.report == stored)

    let request = try #require(fixture.requests.first)
    #expect(request.route == "GET /api/omp/report")
    #expect(request.queryValue("device") == "all")
    #expect(request.queryValue("range") == "7d")
    #expect(request.headers["If-None-Match"] == "\"v1\"")

    await store.send(.task)
    #expect(fixture.requests.count == 1)
  }

  @Test
  func switchingShowsThatCombinationsCacheAtOnce() async {
    let server = Self.server()
    let id = server.persistenceID
    let device = OMPReportSelection(device: "a", range: .week)
    let stored = Self.report(requests: 3)
    let fresh = Self.report(requests: 4)
    var cache = StatisticsCache()
    cache.store(stored, etag: "\"a1\"", for: device, at: Self.now.addingTimeInterval(-60))
    let seededCache = cache
    let seeded = StatisticsFeature.State(server: server)
    seeded.$cacheByServer.withLock { $0[id] = seededCache }
    let requests = LockIsolated<[String]>([])

    let store = TestStore(initialState: StatisticsFeature.State(server: server)) {
      StatisticsFeature()
    } withDependencies: {
      $0.date = .constant(Self.now)
      $0.ompExtras.report = { _, selection, etag throws(OpenCodeClientError) in
        requests.withValue { $0.append("\(selection.device) \(selection.range.rawValue) \(etag ?? "none")") }
        return .updated(fresh, etag: "\"a2\"")
      }
    }

    await store.send(.deviceChanged("a")) {
      $0.selection.device = "a"
      $0.isLoading = true
    }
    #expect(store.state.entry?.report == stored)

    cache.store(fresh, etag: "\"a2\"", for: device, at: Self.now)
    let refreshedCache = cache
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.$cacheByServer.withLock { $0[id] = refreshedCache }
    }
    await store.send(.deviceChanged("a"))
    #expect(requests.value == ["a 7d \"a1\""])
  }

  @Test
  func lateResponsesNeverReplaceTheCurrentCombination() async {
    let server = Self.server()
    let id = server.persistenceID
    let week = OMPReportSelection(device: "all", range: .week)
    let day = OMPReportSelection(device: "all", range: .day)
    let weekReport = Self.report(requests: 70)
    let dayReport = Self.report(requests: 10)
    let gate = AsyncStream<Void>.makeStream()

    let store = TestStore(initialState: StatisticsFeature.State(server: server)) {
      StatisticsFeature()
    } withDependencies: {
      $0.date = .constant(Self.now)
      $0.ompExtras.report = { _, selection, _ throws(OpenCodeClientError) in
        guard selection == week else { return .updated(dayReport, etag: nil) }
        for await _ in gate.stream { break }
        return .updated(weekReport, etag: nil)
      }
    }

    await store.send(.task) {
      $0.hasOpened = true
      $0.isLoading = true
    }
    await store.send(.rangeChanged(.day)) {
      $0.selection.range = .day
    }
    var cache = StatisticsCache()
    cache.store(dayReport, etag: nil, for: day, at: Self.now)
    let dayCache = cache
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.$cacheByServer.withLock { $0[id] = dayCache }
    }
    gate.continuation.finish()

    await store.send(.loaded(week, .success(.updated(weekReport, etag: nil))))
    await store.send(.loaded(week, .success(.unsupported)))
    await store.send(.loaded(week, .failure(OpenCodeClientError(message: "Late"))))
    #expect(store.state.entry?.report == dayReport)
  }

  @Test
  func aDeviceThatIsGoneFallsBackToAll() async {
    let server = Self.server()
    let id = server.persistenceID
    let gone = OMPReportSelection(device: "gone", range: .week)
    let all = OMPReportSelection()
    let report = Self.report(requests: 5)
    let store = TestStore(initialState: StatisticsFeature.State(server: server)) {
      StatisticsFeature()
    } withDependencies: {
      $0.date = .constant(Self.now)
      $0.ompExtras.report = { _, _, _ throws(OpenCodeClientError) in .updated(report, etag: nil) }
    }

    await store.send(.deviceChanged("gone")) {
      $0.selection.device = "gone"
      $0.isLoading = true
    }
    var cache = StatisticsCache()
    cache.store(report, etag: nil, for: gone, at: Self.now)
    let goneCache = cache
    await store.receive(\.loaded) {
      $0.selection.device = "all"
      $0.$cacheByServer.withLock { $0[id] = goneCache }
    }
    cache.store(report, etag: nil, for: all, at: Self.now)
    let allCache = cache
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.$cacheByServer.withLock { $0[id] = allCache }
    }
    #expect(store.state.entry?.report == report)
  }

  @Test(arguments: [404, 501])
  func aServerWithoutTheReportSaysSo(status: Int) async {
    let fixture = WireFixture { _ in .status(status) }
    defer { fixture.close() }
    let store = TestStore(initialState: StatisticsFeature.State(server: fixture.server)) {
      StatisticsFeature()
    } withDependencies: {
      $0.ompExtras = .liveValue
      $0.date = .constant(Self.now)
    }

    await store.send(.task) {
      $0.hasOpened = true
      $0.isLoading = true
    }
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.isUnsupported = true
    }
    #expect(store.state.entry == nil)
    #expect(store.state.errorMessage == nil)
  }

  @Test
  func aFailedRefreshKeepsTheCachedReport() async {
    let server = Self.server()
    let id = server.persistenceID
    let stored = Self.report(requests: 7)
    var cache = StatisticsCache()
    cache.store(stored, etag: nil, for: OMPReportSelection(), at: Self.now)
    let seededCache = cache
    let seeded = StatisticsFeature.State(server: server)
    seeded.$cacheByServer.withLock { $0[id] = seededCache }
    let store = TestStore(initialState: StatisticsFeature.State(server: server)) {
      StatisticsFeature()
    } withDependencies: {
      $0.date = .constant(Self.now)
      $0.ompExtras.report = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Offline")
      }
    }

    await store.send(.refresh) {
      $0.isLoading = true
    }
    await store.receive(\.loaded) {
      $0.isLoading = false
      $0.errorMessage = "Offline"
    }
    #expect(store.state.entry?.report == stored)
  }

  @Test
  func activityGridEndsThisWeekAndStacksWeeksFromTheBottom() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    calendar.firstWeekday = 1
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 10)))
    let activity = OMPReport.Activity(
      lifetimeTokens: 230, peakTokens: 100, currentStreak: 1, longestStreak: 233, longestTaskMs: 60_900_000,
      days: [.init(day: "2025-01-01", tokens: 100), .init(day: "2026-12-14", tokens: 100), .init(day: "2026-12-22", tokens: 30)]
    )
    let grid = TokenActivityGrid(activity, now: now, calendar: calendar)

    #expect(grid.weeks.count == TokenActivityGrid.weekCount)
    #expect(grid.weeks.allSatisfy { $0.days.count == 7 })
    let last = grid.weeks[25].days
    #expect(calendar.component(.day, from: last[2].date) == 22)
    #expect(last.map { $0.levels[.daily] } == [0, 0, 2, 0, 0, 0, 0])
    #expect(last.map { $0.levels[.weekly] } == [0, 0, 0, 0, 2, 2, 2])
    #expect(last.map { $0.levels[.cumulative] } == [4, 4, 4, 4, 4, 4, 4])
    #expect(grid.weeks[24].days[1].levels[.daily] == 4)
    #expect(grid.weeks[24].days.allSatisfy { $0.levels[.weekly] == 4 })
    #expect(grid.weeks[0].days.map { $0.levels[.cumulative] } == [0, 0, 0, 2, 2, 2, 2])
    #expect(grid.weeks.compactMap(\.month) == ["J", "A", "S", "O", "N", "D"])

    typealias Cell = TokenActivityGrid.Cell
    func cell(_ x: CGFloat, _ y: CGFloat, holding held: Cell? = nil, mode: TokenActivityMode = .daily) -> Cell {
      grid.cell(at: CGPoint(x: x * 13, y: y * 13), pitch: 13, holding: held, mode: mode)
    }
    #expect(grid.today == Cell(week: 25, day: 2))
    #expect(cell(24.5, 1.5) == Cell(week: 24, day: 1))
    #expect(cell(24.9, 2.3, holding: Cell(week: 24, day: 1)) == Cell(week: 24, day: 1))
    #expect(cell(25.3, 1.5, holding: Cell(week: 24, day: 1)) == Cell(week: 24, day: 1))
    #expect(cell(23.5, 2.4, holding: Cell(week: 24, day: 1)) == Cell(week: 23, day: 2))
    #expect(cell(40, 6.5) == grid.today)
    #expect(cell(-3, -3) == Cell(week: 0, day: 0))
    #expect(cell(24.5, 5.5, mode: .weekly) == Cell(week: 24, day: 0))
    #expect(grid.cell(on: grid.date(of: grid.today)) == grid.today)
    #expect(grid.cell(1, from: grid.today, mode: .daily) == grid.today)
    #expect(grid.cell(-3, from: grid.today, mode: .daily) == Cell(week: 24, day: 6))
    #expect(TokenActivityMode.allCases.map { grid.tokens(in: grid.today, mode: $0) } == [30, 30, 230])
    #expect(grid.tokens(in: Cell(week: 24, day: 0), mode: .cumulative) == 200)
    #expect(TokenActivityMode.allCases.map { grid.title(of: grid.today, mode: $0) } == ["Today", "This Week", "Through Today"])
    #expect(activity.figures.map(\.value) == ["230", "100", "1 day", "233 days", "16h 55m"])
    #expect(StatisticsText.duration(2_700) == "45m")
  }

  private static func server() -> OpenCodeServer {
    OpenCodeServer(url: "https://statistics-\(UUID().uuidString.lowercased()).invalid", username: "user", password: "secret")
  }

  private static func report(requests: Int) -> OMPReport {
    OMPReport(
      generatedAt: nowMilliseconds,
      devices: [
        .init(id: "a", name: "studio", platform: "linux", dataUntil: nowMilliseconds),
        .init(id: "b", name: "desk", platform: "win32"),
      ],
      overall: .init(
        totalRequests: requests,
        errorRate: 0,
        totalInputTokens: 1,
        totalOutputTokens: 1,
        totalCacheReadTokens: 0,
        totalCacheWriteTokens: 0,
        cacheRate: 0,
        totalCost: 1
      )
    )
  }
}
