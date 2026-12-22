import Foundation

nonisolated struct StatisticsRow: Equatable, Identifiable, Sendable {
  var id: String
  var title: String
  var subtitle: String?
  var value: String
  var detail: String?
  var provider: String?
}

nonisolated enum StatisticsList: String, CaseIterable, Identifiable, Sendable {
  case models = "Models"
  case providers = "Providers"
  case tools = "Tools"
  case projects = "Projects"
  case agents = "Agents"

  var id: String { rawValue }
  var title: String { rawValue }

  func rows(in report: OMPReport) -> [StatisticsRow] {
    switch self {
    case .models:
      report.byModel
        .sorted { ($0.totalCost, $0.totalRequests, $1.model) > ($1.totalCost, $1.totalRequests, $0.model) }
        .map { model in
          let isUnpriced = model.totalCost == 0 && (model.unpricedRequests ?? 0) > 0
          return StatisticsRow(
            id: "\(model.provider)/\(model.model)",
            title: model.model,
            subtitle: "\(StatisticsText.provider(model.provider)) · \(StatisticsText.requests(model.totalRequests))",
            value: isUnpriced ? "No Price" : StatisticsText.cost(model.totalCost),
            detail: StatisticsText.tokens(model.totalTokens),
            provider: model.provider
          )
        }
    case .providers:
      report.providers
        .sorted { ($0.totalCost, $0.totalRequests, $1.provider) > ($1.totalCost, $1.totalRequests, $0.provider) }
        .map { provider in
          StatisticsRow(
            id: provider.provider,
            title: StatisticsText.provider(provider.provider),
            subtitle: StatisticsText.requests(provider.totalRequests),
            value: StatisticsText.cost(provider.totalCost),
            detail: StatisticsText.tokens(provider.totalTokens),
            provider: provider.provider
          )
        }
    case .tools:
      report.tools
        .sorted { ($0.calls, $1.tool) > ($1.calls, $0.tool) }
        .map { tool in
          let errorRate = tool.calls > 0 ? Double(tool.errors) / Double(tool.calls) : 0
          return StatisticsRow(
            id: tool.tool,
            title: tool.tool,
            value: tool.calls == 1 ? "1 call" : "\(tool.calls.formatted()) calls",
            detail: "\(StatisticsText.percent(errorRate)) errors"
          )
        }
    case .projects:
      report.byFolder
        .sorted { ($0.totalCost, $0.totalRequests, $1.folder) > ($1.totalCost, $1.totalRequests, $0.folder) }
        .map { folder in
          StatisticsRow(
            id: folder.folder,
            title: StatisticsText.folderName(folder.folder),
            subtitle: folder.folder.isEmpty ? nil : folder.folder,
            value: StatisticsText.cost(folder.totalCost),
            detail: StatisticsText.requests(folder.totalRequests)
          )
        }
    case .agents:
      agentRows(in: report)
    }
  }

  private func agentRows(in report: OMPReport) -> [StatisticsRow] {
    let order = ["main", "subagent", "advisor"]
    let totalCost = report.byAgentType.reduce(0) { $0 + $1.totalCost }
    return report.byAgentType
      .sorted { (order.firstIndex(of: $0.agentType) ?? order.count) < (order.firstIndex(of: $1.agentType) ?? order.count) }
      .map { agent in
        StatisticsRow(
          id: agent.agentType,
          title: StatisticsText.agent(agent.agentType),
          subtitle: "\(StatisticsText.requests(agent.totalRequests)) · \(StatisticsText.tokens(agent.totalTokens))",
          value: StatisticsText.cost(agent.totalCost),
          detail: totalCost > 0 ? "\(StatisticsText.percent(agent.totalCost / totalCost)) of cost" : nil
        )
      }
  }
}

nonisolated struct StatisticsFigure: Equatable, Identifiable, Sendable {
  var title: String
  var value: String

  var id: String { title }

  static func details(of overall: OMPReport.Overall) -> [Self] {
    [
      Self(title: "Requests", value: overall.totalRequests.formatted()),
      Self(title: "Cache Hit Rate", value: StatisticsText.percent(overall.cacheRate)),
      Self(title: "Error Rate", value: StatisticsText.percent(overall.errorRate)),
      Self(title: "Average Speed", value: overall.avgTokensPerSecond.map(StatisticsText.speed) ?? "—"),
    ]
  }
}

