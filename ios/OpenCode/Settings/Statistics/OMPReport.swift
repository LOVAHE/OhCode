import Foundation

nonisolated enum OMPReportRange: String, CaseIterable, Codable, Identifiable, Sendable {
  case today
  case day = "24h"
  case week = "7d"
  case month = "30d"
  case quarter = "90d"
  case all

  var id: String { rawValue }

  var title: String {
    switch self {
    case .today: "Today"
    case .day: "24 Hours"
    case .week: "7 Days"
    case .month: "30 Days"
    case .quarter: "90 Days"
    case .all: "All Time"
    }
  }

  func start(before now: Date, calendar: Calendar) -> Date? {
    switch self {
    case .today: calendar.startOfDay(for: now)
    case .day: now.addingTimeInterval(-86_400)
    case .week: now.addingTimeInterval(-7 * 86_400)
    case .month: now.addingTimeInterval(-30 * 86_400)
    case .quarter: now.addingTimeInterval(-90 * 86_400)
    case .all: nil
    }
  }

  var isHourly: Bool { self == .today || self == .day }

  var longestBucket: TimeInterval { isHourly ? 3_600 : 86_400 }
}

nonisolated struct OMPReportSelection: Hashable, Sendable {
  static let allDevices = "all"

  var device = Self.allDevices
  var range = OMPReportRange.week
}

nonisolated enum OMPReportFetch: Equatable, Sendable {
  case updated(OMPReport, etag: String?)
  case notModified
  case unsupported
}

nonisolated protocol OMPReportTokens {
  var totalInputTokens: Int { get }
  var totalOutputTokens: Int { get }
  var totalCacheReadTokens: Int { get }
  var totalCacheWriteTokens: Int { get }
}

nonisolated extension OMPReportTokens {
  var totalTokens: Int {
    totalInputTokens + totalOutputTokens + totalCacheReadTokens + totalCacheWriteTokens
  }
}

nonisolated struct OMPReport: Codable, Equatable, Sendable {
  struct Device: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var platform: String
    var dataUntil: Double?
    var error: String?

    var dataDate: Date? { dataUntil.map(OMPReport.date) }
  }

  struct Overall: Codable, Equatable, Sendable, OMPReportTokens {
    var totalRequests: Int
    var errorRate: Double
    var totalInputTokens: Int
    var totalOutputTokens: Int
    var totalCacheReadTokens: Int
    var totalCacheWriteTokens: Int
    var cacheRate: Double
    var totalCost: Double
    var unpricedRequests: Int?
    var avgTokensPerSecond: Double?
  }

  struct Model: Codable, Equatable, Sendable, OMPReportTokens {
    var model: String
    var provider: String
    var totalRequests: Int
    var totalInputTokens: Int
    var totalOutputTokens: Int
    var totalCacheReadTokens: Int
    var totalCacheWriteTokens: Int
    var totalCost: Double
    var unpricedRequests: Int?
  }

  struct Folder: Codable, Equatable, Sendable {
    var folder: String
    var totalRequests: Int
    var totalCost: Double
  }

  struct AgentType: Codable, Equatable, Sendable, OMPReportTokens {
    var agentType: String
    var totalRequests: Int
    var totalInputTokens: Int
    var totalOutputTokens: Int
    var totalCacheReadTokens: Int
    var totalCacheWriteTokens: Int
    var totalCost: Double
  }

  struct Point: Codable, Equatable, Sendable {
    var timestamp: Double
    var tokens: Int
    var cost: Double

    var date: Date { OMPReport.date(timestamp) }
  }

  struct Provider: Codable, Equatable, Sendable {
    var provider: String
    var totalRequests: Int
    var totalTokens: Int
    var totalCost: Double
  }

  struct Tool: Codable, Equatable, Sendable {
    var tool: String
    var calls: Int
    var errors: Int
  }

  struct Activity: Codable, Equatable, Sendable {
    struct Day: Codable, Equatable, Sendable {
      var day: String
      var tokens: Int
    }

    var lifetimeTokens: Int
    var peakTokens: Int
    var currentStreak: Int
    var longestStreak: Int
    var longestTaskMs: Double
    var days: [Day]
  }

  var generatedAt: Double
  var devices: [Device]
  var overall: Overall
  var byModel: [Model]
  var byFolder: [Folder]
  var byAgentType: [AgentType]
  var timeSeries: [Point]
  var providers: [Provider]
  var tools: [Tool]
  var activity: Activity?

  var generatedDate: Date { Self.date(generatedAt) }

  private enum CodingKeys: String, CodingKey {
    case generatedAt, devices, overall, byModel, byFolder, byAgentType, timeSeries, providers, tools, activity
  }

  init(
    generatedAt: Double,
    devices: [Device] = [],
    overall: Overall,
    byModel: [Model] = [],
    byFolder: [Folder] = [],
    byAgentType: [AgentType] = [],
    timeSeries: [Point] = [],
    providers: [Provider] = [],
    tools: [Tool] = [],
    activity: Activity? = nil
  ) {
    self.generatedAt = generatedAt
    self.devices = devices
    self.overall = overall
    self.byModel = byModel
    self.byFolder = byFolder
    self.byAgentType = byAgentType
    self.timeSeries = timeSeries
    self.providers = providers
    self.tools = tools
    self.activity = activity
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    generatedAt = try container.decode(Double.self, forKey: .generatedAt)
    devices = try container.decodeIfPresent([Device].self, forKey: .devices) ?? []
    overall = try container.decode(Overall.self, forKey: .overall)
    byModel = try container.decodeIfPresent([Model].self, forKey: .byModel) ?? []
    byFolder = try container.decodeIfPresent([Folder].self, forKey: .byFolder) ?? []
    byAgentType = try container.decodeIfPresent([AgentType].self, forKey: .byAgentType) ?? []
    timeSeries = try container.decodeIfPresent([Point].self, forKey: .timeSeries) ?? []
    providers = try container.decodeIfPresent([Provider].self, forKey: .providers) ?? []
    tools = try container.decodeIfPresent([Tool].self, forKey: .tools) ?? []
    activity = try container.decodeIfPresent(Activity.self, forKey: .activity)
  }

  static func date(_ milliseconds: Double) -> Date {
    Date(timeIntervalSince1970: milliseconds / 1000)
  }
}
