import Foundation

nonisolated struct PerfReport: Codable, Equatable, Sendable {
  struct App: Codable, Equatable, Sendable {
    var version: String
    var build: String
    var commit: String?
    var distribution: String
  }

  struct Device: Codable, Equatable, Sendable {
    var model: String
    var system: String
  }

  struct Options: Codable, Equatable, Sendable {
    var frameProbe: Bool
  }

  var schema = 1
  var id: String
  var app: App
  var device: Device
  var startedAt: Date
  var endedAt: Date
  var durationMs: Double
  var endReason: String
  var options: Options
  var summary: Summary
  var network: Network
  var sse: SSE
  var scheduling: Scheduling
  var mainThread: MainThread
  var reducer: Reducer
  var process: Process
  var lifecycle: Lifecycle
  var timeline: [PerfMinute]
  var metricKit: MetricKit
  var overhead: Overhead

  struct Summary: Codable, Equatable, Sendable {
    var foregroundMs: Double
    var backgroundMs: Double
    var inactiveMs: Double
    var lockedMs: Double
    var cpuSeconds: Double
    var cpuPercentForeground: Double?
    var cpuPercentBackground: Double?
    var energyJoules: Double?
    var peakFootprintMB: Double?
    var wakeups: Wakeups
    var network: NetworkSummary
    var sse: SSESummary
    var main: MainSummary
    var battery: Battery
    var thermalMax: String?
    var lowPowerSeen: Bool
    var energySuspects: [Suspect]
    var method: String
  }

  struct Wakeups: Codable, Equatable, Sendable {
    var interrupt: Int
    var idle: Int
    var timer: Int
    var perMinute: Double
    var perMinuteForeground: Double?
    var perMinuteBackground: Double?
  }

  struct NetworkSummary: Codable, Equatable, Sendable {
    var requests: Int
    var requestsPerMinute: Double
    var backgroundRequests: Int
    var bytesUp: Int
    var bytesDown: Int
    var bursts: Int
    var burstsPerMinute: Double
    var radioWakeups: Int
    var radioWakeupsPerMinute: Double
    var radioActiveSecondsEstimate: Double
    var radioActiveFraction: Double
  }

  struct SSESummary: Codable, Equatable, Sendable {
    var connectAttempts: Int
    var reconnects: Int
    var linesPerMinute: Double
    var eventsPerMinute: Double
    var heartbeatsPerMinute: Double
  }

  struct MainSummary: Codable, Equatable, Sendable {
    var stalls: Int
    var stallMs: Double
    var runLoopWakeupsPerMinute: Double
    var animatingSeconds: Int
    var idleAnimatingSeconds: Int
    var frameHitchesPerMinute: Double?
  }

  struct Battery: Codable, Equatable, Sendable {
    var start: Double?
    var end: Double?
    var delta: Double?
    var charging: Bool
  }

  struct Suspect: Codable, Equatable, Sendable {
    var rank: Int
    var kind: String
    var name: String
    var activeSecondsEstimate: Double
    var perMinute: Double?
    var detail: String
  }

  struct Network: Codable, Equatable, Sendable {
    var routes: [Route]
    var requests: [PerfRequestEntry]
    var requestsDropped: Int
    var requestsTruncatedForSize: Int
    var radio: Radio
  }

  struct Route: Codable, Equatable, Sendable {
    var route: String
    var count: Int
    var background: Int
    var failures: Int
    var retries: Int
    var reqBytes: Int
    var respBytes: Int
    var totalMs: Double
    var maxMs: Double
    var meanIntervalMs: Double?
    var minIntervalMs: Double?
    var radioWakeupsStarted: Int
    var burstsStarted: Int
    var statuses: [String: Int]
  }

  struct Radio: Codable, Equatable, Sendable {
    var slotMs: Double
    var burstGapMs: Double
    var tailMs: Double
    var bursts: [Burst]
    var burstsOmitted: Int
    var gapHistogram: [String: Int]
  }

  struct Burst: Codable, Equatable, Sendable {
    var t: Double
    var durMs: Double
    var gapBeforeMs: Double?
    var radioWakeup: Bool
    var starter: String
  }

  struct SSE: Codable, Equatable, Sendable {
    var connectAttempts: Int
    var connected: Int
    var endReasons: [String: Int]
    var connectedMs: Double
    var longestConnectedMs: Double
    var reconnectDelayMeanMs: Double?
    var reconnectDelayMaxMs: Double?
    var lines: Int
    var events: Int
    var heartbeats: Int
    var bytes: Int
    var types: [String: Int]
    var log: [PerfSSEEvent]
  }

  struct Scheduling: Codable, Equatable, Sendable {
    var sources: [Source]
    var recurringActions: [Source]
    var backgroundTasks: [Source]
    var rules: [String: [String]]
  }

  struct Source: Codable, Equatable, Sendable {
    var name: String
    var fires: Int
    var background: Int
    var perMinute: Double
    var meanIntervalMs: Double?
    var minIntervalMs: Double?
    var maxIntervalMs: Double?
    var spentMs: Double
    var maxSpentMs: Double
  }

  struct MainThread: Codable, Equatable, Sendable {
    var stallThresholdMs: Double
    var stallCount: Int
    var stallMs: Double
    var stallBuckets: [String: Int]
    var stalls: [PerfStall]
    var screens: [String: PerfScreenStat]
    var redraw: [Redraw]
    var frameProbe: PerfFrameProbeStat?
  }

  struct Redraw: Codable, Equatable, Sendable {
    var source: String
    var kind: String
    var ticks: Int
    var activeSeconds: Int
    var idleActiveSeconds: Int
    var backgroundTicks: Int
    var maxPerSecond: Int
    var hitches: Int
    var screens: [String: Int]
  }

  struct Reducer: Codable, Equatable, Sendable {
    var actions: [Action]
    var totalMs: Double
  }

  struct Action: Codable, Equatable, Sendable {
    var name: String
    var count: Int
    var totalMs: Double
    var maxMs: Double
    var meanMs: Double
    var meanIntervalMs: Double?
  }

  struct Process: Codable, Equatable, Sendable {
    var sampleIntervalMs: Double
    var samples: [PerfProcessSample]
  }

  struct Lifecycle: Codable, Equatable, Sendable {
    var phases: [PerfPhaseEvent]
  }

  struct MetricKit: Codable, Equatable, Sendable {
    var daily: [MetricKitDay]
    var payloads: [MetricKitEntry]
  }

  struct MetricKitDay: Codable, Equatable, Sendable {
    var windowStart: Date
    var windowEnd: Date
    var appVersion: String?
    var cumulativeCPUTime: String?
    var cumulativeGPUTime: String?
    var cumulativeForegroundTime: String?
    var cumulativeBackgroundTime: String?
    var cumulativeBackgroundAudioTime: String?
    var cumulativeBackgroundLocationTime: String?
    var wifiUpload: String?
    var wifiDownload: String?
    var cellularUpload: String?
    var cellularDownload: String?
    var averagePixelLuminance: PerfJSON?
    var cellularConditions: PerfJSON?
  }

  struct MetricKitEntry: Codable, Equatable, Sendable {
    var id: String
    var kind: String
    var receivedAt: Date
    var windowStart: Date
    var windowEnd: Date
    var json: PerfJSON
  }

  struct Overhead: Codable, Equatable, Sendable {
    var reducerHookMs: Double
    var samplerMs: Double
    var persistMs: Double
    var persistBytes: Int
  }
}

nonisolated indirect enum PerfJSON: Codable, Equatable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([PerfJSON])
  case object([String: PerfJSON])

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() { self = .null }
    else if let value = try? container.decode(Bool.self) { self = .bool(value) }
    else if let value = try? container.decode(Double.self) { self = .number(value) }
    else if let value = try? container.decode(String.self) { self = .string(value) }
    else if let value = try? container.decode([PerfJSON].self) { self = .array(value) }
    else { self = .object(try container.decode([String: PerfJSON].self)) }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case let .bool(value): try container.encode(value)
    case let .number(value): try container.encode(value)
    case let .string(value): try container.encode(value)
    case let .array(value): try container.encode(value)
    case let .object(value): try container.encode(value)
    }
  }

  subscript(key: String) -> PerfJSON? {
    if case let .object(object) = self { return object[key] }
    return nil
  }

  var string: String? {
    switch self {
    case let .string(value): value
    case let .number(value): String(value)
    default: nil
    }
  }
}