nonisolated enum StatisticsText {
  static func deviceLabel(_ device: OMPReport.Device, among devices: [OMPReport.Device]) -> String {
    let platform: String? = switch device.platform {
    case "linux": "Linux"
    case "win32": "Windows"
    case "darwin": "Mac"
    default: nil
    }
    let isShared = devices.contains { $0.id != device.id && $0.platform == device.platform }
    if let platform, !isShared { return platform }
    return device.name.isEmpty ? platform ?? "Computer" : device.name
  }

  static func dataUntil(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let moment = UsageRunwayText.moment(date, now: now, calendar: calendar)
    let age = now.timeIntervalSince(date)
    guard age >= 60 else { return "Just now · \(moment)" }
    let ago = Duration.seconds(age).formatted(
      .units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1, fractionalPart: .hide)
    )
    return "\(ago) ago · \(moment)"
  }

  static func dataStatus(_ device: OMPReport.Device, now: Date) -> String {
    if device.error != nil { return "Couldn’t read this computer’s data" }
    return device.dataDate.map { dataUntil($0, now: now) } ?? "No data yet"
  }

  static func provider(_ id: String) -> String {
    DrawerUsageText.iconProvider(id) == nil ? ModelProviderGroup.title(for: id) : DrawerUsageText.providerName(id)
  }

  static func agent(_ type: String) -> String {
    switch type {
    case "main": "Main Agent"
    case "subagent": "Subagents"
    case "advisor": "Advisor"
    default: type.prefix(1).uppercased() + String(type.dropFirst())
    }
  }

  static func folderName(_ path: String) -> String {
    path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? (path.isEmpty ? "Unknown Folder" : path)
  }

  static func cost(_ cost: Double) -> String {
    if cost > 0, cost < 0.01 { return "<" + 0.01.formatted(.currency(code: "USD")) }
    return cost.formatted(.currency(code: "USD"))
  }

  static func compact(_ count: Int) -> String {
    count.formatted(.number.notation(.compactName))
  }

  static func tokens(_ count: Int) -> String {
    count == 1 ? "1 token" : "\(compact(count)) tokens"
  }

  static func requests(_ count: Int) -> String {
    count == 1 ? "1 request" : "\(count.formatted()) requests"
  }

  static func percent(_ fraction: Double) -> String {
    fraction.formatted(.percent.precision(.fractionLength(0...1)))
  }

  static func speed(_ tokensPerSecond: Double) -> String {
    "\(tokensPerSecond.formatted(.number.precision(.fractionLength(0...1)))) tokens/s"
  }

  static func unpriced(_ requests: Int?) -> String? {
    guard let requests, requests > 0 else { return nil }
    return requests == 1
      ? "1 request has no price and isn’t included in the cost."
      : "\(requests.formatted()) requests have no price and aren’t included in the cost."
  }

  static func footer(unpriced requests: Int?, updated: String) -> String {
    [unpriced(requests), updated].compactMap(\.self).joined(separator: "\n")
  }

  static func updated(_ date: Date, now: Date, isLoading: Bool, failed: Bool) -> String {
    if isLoading { return "Updating…" }
    let updated = "Updated \(UsageRunwayText.moment(date, now: now))"
    return failed ? "Couldn’t refresh statistics · \(updated)" : updated
  }
}

nonisolated enum StatisticsMeasure: String, CaseIterable, Identifiable, Sendable {
  case cost = "Cost"
  case tokens = "Tokens"

  var id: String { rawValue }
  var title: String { rawValue }

  func value(_ bar: StatisticsTimeline.Bar) -> Double {
    switch self {
    case .cost: bar.cost
    case .tokens: Double(bar.tokens)
    }
  }

  func text(_ bar: StatisticsTimeline.Bar) -> String {
    switch self {
    case .cost: StatisticsText.cost(bar.cost)
    case .tokens: StatisticsText.tokens(bar.tokens)
    }
  }

  func total(of overall: OMPReport.Overall) -> String {
    switch self {
    case .cost: StatisticsText.cost(overall.totalCost)
    case .tokens: StatisticsText.compactTokens(overall.totalTokens)
    }
  }

  func axisText(_ value: Double) -> String {
    switch self {
    case .cost: value.formatted(.currency(code: "USD").precision(.fractionLength(0...2)))
    case .tokens: value.formatted(.number.notation(.compactName))
    }
  }
}

nonisolated struct StatisticsTimeline: Equatable, Sendable {
  struct Bar: Equatable, Identifiable, Sendable {
    let start: Date
    let end: Date
    var cost: Double
    var tokens: Int

    var id: Date { start }
    var inset: TimeInterval { end.timeIntervalSince(start) * 0.12 }
  }

  static let barLimit = 100
  private static let groupings: [TimeInterval] = [
    3_600, 2 * 3_600, 3 * 3_600, 6 * 3_600, 12 * 3_600, 86_400, 7 * 86_400, 30 * 86_400, 90 * 86_400,
  ]

  let bars: [Bar]
  let domain: ClosedRange<Date>

  init?(report: OMPReport, range: OMPReportRange, calendar: Calendar = .current) {
    let points = report.timeSeries.sorted { $0.timestamp < $1.timestamp }
    guard let first = points.first?.date, let last = points.last?.date else { return nil }
    let gaps = zip(points.dropFirst(), points).map { ($0.timestamp - $1.timestamp) / 1000 }.filter { $0 > 0 }
    let bucket = min(gaps.min() ?? range.longestBucket, range.longestBucket)
    let span = last.timeIntervalSince(first) + bucket
    let limit = Double(Self.barLimit)
    let isGrouped = span / bucket > limit
    let grouping = Self.groupings.first { $0 >= bucket && span / $0 < limit } ?? span
    let width = isGrouped ? grouping : bucket
    let origin = calendar.startOfDay(for: first)

    var bars: [Bar] = []
    for point in points {
      let offset = (point.date.timeIntervalSince(origin) / width).rounded(.down) * width
      let start = isGrouped ? origin.addingTimeInterval(offset) : point.date
      if let index = bars.indices.last, bars[index].start == start {
        bars[index].cost += point.cost
        bars[index].tokens += point.tokens
      } else {
        bars.append(Bar(start: start, end: start.addingTimeInterval(width), cost: point.cost, tokens: point.tokens))
      }
    }
    let firstStart = bars.first?.start ?? first
    let lastEnd = bars.last?.end ?? last
    let now = report.generatedDate
    let lower = range.span.map { now.addingTimeInterval(-$0) } ?? firstStart
    self.bars = bars
    domain = min(lower, firstStart)...max(now, lastEnd)
  }
}
