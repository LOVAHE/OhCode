import Foundation
import Testing
@testable import OpenCode

struct PerfReportTests {
  private enum Inner: Equatable {
    case watchdogElapsed(generation: Int)
    case tapped
  }

  private enum Outer: Equatable {
    case session(id: String, action: Inner)
    case home(Inner)
  }

  private func request(
    _ t: Double, _ durMs: Double = 100, route: String = "/api/session/{ses}/message", method: String = "GET",
    status: Int? = 200, bg: Bool = false
  ) -> PerfRequestEntry {
    PerfRequestEntry(
      t: t, durMs: durMs, method: method, route: route, query: nil, status: status,
      reqBytes: 10, respBytes: 100, retry: 0, bg: bg, error: nil
    )
  }

  private func input(_ data: PerfRecordingData, durationMs: Double, metricKit: [MetricKitPayload] = []) -> PerfReportBuilder.Input {
    PerfReportBuilder.Input(
      id: "report", app: .init(version: "1.0", build: "1", commit: nil, distribution: "Debug"),
      device: .init(model: "iPhone", system: "iOS 26.0"), startedAt: Date(timeIntervalSince1970: 1_700_000_000),
      durationMs: durationMs, endReason: "user", options: .init(frameProbe: false), sampleIntervalMs: 5_000,
      data: data, metricKit: metricKit
    )
  }

  @Test func routesReplaceIDsHashesAndCredentials() {
    #expect(PerfRedaction.route("/api/session/ses_01JABCDEFGH/message/msg_01JXYZ12345") == "/api/session/{ses}/message/{msg}")
    #expect(PerfRedaction.route("/api/experimental/media/" + String(repeating: "a1", count: 32)) == "/api/experimental/media/{hash}")
    #expect(PerfRedaction.route("/api/shell/\(UUID().uuidString)/output") == "/api/shell/{uuid}/output")
    #expect(PerfRedaction.route("/api/experimental/mcp/github/connect") == "/api/experimental/mcp/{name}/connect")
    #expect(PerfRedaction.route("/api/session/active") == "/api/session/active")
    #expect(PerfRedaction.route("/api/omp/usage") == "/api/omp/usage")
    #expect(PerfRedaction.route("/auth/connect/SECRETCODE") == "/auth/connect/{x}")
    #expect(PerfRedaction.route("/api/fs/read/Users/me/notes.md") == "/api/fs/read/{x}")
    #expect(PerfRedaction.route("/api/thing/My File.txt") == "/api/thing/{x}")
  }

  @Test func queryKeepsKeysAndOnlyPlainWhitelistedValues() throws {
    let url = try #require(URL(string: "https://host.invalid/api/session?limit=50&order=desc&location%5Bdirectory%5D=/Users/me/project&search=secret%20words"))
    #expect(PerfRedaction.query(url) == "limit=50&order=desc&location[directory]=*&search=*")
    #expect(PerfRedaction.query(URL(string: "https://host.invalid/api/info")) == nil)
  }

  @Test func actionNamesAreCasePathsWithoutPayloads() {
    #expect(PerfRedaction.caseName(Outer.session(id: "ses_secret", action: .watchdogElapsed(generation: 4))) == "session.watchdogElapsed")
    #expect(PerfRedaction.caseName(Outer.home(.tapped)) == "home.tapped")
  }

  @Test func sseEventTypeReadsTheLeadingTypeOnly() {
    #expect(PerfRedaction.sseEventType("data: {\"type\":\"session.text.delta\",\"data\":{\"delta\":\"hello\"}}") == "session.text.delta")
    #expect(PerfRedaction.sseEventType("data: {\"data\":{\"text\":\"\\\"type\\\":\\\"x\\\"\"}}") == "unknown")
    #expect(PerfRedaction.sseEventType("data: {\"type\":\"has space\"}") == "unknown")
  }

  @Test func intervalStatsTrackCadenceAndCost() {
    var stat = PerfIntervalStat()
    stat.fire(at: 1_000, spentMs: 2)
    stat.fire(at: 6_000, spentMs: 4, background: true)
    stat.fire(at: 11_000, spentMs: 3)
    #expect(stat.count == 3)
    #expect(stat.background == 1)
    #expect(stat.meanIntervalMs == 5_000)
    #expect(stat.minIntervalMs == 5_000)
    #expect(stat.spentMs == 9)
    #expect(stat.maxSpentMs == 4)
  }

  @Test func actionsFeedNamedScheduleSourcesAndRecentActions() {
    var aggregate = PerfAggregate()
    for index in 0..<6 {
      aggregate.record(action: "home.sessionDetail.presented.watchdogElapsed", at: Double(index) * 30_000, durationMs: 0.5, background: false)
    }
    aggregate.record(action: "home.inboxSidebar.drawerUsage.loaded.success", at: 1_000, durationMs: 1, background: true)
    #expect(aggregate.schedule["session.watchdog"]?.count == 6)
    #expect(aggregate.schedule["session.watchdog"]?.meanIntervalMs == 30_000)
    #expect(aggregate.schedule["drawer.usagePoll"]?.background == 1)
    #expect(aggregate.recentActions.count == 5)
    #expect(aggregate.recentActions.last == "home.inboxSidebar.drawerUsage.loaded.success")
    #expect(aggregate.actions["home.sessionDetail.presented.watchdogElapsed"]?.count == 6)
  }

