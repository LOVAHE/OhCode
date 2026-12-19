import Foundation

nonisolated enum PerfReportBuilder {
  static let maxReportBytes = 4_700_000
  static let burstGapMs = 1_000.0
  static let radioTailMs = 7_000.0
  static let maxBursts = 3_000
  static let stallThresholdMs = 100.0
  static let timerWakeupSeconds = 0.05
  static let suspectCount = 15

  struct Input: Sendable {
    var id: String
    var app: PerfReport.App
    var device: PerfReport.Device
    var startedAt: Date
    var durationMs: Double
    var endReason: String
    var options: PerfReport.Options
    var sampleIntervalMs: Double
    var data: PerfRecordingData
    var metricKit: [MetricKitPayload]
  }

  static func build(_ input: Input) -> PerfReport {
    let aggregate = input.data.aggregate
    let durationMs = max(input.durationMs, aggregate.lastEventMs, 1)
    let minutes = max(durationMs / 60_000, 1.0 / 60)
    let phases = phaseDurations(aggregate.phases, durationMs: durationMs)
    let radio = analyzeRadio(aggregate.radio, requests: input.data.requests, durationMs: durationMs)
    let routes = routeList(aggregate.routes, starters: radio.starters, wakeupStarters: radio.wakeupStarters)
    let sources = aggregate.schedule.map { source($0.key, $0.value, minutes: minutes) }.sorted { $0.fires > $1.fires }
    let recurring = aggregate.actions
      .filter { $0.value.count >= 3 }
      .map { source($0.key, $0.value, minutes: minutes) }
      .sorted { $0.fires > $1.fires }
      .prefix(40)
    let backgroundTasks = aggregate.backgroundTasks.map { source($0.key, $0.value, minutes: minutes) }.sorted { $0.spentMs > $1.spentMs }
    let redraw = aggregate.redraw.map { key, stat in
      PerfReport.Redraw(
        source: key, kind: stat.kind, ticks: stat.ticks, activeSeconds: stat.activeSeconds,
        idleActiveSeconds: stat.idleActiveSeconds, backgroundTicks: stat.backgroundTicks,
        maxPerSecond: stat.maxPerSecond, hitches: stat.hitches, screens: stat.screens
      )
    }.sorted { $0.ticks > $1.ticks }
    let actions = aggregate.actions.map { key, stat in
      PerfReport.Action(
        name: key, count: stat.count, totalMs: rnd(stat.spentMs), maxMs: rnd(stat.maxSpentMs),
        meanMs: rnd(stat.count > 0 ? stat.spentMs / Double(stat.count) : 0), meanIntervalMs: stat.meanIntervalMs.map { rnd($0) }
      )
    }.sorted { $0.totalMs > $1.totalMs }

    let summary = makeSummary(
      input: input, durationMs: durationMs, minutes: minutes, phases: phases, radio: radio,
      routes: routes, sources: sources, backgroundTasks: backgroundTasks, redraw: redraw
    )
    let sse = aggregate.sse
    return PerfReport(
      id: input.id,
      app: input.app,
      device: input.device,
      startedAt: input.startedAt,
      endedAt: input.startedAt.addingTimeInterval(durationMs / 1_000),
      durationMs: rnd(durationMs),
      endReason: input.endReason,
      options: input.options,
      summary: summary,
      network: PerfReport.Network(
        routes: routes, requests: input.data.requests, requestsDropped: input.data.requestsDropped,
        requestsTruncatedForSize: 0,
        radio: PerfReport.Radio(
          slotMs: PerfActivityBitmap.slotMs, burstGapMs: burstGapMs, tailMs: radioTailMs,
          bursts: Array(radio.bursts.prefix(maxBursts)), burstsOmitted: max(0, radio.bursts.count - maxBursts),
          gapHistogram: radio.gapHistogram
        )
      ),
      sse: PerfReport.SSE(
        connectAttempts: sse.connectAttempts, connected: sse.connected, endReasons: sse.endReasons,
        connectedMs: rnd(sse.connectedMs), longestConnectedMs: rnd(sse.longestConnectedMs),
        reconnectDelayMeanMs: sse.reconnectDelay.count > 0 ? rnd(sse.reconnectDelay.spentMs / Double(sse.reconnectDelay.count)) : nil,
        reconnectDelayMaxMs: sse.reconnectDelay.count > 0 ? rnd(sse.reconnectDelay.maxSpentMs) : nil,
        lines: sse.lines, events: sse.events, heartbeats: sse.heartbeats, bytes: sse.bytes, types: sse.types, log: sse.log
      ),
      scheduling: PerfReport.Scheduling(
        sources: sources, recurringActions: Array(recurring), backgroundTasks: backgroundTasks,
        rules: Dictionary(PerfScheduleSources.rules.map { ($0.source, $0.tokens) }, uniquingKeysWith: { $0 + ["|"] + $1 })
      ),
      mainThread: PerfReport.MainThread(
        stallThresholdMs: stallThresholdMs, stallCount: aggregate.stallCount, stallMs: rnd(aggregate.stallMs),
        stallBuckets: aggregate.stallBuckets, stalls: aggregate.stalls, screens: aggregate.screens, redraw: redraw,
        frameProbe: input.options.frameProbe ? aggregate.frameProbe : nil
      ),
      reducer: PerfReport.Reducer(actions: actions, totalMs: rnd(actions.reduce(0) { $0 + $1.totalMs })),
      process: PerfReport.Process(sampleIntervalMs: input.sampleIntervalMs, samples: aggregate.samples),
      lifecycle: PerfReport.Lifecycle(phases: aggregate.phases),
      timeline: aggregate.minutes,
      metricKit: metricKit(input.metricKit),
      overhead: PerfReport.Overhead(
        reducerHookMs: rnd(aggregate.reducerHookMs), samplerMs: rnd(aggregate.samplerMs),
        persistMs: rnd(aggregate.persistMs), persistBytes: aggregate.persistBytes
      )
    )
  }

  struct Phases: Equatable, Sendable {
    var activeMs = 0.0
    var inactiveMs = 0.0
    var backgroundMs = 0.0
    var lockedMs = 0.0
  }

  static func phaseDurations(_ events: [PerfPhaseEvent], durationMs: Double) -> Phases {
    var result = Phases()
    var phase = "active"
    var phaseSince = 0.0
    var lockedSince: Double?
    func close(_ until: Double) {
      let span = max(0, until - phaseSince)
      switch phase {
      case "background": result.backgroundMs += span
      case "inactive": result.inactiveMs += span
      default: result.activeMs += span
      }
      phaseSince = until
    }
    for event in events.sorted(by: { $0.t < $1.t }) {
      switch event.phase {
      case "active", "inactive", "background":
        close(event.t)
        phase = event.phase
      case "locked":
        if lockedSince == nil { lockedSince = event.t }
      case "unlocked":
        if let since = lockedSince { result.lockedMs += max(0, event.t - since) }
        lockedSince = nil
      default:
        break
      }
    }
    close(durationMs)
    if let since = lockedSince { result.lockedMs += max(0, durationMs - since) }
    return result
  }

  struct RadioAnalysis: Equatable, Sendable {
    var bursts: [PerfReport.Burst] = []
    var gapHistogram: [String: Int] = [:]
    var radioWakeups = 0
    var activeMs = 0.0
    var starters: [String: Int] = [:]
    var wakeupStarters: [String: Int] = [:]
  }

  static let streamStarter = "event stream"

  static func analyzeRadio(_ bitmap: PerfActivityBitmap, requests: [PerfRequestEntry], durationMs: Double) -> RadioAnalysis {
    let slotMs = PerfActivityBitmap.slotMs
    let gapSlots = Int(burstGapMs / slotMs)
    let lastSlot = min(bitmap.slotCount, Int(durationMs / slotMs) + 1)
    var runs: [(first: Int, last: Int)] = []
    var slot = 0
    while slot < lastSlot {
      guard bitmap.isActive(slot) else { slot += 1; continue }
      let first = slot
      var last = slot
      var probe = slot + 1
      while probe < lastSlot, probe - last <= gapSlots {
        if bitmap.isActive(probe) { last = probe }
        probe += 1
      }
      runs.append((first, last))
      slot = last + 1
    }
    let sorted = requests.sorted { $0.t < $1.t }
    var analysis = RadioAnalysis()
    var previousEnd: Double?
    for (index, run) in runs.enumerated() {
      let start = Double(run.first) * slotMs
      let end = Double(run.last + 1) * slotMs
      let gap = previousEnd.map { start - $0 }
      let wakeup = gap.map { $0 >= radioTailMs } ?? true
      let starter = burstStarter(in: sorted, fromMs: start, toMs: start + 2 * slotMs) ?? streamStarter
      analysis.bursts.append(PerfReport.Burst(t: start, durMs: end - start, gapBeforeMs: gap, radioWakeup: wakeup, starter: starter))
      analysis.starters[starter, default: 0] += 1
      if wakeup {
        analysis.radioWakeups += 1
        analysis.wakeupStarters[starter, default: 0] += 1
      }
      if let gap { analysis.gapHistogram[gapBucket(gap), default: 0] += 1 }
      let nextStart = index + 1 < runs.count ? Double(runs[index + 1].first) * slotMs : max(durationMs, end)
      analysis.activeMs += (end - start) + min(radioTailMs, max(0, nextStart - end))
      previousEnd = end
    }
    return analysis
  }

  private static func burstStarter(in sorted: [PerfRequestEntry], fromMs start: Double, toMs end: Double) -> String? {
    var low = 0
    var high = sorted.count
    while low < high {
      let mid = (low + high) / 2
      if sorted[mid].t < start - PerfActivityBitmap.slotMs { low = mid + 1 } else { high = mid }
    }
    var index = low
    while index < sorted.count, sorted[index].t < end {
      let entry = sorted[index]
      if entry.t >= start - PerfActivityBitmap.slotMs { return entry.method + " " + entry.route }
      index += 1
    }
    return nil
  }

  static func gapBucket(_ gapMs: Double) -> String {
    switch gapMs {
    case ..<3_000: "1-3s"
    case ..<7_000: "3-7s"
    case ..<15_000: "7-15s"
    case ..<30_000: "15-30s"
    case ..<60_000: "30-60s"
    default: "60s+"
    }
  }

  private static func routeList(_ routes: [String: PerfRouteStat], starters: [String: Int], wakeupStarters: [String: Int]) -> [PerfReport.Route] {
    routes.map { key, stat in
      PerfReport.Route(
        route: key, count: stat.fires.count, background: stat.fires.background, failures: stat.failures,
        retries: stat.retries, reqBytes: stat.reqBytes, respBytes: stat.respBytes,
        totalMs: rnd(stat.fires.spentMs), maxMs: rnd(stat.fires.maxSpentMs),
        meanIntervalMs: stat.fires.meanIntervalMs.map { rnd($0) }, minIntervalMs: stat.fires.minIntervalMs.map { rnd($0) },
        radioWakeupsStarted: wakeupStarters[key] ?? 0, burstsStarted: starters[key] ?? 0, statuses: stat.statuses
      )
    }.sorted { $0.count > $1.count }
  }

  private static func source(_ name: String, _ stat: PerfIntervalStat, minutes: Double) -> PerfReport.Source {
    PerfReport.Source(
      name: name, fires: stat.count, background: stat.background, perMinute: rnd(Double(stat.count) / minutes, 2),
      meanIntervalMs: stat.meanIntervalMs.map { rnd($0) }, minIntervalMs: stat.minIntervalMs.map { rnd($0) },
      maxIntervalMs: stat.maxIntervalMs.map { rnd($0) }, spentMs: rnd(stat.spentMs), maxSpentMs: rnd(stat.maxSpentMs)
    )
  }

  private static let thermalOrder = ["nominal", "fair", "serious", "critical"]

  private static func makeSummary(
    input: Input, durationMs: Double, minutes: Double, phases: Phases, radio: RadioAnalysis,
    routes: [PerfReport.Route], sources: [PerfReport.Source], backgroundTasks: [PerfReport.Source],
    redraw: [PerfReport.Redraw]
  ) -> PerfReport.Summary {
    let aggregate = input.data.aggregate
    let samples = aggregate.samples
    func rate(_ value: (PerfProcessSample) -> Double, background: Bool?) -> Double? {
      let chosen = samples.filter { background == nil || $0.background == background }
      let span = chosen.reduce(0) { $0 + $1.intervalMs }
      guard span > 0 else { return nil }
      return chosen.reduce(0) { $0 + value($1) } / span
    }
    let interrupt = samples.reduce(0) { $0 + $1.interruptWakeups }
    let idle = samples.reduce(0) { $0 + $1.idleWakeups }
    let timer = samples.reduce(0) { $0 + $1.timerWakeups }
    let wakeupsOf: (PerfProcessSample) -> Double = { Double($0.interruptWakeups + $0.timerWakeups) }
    let energies = samples.compactMap(\.energyNanojoules)
    let levels = samples.compactMap(\.batteryLevel)
    let thermal = samples.map(\.thermal).max { (thermalOrder.firstIndex(of: $0) ?? -1) < (thermalOrder.firstIndex(of: $1) ?? -1) }
    let requests = routes.reduce(0) { $0 + $1.count }
    let sse = aggregate.sse
    let screens = aggregate.screens.values
    let foregroundMinutes = max(phases.activeMs / 60_000, 1.0 / 60)
    let probe = aggregate.frameProbe
    return PerfReport.Summary(
      foregroundMs: rnd(phases.activeMs),
      backgroundMs: rnd(phases.backgroundMs),
      inactiveMs: rnd(phases.inactiveMs),
      lockedMs: rnd(phases.lockedMs),
      cpuSeconds: rnd(samples.reduce(0) { $0 + $1.cpuMs } / 1_000, 2),
      cpuPercentForeground: rate({ $0.cpuMs * 100 }, background: false).map { rnd($0, 1) },
      cpuPercentBackground: rate({ $0.cpuMs * 100 }, background: true).map { rnd($0, 1) },
      energyJoules: energies.isEmpty ? nil : rnd(energies.reduce(0, +) / 1e9, 2),
      peakFootprintMB: samples.map(\.footprintMB).max().map { rnd($0, 1) },
      wakeups: PerfReport.Wakeups(
        interrupt: interrupt, idle: idle, timer: timer,
        perMinute: rnd(rate(wakeupsOf, background: nil).map { $0 * 60_000 } ?? 0, 1),
        perMinuteForeground: rate(wakeupsOf, background: false).map { rnd($0 * 60_000, 1) },
        perMinuteBackground: rate(wakeupsOf, background: true).map { rnd($0 * 60_000, 1) }
      ),
      network: PerfReport.NetworkSummary(
        requests: requests,
        requestsPerMinute: rnd(Double(requests) / minutes, 2),
        backgroundRequests: routes.reduce(0) { $0 + $1.background },
        bytesUp: routes.reduce(0) { $0 + $1.reqBytes },
        bytesDown: routes.reduce(0) { $0 + $1.respBytes } + sse.bytes,
        bursts: radio.bursts.count,
        burstsPerMinute: rnd(Double(radio.bursts.count) / minutes, 2),
        radioWakeups: radio.radioWakeups,
        radioWakeupsPerMinute: rnd(Double(radio.radioWakeups) / minutes, 2),
        radioActiveSecondsEstimate: rnd(radio.activeMs / 1_000, 1),
        radioActiveFraction: rnd(min(1, radio.activeMs / durationMs), 3)
      ),
      sse: PerfReport.SSESummary(
        connectAttempts: sse.connectAttempts,
        reconnects: max(0, sse.connectAttempts - 1),
        linesPerMinute: rnd(Double(sse.lines) / minutes, 2),
        eventsPerMinute: rnd(Double(sse.events) / minutes, 2),
        heartbeatsPerMinute: rnd(Double(sse.heartbeats) / minutes, 2)
      ),
      main: PerfReport.MainSummary(
        stalls: aggregate.stallCount,
        stallMs: rnd(aggregate.stallMs),
        runLoopWakeupsPerMinute: rnd(Double(screens.reduce(0) { $0 + $1.runLoopWakeups }) / foregroundMinutes, 1),
        animatingSeconds: screens.reduce(0) { $0 + $1.animatingSeconds },
        idleAnimatingSeconds: screens.reduce(0) { $0 + $1.idleAnimatingSeconds },
        frameHitchesPerMinute: probe.seconds > 0 ? rnd(Double(probe.hitches) / (Double(probe.seconds) / 60), 2) : nil
      ),
      battery: PerfReport.Battery(
        start: levels.first, end: levels.last,
        delta: levels.count > 1 ? rnd(levels.last! - levels.first!, 3) : nil,
        charging: samples.contains { $0.batteryState == "charging" || $0.batteryState == "full" }
      ),
      thermalMax: thermal,
      lowPowerSeen: samples.contains(where: \.lowPower),
      energySuspects: suspects(
        aggregate: aggregate, minutes: minutes, radio: radio, routes: routes, sources: sources,
        backgroundTasks: backgroundTasks, redraw: redraw
      ),
      method: "activeSecondsEstimate puts suspects on one rough scale: network = radio wake-ups it started × 7 s tail + its request time; "
        + "stream = wake-ups it started × 7 s; animation = redraw ticks ÷ 60; timers = fires × 0.05 s + reducer time; "
        + "background tasks = time held; stalls = time the main thread was blocked. For ranking, not a power measurement."
    )
  }

  static func suspects(
    aggregate: PerfAggregate, minutes: Double, radio: RadioAnalysis, routes: [PerfReport.Route],
    sources: [PerfReport.Source], backgroundTasks: [PerfReport.Source], redraw: [PerfReport.Redraw]
  ) -> [PerfReport.Suspect] {
    let tail = radioTailMs / 1_000
    var list: [PerfReport.Suspect] = []
    for route in routes where route.count > 0 {
      let interval = route.meanIntervalMs.map { "every \(rnd($0 / 1_000, 1)) s" } ?? "once"
      list.append(.init(
        rank: 0, kind: "network", name: route.route,
        activeSecondsEstimate: rnd(Double(route.radioWakeupsStarted) * tail + route.totalMs / 1_000, 1),
        perMinute: rnd(Double(route.count) / minutes, 2),
        detail: "\(route.count) requests (\(route.background) in background), \(interval), started \(route.radioWakeupsStarted) radio wake-ups"
      ))
    }
    let streamWakeups = radio.wakeupStarters[streamStarter] ?? 0
    let sse = aggregate.sse
    if sse.lines > 0 || sse.connectAttempts > 0 {
      list.append(.init(
        rank: 0, kind: "stream", name: "/api/event",
        activeSecondsEstimate: rnd(Double(streamWakeups) * tail, 1),
        perMinute: rnd(Double(sse.lines) / minutes, 2),
        detail: "\(sse.heartbeats) heartbeats, \(sse.events) events, \(max(0, sse.connectAttempts - 1)) reconnects, started \(streamWakeups) radio wake-ups"
      ))
    }
    for entry in redraw where entry.ticks > 0 {
      let fps = entry.activeSeconds > 0 ? Double(entry.ticks) / Double(entry.activeSeconds) : 0
      list.append(.init(
        rank: 0, kind: "animation", name: entry.source,
        activeSecondsEstimate: rnd(Double(entry.ticks) / 60, 1),
        perMinute: rnd(Double(entry.ticks) / minutes, 1),
        detail: "\(entry.kind): active \(entry.activeSeconds) s, \(entry.idleActiveSeconds) s with nothing else happening, ~\(Int(fps.rounded())) fps, \(entry.backgroundTicks) ticks in background"
      ))
    }
    for source in sources where source.fires > 0 {
      list.append(.init(
        rank: 0, kind: "timer", name: source.name,
        activeSecondsEstimate: rnd(Double(source.fires) * timerWakeupSeconds + source.spentMs / 1_000, 1),
        perMinute: source.perMinute,
        detail: "\(source.fires) fires (\(source.background) in background)" + (source.meanIntervalMs.map { ", mean every \(rnd($0 / 1_000, 1)) s" } ?? "")
      ))
    }
    for task in backgroundTasks where task.fires > 0 {
      list.append(.init(
        rank: 0, kind: "backgroundTask", name: task.name,
        activeSecondsEstimate: rnd(task.spentMs / 1_000, 1), perMinute: task.perMinute,
        detail: "\(task.fires) assertions, longest \(rnd(task.maxSpentMs / 1_000, 1)) s"
      ))
    }
    if aggregate.stallMs > 0 {
      list.append(.init(
        rank: 0, kind: "mainThread", name: "stalls",
        activeSecondsEstimate: rnd(aggregate.stallMs / 1_000, 1),
        perMinute: rnd(Double(aggregate.stallCount) / minutes, 2),
        detail: "\(aggregate.stallCount) main-thread stalls over \(Int(stallThresholdMs)) ms"
      ))
    }
    let ranked = list.sorted {
      $0.activeSecondsEstimate != $1.activeSecondsEstimate ? $0.activeSecondsEstimate > $1.activeSecondsEstimate : ($0.perMinute ?? 0) > ($1.perMinute ?? 0)
    }
    return ranked.prefix(suspectCount).enumerated().map { index, suspect in
      var suspect = suspect
      suspect.rank = index + 1
      return suspect
    }
  }

  static func metricKit(_ payloads: [MetricKitPayload]) -> PerfReport.MetricKit {
    var daily: [PerfReport.MetricKitDay] = []
    var entries: [PerfReport.MetricKitEntry] = []
    for payload in payloads {
      let json = (try? JSONDecoder().decode(PerfJSON.self, from: Data(payload.jsonUTF8.utf8))) ?? .null
      entries.append(.init(
        id: payload.id.uuidString, kind: payload.kind.rawValue, receivedAt: payload.receivedAt,
        windowStart: payload.windowStart, windowEnd: payload.windowEnd, json: json
      ))
      guard payload.kind == .metric else { continue }
      let network = json["networkTransferMetrics"]
      let time = json["applicationTimeMetrics"]
      daily.append(.init(
        windowStart: payload.windowStart, windowEnd: payload.windowEnd, appVersion: payload.applicationVersion,
        cumulativeCPUTime: json["cpuMetrics"]?["cumulativeCPUTime"]?.string,
        cumulativeGPUTime: json["gpuMetrics"]?["cumulativeGPUTime"]?.string,
        cumulativeForegroundTime: time?["cumulativeForegroundTime"]?.string,
        cumulativeBackgroundTime: time?["cumulativeBackgroundTime"]?.string,
        cumulativeBackgroundAudioTime: time?["cumulativeBackgroundAudioTime"]?.string,
        cumulativeBackgroundLocationTime: time?["cumulativeBackgroundLocationTime"]?.string,
        wifiUpload: network?["cumulativeWifiUpload"]?.string,
        wifiDownload: network?["cumulativeWifiDownload"]?.string,
        cellularUpload: network?["cumulativeCellularUpload"]?.string,
        cellularDownload: network?["cumulativeCellularDownload"]?.string,
        averagePixelLuminance: json["displayMetrics"]?["averagePixelLuminance"],
        cellularConditions: json["cellularConditionMetrics"]
      ))
    }
    return PerfReport.MetricKit(daily: daily, payloads: entries)
  }

  static let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }()

  static func encode(_ report: PerfReport, maxBytes: Int = maxReportBytes) -> Data {
    var report = report
    var data = (try? encoder.encode(report)) ?? Data()
    while data.count > maxBytes, !report.network.requests.isEmpty {
      let keep = report.network.requests.count / 2
      report.network.requestsTruncatedForSize += report.network.requests.count - keep
      report.network.requests.removeLast(report.network.requests.count - keep)
      data = (try? encoder.encode(report)) ?? Data()
    }
    if data.count > maxBytes {
      report.metricKit.payloads = report.metricKit.payloads.map { var entry = $0; entry.json = .null; return entry }
      data = (try? encoder.encode(report)) ?? Data()
    }
    return data
  }

  static func rnd(_ value: Double, _ places: Int = 0) -> Double {
    let scale = pow(10, Double(places))
    return (value * scale).rounded() / scale
  }
}
