import Foundation

nonisolated struct PerfIntervalStat: Codable, Equatable, Sendable {
  var count = 0
  var background = 0
  var firstMs: Double?
  var lastMs: Double?
  var minIntervalMs: Double?
  var maxIntervalMs: Double?
  var spentMs = 0.0
  var maxSpentMs = 0.0

  mutating func fire(at ms: Double, spentMs spent: Double = 0, background inBackground: Bool = false) {
    if let lastMs {
      let interval = max(0, ms - lastMs)
      minIntervalMs = min(minIntervalMs ?? interval, interval)
      maxIntervalMs = max(maxIntervalMs ?? interval, interval)
    }
    if firstMs == nil { firstMs = ms }
    lastMs = max(lastMs ?? ms, ms)
    count += 1
    if inBackground { background += 1 }
    spentMs += spent
    maxSpentMs = max(maxSpentMs, spent)
  }

  var meanIntervalMs: Double? {
    guard count > 1, let firstMs, let lastMs else { return nil }
    return (lastMs - firstMs) / Double(count - 1)
  }
}

nonisolated struct PerfRequestEntry: Codable, Equatable, Sendable {
  var t: Double
  var durMs: Double
  var method: String
  var route: String
  var query: String?
  var status: Int?
  var reqBytes: Int
  var respBytes: Int
  var retry: Int
  var bg: Bool
  var error: String?
}

nonisolated struct PerfRouteStat: Codable, Equatable, Sendable {
  var fires = PerfIntervalStat()
  var failures = 0
  var retries = 0
  var reqBytes = 0
  var respBytes = 0
  var statuses: [String: Int] = [:]
}

nonisolated struct PerfMinute: Codable, Equatable, Sendable {
  var requests = 0
  var reqBytes = 0
  var respBytes = 0
  var sseLines = 0
  var sseEvents = 0
  var sseBytes = 0
  var actions = 0
  var reducerMs = 0.0
  var runLoopWakeups = 0
  var mainBusyMs = 0.0
  var stalls = 0
  var redrawTicks = 0
  var frames = 0
  var hitches = 0
  var scheduleFires = 0
}

nonisolated struct PerfSSEEvent: Codable, Equatable, Sendable {
  var t: Double
  var kind: String
  var detail: String?
}

nonisolated struct PerfSSEState: Codable, Equatable, Sendable {
  var connectAttempts = 0
  var connected = 0
  var endReasons: [String: Int] = [:]
  var log: [PerfSSEEvent] = []
  var connectedMs = 0.0
  var longestConnectedMs = 0.0
  var lines = 0
  var heartbeats = 0
  var events = 0
  var bytes = 0
  var types: [String: Int] = [:]
  var lastEndMs: Double?
  var reconnectDelay = PerfIntervalStat()
}

nonisolated struct PerfStall: Codable, Equatable, Sendable {
  var t: Double
  var durMs: Double
  var screen: String
  var actions: [String]
  var background: Bool
}

nonisolated struct PerfRedrawStat: Codable, Equatable, Sendable {
  var kind: String
  var ticks = 0
  var activeSeconds = 0
  var idleActiveSeconds = 0
  var backgroundTicks = 0
  var maxPerSecond = 0
  var hitches = 0
  var screens: [String: Int] = [:]
}

nonisolated struct PerfScreenStat: Codable, Equatable, Sendable {
  var seconds = 0
  var runLoopWakeups = 0
  var mainBusyMs = 0.0
  var animatingSeconds = 0
  var idleAnimatingSeconds = 0
  var stalls = 0
}

nonisolated struct PerfProcessSample: Codable, Equatable, Sendable {
  var t: Double
  var intervalMs: Double
  var cpuMs: Double
  var cpuPercent: Double
  var footprintMB: Double
  var residentMB: Double
  var interruptWakeups: Int
  var idleWakeups: Int
  var timerWakeups: Int
  var energyNanojoules: Double?
  var gpuMs: Double?
  var thermal: String
  var lowPower: Bool
  var batteryLevel: Double?
  var batteryState: String
  var background: Bool
}