  @Test func rawRequestsAreCappedWhileAggregatesKeepCounting() {
    var data = PerfRecordingData()
    for index in 0..<(PerfRecordingData.maxRequests + 5) {
      data.add(request: request(Double(index)))
    }
    #expect(data.requests.count == PerfRecordingData.maxRequests)
    #expect(data.requestsDropped == 5)
    #expect(data.aggregate.routes["GET /api/session/{ses}/message"]?.fires.count == PerfRecordingData.maxRequests + 5)
  }

  @Test func dictionariesFoldOverflowIntoOther() {
    var aggregate = PerfAggregate()
    for index in 0..<(PerfAggregate.maxSSETypes + 3) {
      aggregate.sseLine(at: Double(index), bytes: 10, type: "type\(index)")
    }
    #expect(aggregate.sse.types.count == PerfAggregate.maxSSETypes + 1)
    #expect(aggregate.sse.types[PerfAggregate.otherKey] == 3)
  }

  @Test func secondsAttributeAnimationToScreensAndSources() {
    var aggregate = PerfAggregate()
    aggregate.record(second: PerfSecond(
      atMs: 0, screen: "Session", background: false, runLoopWakeups: 60, mainBusyMs: 12, actions: 0,
      redraw: [(source: "AgentActivityGlyph.orb", kind: "timeline", ticks: 60, hitches: 1)],
      probeFrames: 0, probeHitches: 0, probeMaxFrameMs: 0
    ))
    aggregate.record(second: PerfSecond(
      atMs: 1_000, screen: "Session", background: false, runLoopWakeups: 2, mainBusyMs: 1, actions: 1,
      redraw: [], probeFrames: 0, probeHitches: 0, probeMaxFrameMs: 0
    ))
    #expect(aggregate.screens["Session"]?.seconds == 2)
    #expect(aggregate.screens["Session"]?.animatingSeconds == 1)
    #expect(aggregate.screens["Session"]?.idleAnimatingSeconds == 1)
    #expect(aggregate.redraw["AgentActivityGlyph.orb"]?.idleActiveSeconds == 1)
    #expect(aggregate.redraw["AgentActivityGlyph.orb"]?.screens["Session"] == 1)
    #expect(aggregate.minutes.first?.hitches == 1)
  }