nonisolated struct PerfPhaseEvent: Codable, Equatable, Sendable {
  var t: Double
  var phase: String
}

nonisolated struct PerfFrameProbeStat: Codable, Equatable, Sendable {
  var frames = 0
  var hitches = 0
  var maxFrameMs = 0.0
  var seconds = 0
}

nonisolated struct PerfSecond: Sendable {
  var atMs: Double
  var screen: String
  var background: Bool
  var runLoopWakeups: Int
  var mainBusyMs: Double
  var actions: Int
  var redraw: [(source: String, kind: String, ticks: Int, hitches: Int)]
  var probeFrames: Int
  var probeHitches: Int
  var probeMaxFrameMs: Double
}

nonisolated struct PerfAggregate: Codable, Equatable, Sendable {
  static let maxRoutes = 400
  static let maxActions = 1_500
  static let maxSSETypes = 200
  static let maxMinutes = 180
  static let maxStalls = 300
  static let maxSSELog = 400
  static let maxPhases = 400
  static let maxSamples = 800
  static let maxSources = 200
  static let animatingWakeupsPerSecond = 30
  static let otherKey = "(other)"

  var routes: [String: PerfRouteStat] = [:]
  var actions: [String: PerfIntervalStat] = [:]
  var recentActions: [String] = []
  var schedule: [String: PerfIntervalStat] = [:]
  var sse = PerfSSEState()
  var minutes: [PerfMinute] = []
  var radio = PerfActivityBitmap()
  var stalls: [PerfStall] = []
  var stallCount = 0
  var stallMs = 0.0
  var stallBuckets: [String: Int] = [:]
  var redraw: [String: PerfRedrawStat] = [:]
  var screens: [String: PerfScreenStat] = [:]
  var samples: [PerfProcessSample] = []
  var phases: [PerfPhaseEvent] = []
  var backgroundTasks: [String: PerfIntervalStat] = [:]
  var frameProbe = PerfFrameProbeStat()
  var reducerHookMs = 0.0
  var samplerMs = 0.0
  var persistMs = 0.0
  var persistBytes = 0
  var lastEventMs = 0.0

  mutating func record(request entry: PerfRequestEntry) {
    let key = Self.bounded(routes, key: entry.method + " " + entry.route, limit: Self.maxRoutes)
    var stat = routes[key] ?? PerfRouteStat()
    stat.fires.fire(at: entry.t, spentMs: entry.durMs, background: entry.bg)
    if entry.error != nil || (entry.status.map { !(200..<300).contains($0) } ?? true) { stat.failures += 1 }
    stat.retries += entry.retry
    stat.reqBytes += entry.reqBytes
    stat.respBytes += entry.respBytes
    stat.statuses[entry.status.map(String.init) ?? (entry.error ?? "none"), default: 0] += 1
    routes[key] = stat
    radio.mark(fromMs: entry.t, toMs: entry.t + entry.durMs)
    let end = entry.t + entry.durMs
    touch(end)
    minute(at: end) {
      $0.requests += 1
      $0.reqBytes += entry.reqBytes
      $0.respBytes += entry.respBytes
    }
  }

  mutating func sseConnecting(at ms: Double) {
    sse.connectAttempts += 1
    if let lastEndMs = sse.lastEndMs {
      sse.reconnectDelay.fire(at: ms, spentMs: max(0, ms - lastEndMs))
      sse.lastEndMs = nil
    }
    logSSE(PerfSSEEvent(t: ms, kind: "connecting"))
    radio.mark(fromMs: ms, toMs: ms)
    touch(ms)
  }

  mutating func sseConnected(at ms: Double, status: Int) {
    sse.connected += 1
    logSSE(PerfSSEEvent(t: ms, kind: "connected", detail: String(status)))
    touch(ms)
  }

  mutating func sseLine(at ms: Double, bytes: Int, type: String?) {
    sse.lines += 1
    sse.bytes += bytes
    if let type {
      sse.events += 1
      sse.types[Self.bounded(sse.types, key: type, limit: Self.maxSSETypes), default: 0] += 1
    } else {
      sse.heartbeats += 1
    }
    radio.mark(fromMs: ms, toMs: ms)
    touch(ms)
    minute(at: ms) {
      $0.sseLines += 1
      $0.sseBytes += bytes
      if type != nil { $0.sseEvents += 1 }
    }
  }

  mutating func sseEnded(at ms: Double, connectedMs: Double?, reason: String) {
    sse.endReasons[reason, default: 0] += 1
    if let connectedMs {
      sse.connectedMs += connectedMs
      sse.longestConnectedMs = max(sse.longestConnectedMs, connectedMs)
    }
    sse.lastEndMs = ms
    logSSE(PerfSSEEvent(t: ms, kind: "ended", detail: reason))
    touch(ms)
  }

  private mutating func logSSE(_ event: PerfSSEEvent) {
    if sse.log.count >= Self.maxSSELog { sse.log.removeFirst(sse.log.count - Self.maxSSELog + 1) }
    sse.log.append(event)
  }

  mutating func record(action name: String, at ms: Double, durationMs: Double, background: Bool) {
    let key = Self.bounded(actions, key: name, limit: Self.maxActions)
    actions[key, default: PerfIntervalStat()].fire(at: ms, spentMs: durationMs, background: background)
    if recentActions.count >= 5 { recentActions.removeFirst(recentActions.count - 4) }
    recentActions.append(name)
    if let source = PerfScheduleSources.source(forAction: name) {
      fire(source: source, at: ms, spentMs: durationMs, background: background)
    }
    touch(ms)
    minute(at: ms) {
      $0.actions += 1
      $0.reducerMs += durationMs
    }
  }

  mutating func fire(source: String, at ms: Double, spentMs: Double = 0, background: Bool) {
    let key = Self.bounded(schedule, key: source, limit: Self.maxSources)
    schedule[key, default: PerfIntervalStat()].fire(at: ms, spentMs: spentMs, background: background)
    minute(at: ms) { $0.scheduleFires += 1 }
  }

  mutating func record(backgroundTask name: String, endedAt ms: Double, durationMs: Double, background: Bool) {
    let key = Self.bounded(backgroundTasks, key: name, limit: Self.maxSources)
    backgroundTasks[key, default: PerfIntervalStat()].fire(at: ms - durationMs, spentMs: durationMs, background: background)
    touch(ms)
  }

  mutating func record(stallAt ms: Double, durationMs: Double, screen: String, background: Bool) {
    stallCount += 1
    stallMs += durationMs
    let bucket = durationMs >= 1_000 ? "1000+" : durationMs >= 500 ? "500-1000" : durationMs >= 250 ? "250-500" : "100-250"
    stallBuckets[bucket, default: 0] += 1
    if stalls.count >= Self.maxStalls { stalls.removeFirst(stalls.count - Self.maxStalls + 1) }
    stalls.append(PerfStall(t: ms, durMs: durationMs, screen: screen, actions: recentActions, background: background))
    screens[screen, default: PerfScreenStat()].stalls += 1
    touch(ms)
    minute(at: ms) { $0.stalls += 1 }
  }

  mutating func record(second: PerfSecond) {
    let screenKey = Self.bounded(screens, key: second.screen, limit: Self.maxSources)
    var screen = screens[screenKey] ?? PerfScreenStat()
    screen.seconds += 1
    screen.runLoopWakeups += second.runLoopWakeups
    screen.mainBusyMs += second.mainBusyMs
    let redrawTicks = second.redraw.reduce(0) { $0 + $1.ticks }
    let animating = second.runLoopWakeups >= Self.animatingWakeupsPerSecond || redrawTicks >= Self.animatingWakeupsPerSecond
    if animating {
      screen.animatingSeconds += 1
      if second.actions == 0 { screen.idleAnimatingSeconds += 1 }
    }
    screens[screenKey] = screen
    var hitches = 0
    for entry in second.redraw {
      let key = Self.bounded(redraw, key: entry.source, limit: Self.maxSources)
      var stat = redraw[key] ?? PerfRedrawStat(kind: entry.kind)
      stat.ticks += entry.ticks
      stat.hitches += entry.hitches
      if entry.ticks > 0 {
        stat.activeSeconds += 1
        if second.actions == 0 { stat.idleActiveSeconds += 1 }
        if second.background { stat.backgroundTicks += entry.ticks }
        stat.maxPerSecond = max(stat.maxPerSecond, entry.ticks)
        let screenKey = Self.bounded(stat.screens, key: second.screen, limit: 12)
        stat.screens[screenKey, default: 0] += 1
      }
      hitches += entry.hitches
      redraw[key] = stat
    }
    if second.probeFrames > 0 {
      frameProbe.frames += second.probeFrames
      frameProbe.hitches += second.probeHitches
      frameProbe.maxFrameMs = max(frameProbe.maxFrameMs, second.probeMaxFrameMs)
      frameProbe.seconds += 1
    }
    touch(second.atMs)
    minute(at: second.atMs) {
      $0.runLoopWakeups += second.runLoopWakeups
      $0.mainBusyMs += second.mainBusyMs
      $0.redrawTicks += redrawTicks
      $0.frames += second.probeFrames
      $0.hitches += second.probeFrames > 0 ? second.probeHitches : hitches
    }
  }

  mutating func record(sample: PerfProcessSample) {
    if samples.count >= Self.maxSamples { samples.removeFirst(samples.count - Self.maxSamples + 1) }
    samples.append(sample)
    touch(sample.t)
  }

  mutating func record(phase: String, at ms: Double) {
    if phases.count >= Self.maxPhases { phases.removeFirst(phases.count - Self.maxPhases + 1) }
    phases.append(PerfPhaseEvent(t: ms, phase: phase))
    touch(ms)
  }

  private mutating func touch(_ ms: Double) {
    lastEventMs = max(lastEventMs, ms)
  }

  private mutating func minute(at ms: Double, _ update: (inout PerfMinute) -> Void) {
    let index = max(0, Int(ms / 60_000))
    guard index < Self.maxMinutes else { return }
    if minutes.count <= index { minutes.append(contentsOf: repeatElement(PerfMinute(), count: index + 1 - minutes.count)) }
    update(&minutes[index])
  }

  static func bounded<Value>(_ dictionary: [String: Value], key: String, limit: Int) -> String {
    dictionary[key] != nil || dictionary.count < limit ? key : otherKey
  }
}