  @Test func radioBurstsSplitOnIdleGapsAndCountWakeupsAfterTheTail() {
    var data = PerfRecordingData()
    data.add(request: request(0, 200, route: "/api/session"))
    data.add(request: request(500, 100, route: "/api/session/{ses}/message"))
    data.add(request: request(10_000, 100, route: "/api/omp/usage"))
    data.add(request: request(12_000, 100, route: "/api/session/{ses}/billing"))
    data.aggregate.sseLine(at: 40_000, bytes: 12, type: nil)
    let radio = PerfReportBuilder.analyzeRadio(data.aggregate.radio, requests: data.requests, durationMs: 60_000)
    #expect(radio.bursts.count == 4)
    #expect(radio.radioWakeups == 3)
    #expect(radio.bursts.map(\.starter) == [
      "GET /api/session", "GET /api/omp/usage", "GET /api/session/{ses}/billing", PerfReportBuilder.streamStarter,
    ])
    #expect(radio.bursts.map(\.radioWakeup) == [true, true, false, true])
    #expect(radio.gapHistogram["1-3s"] == 1)
    #expect(radio.wakeupStarters["GET /api/omp/usage"] == 1)
  }

  @Test func phaseDurationsSplitActiveBackgroundAndLocked() {
    let phases = PerfReportBuilder.phaseDurations([
      PerfPhaseEvent(t: 0, phase: "active"),
      PerfPhaseEvent(t: 10_000, phase: "inactive"),
      PerfPhaseEvent(t: 11_000, phase: "background"),
      PerfPhaseEvent(t: 12_000, phase: "locked"),
      PerfPhaseEvent(t: 40_000, phase: "foreground"),
      PerfPhaseEvent(t: 40_500, phase: "unlocked"),
      PerfPhaseEvent(t: 41_000, phase: "active"),
    ], durationMs: 60_000)
    #expect(phases.activeMs == 29_000)
    #expect(phases.inactiveMs == 1_000)
    #expect(phases.backgroundMs == 30_000)
    #expect(phases.lockedMs == 28_500)
  }

  @Test func reportSummarizesAndRanksEnergySuspects() throws {
    var data = PerfRecordingData()
    for index in 0..<20 {
      data.add(request: request(Double(index) * 15_000, 80, route: "/api/omp/usage"))
    }
    data.add(request: request(1_000, 50, route: "/api/session"))
    data.aggregate.record(second: PerfSecond(
      atMs: 2_000, screen: "Session", background: false, runLoopWakeups: 120, mainBusyMs: 30, actions: 0,
      redraw: [(source: "MarkLoadingView.shimmer", kind: "timeline", ticks: 60, hitches: 0)],
      probeFrames: 0, probeHitches: 0, probeMaxFrameMs: 0
    ))
    data.aggregate.record(stallAt: 3_000, durationMs: 400, screen: "Session", background: false)
    data.aggregate.record(sample: PerfProcessSample(
      t: 5_000, intervalMs: 5_000, cpuMs: 250, cpuPercent: 5, footprintMB: 120, residentMB: 150,
      interruptWakeups: 40, idleWakeups: 10, timerWakeups: 60, energyNanojoules: 2e9, gpuMs: 5,
      thermal: "fair", lowPower: false, batteryLevel: 0.8, batteryState: "unplugged", background: false
    ))
    data.aggregate.record(sample: PerfProcessSample(
      t: 300_000, intervalMs: 295_000, cpuMs: 2_000, cpuPercent: 0.7, footprintMB: 130, residentMB: 160,
      interruptWakeups: 100, idleWakeups: 50, timerWakeups: 200, energyNanojoules: 8e9, gpuMs: nil,
      thermal: "nominal", lowPower: true, batteryLevel: 0.78, batteryState: "unplugged", background: true
    ))
    let report = PerfReportBuilder.build(input(data, durationMs: 300_000))

    #expect(report.schema == 1)
    #expect(report.summary.network.requests == 21)
    #expect(report.summary.network.radioWakeups == 20)
    #expect(report.summary.cpuSeconds == 2.25)
    #expect(report.summary.energyJoules == 10)
    #expect(report.summary.thermalMax == "fair")
    #expect(report.summary.lowPowerSeen)
    #expect(report.summary.battery.delta == -0.02)
    #expect(report.summary.wakeups.perMinute == 80)
    #expect(report.summary.main.stalls == 1)
    #expect(report.summary.main.idleAnimatingSeconds == 1)
    let top = try #require(report.summary.energySuspects.first)
    #expect(top.rank == 1)
    #expect(top.kind == "network")
    #expect(top.name == "GET /api/omp/usage")
    #expect(report.summary.energySuspects.contains { $0.kind == "animation" && $0.name == "MarkLoadingView.shimmer" })
    let usage = try #require(report.network.routes.first)
    #expect(usage.route == "GET /api/omp/usage")
    #expect(usage.meanIntervalMs == 15_000)
    #expect(usage.radioWakeupsStarted == 20)
  }

  @Test func encodingStaysUnderTheSizeLimitByCuttingRawRequests() throws {
    var data = PerfRecordingData()
    for index in 0..<2_000 {
      data.add(request: request(Double(index) * 10))
    }
    let report = PerfReportBuilder.build(input(data, durationMs: 30_000))
    let full = PerfReportBuilder.encode(report)
    let limited = PerfReportBuilder.encode(report, maxBytes: full.count / 3)
    #expect(limited.count <= full.count / 3)
    let decoded = try JSONDecoder.iso8601.decode(PerfReport.self, from: limited)
    #expect(decoded.network.requests.count + decoded.network.requestsTruncatedForSize == 2_000)
    #expect(decoded.network.routes.first?.count == 2_000)
  }

  @Test func metricKitPayloadsRideAsJSONWithADailySummary() throws {
    let json = """
    {"cpuMetrics":{"cumulativeCPUTime":"120 sec"},"gpuMetrics":{"cumulativeGPUTime":"8 sec"},\
    "applicationTimeMetrics":{"cumulativeForegroundTime":"900 sec","cumulativeBackgroundTime":"60 sec"},\
    "networkTransferMetrics":{"cumulativeWifiDownload":"12 MB","cumulativeCellularUpload":"1 MB"},\
    "displayMetrics":{"averagePixelLuminance":{"averageValue":42,"unit":"apl"}}}
    """
    let payload = MetricKitPayload(
      id: UUID(), kind: .metric, receivedAt: Date(), windowStart: Date(timeIntervalSince1970: 0),
      windowEnd: Date(timeIntervalSince1970: 86_400), applicationVersion: "1.0", counts: .init(), jsonUTF8: json
    )
    let section = PerfReportBuilder.metricKit([payload])
    let day = try #require(section.daily.first)
    #expect(day.cumulativeCPUTime == "120 sec")
    #expect(day.cumulativeGPUTime == "8 sec")
    #expect(day.cumulativeForegroundTime == "900 sec")
    #expect(day.wifiDownload == "12 MB")
    #expect(day.cellularUpload == "1 MB")
    #expect(day.averagePixelLuminance?["averageValue"] == PerfJSON.number(42))
    #expect(section.payloads.first?.json["cpuMetrics"]?["cumulativeCPUTime"] == PerfJSON.string("120 sec"))
  }
}

private extension JSONDecoder {
  static var iso8601: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