nonisolated struct PerfActivityBitmap: Codable, Equatable, Sendable {
  static let slotMs = 100.0
  static let maxSlots = 72_000

  var words: [UInt64] = []

  mutating func mark(fromMs start: Double, toMs end: Double) {
    let first = max(0, Int(start / Self.slotMs))
    let last = min(Self.maxSlots - 1, max(first, Int(end / Self.slotMs)))
    guard first <= last else { return }
    let neededWords = last / 64 + 1
    if words.count < neededWords { words.append(contentsOf: repeatElement(0, count: neededWords - words.count)) }
    for slot in first...last {
      words[slot / 64] |= 1 << UInt64(slot % 64)
    }
  }

  func isActive(_ slot: Int) -> Bool {
    let word = slot / 64
    guard slot >= 0, word < words.count else { return false }
    return words[word] & (1 << UInt64(slot % 64)) != 0
  }

  var slotCount: Int { words.count * 64 }
}

nonisolated struct PerfRecordingData: Codable, Equatable, Sendable {
  static let maxRequests = 20_000

  var aggregate = PerfAggregate()
  var requests: [PerfRequestEntry] = []
  var requestsDropped = 0

  mutating func add(request entry: PerfRequestEntry) {
    aggregate.record(request: entry)
    if requests.count < Self.maxRequests {
      requests.append(entry)
    } else {
      requestsDropped += 1
    }
  }
}
