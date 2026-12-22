import Foundation

nonisolated struct UsageOutlook: Equatable, Sendable {
  enum Verdict: Equatable, Sendable {
    case pace(OMPUsageForecast.Pace.Advice)
    case measured(Double)
  }

  var verdict: Verdict
  var pressure: Double
  var accessibilityLabel: String

  init(verdict: Verdict, pressure: Double, accessibilityLabel: String) {
    self.verdict = verdict
    self.pressure = pressure
    self.accessibilityLabel = accessibilityLabel
  }

  init?(usage: OMPUsage, forecast: OMPUsageForecast?) {
    let open = usage.reports.map { report in
      OMPUsageReport(provider: report.provider, plan: report.plan, limits: report.limits.filter { ($0.usedFraction ?? 0) < 1 })
    }
    let usable = open.compactMap { UsagePaceHeadline.pick(report: $0, forecast: forecast) }
    let counted = usable.isEmpty ? usage.reports.compactMap { UsagePaceHeadline.pick(report: $0, forecast: forecast) } : usable
    if !counted.isEmpty {
      let paces = counted.map(\.pace)
      let projected = Self.mean(paces.map(\.projectedAtReset))
      let advice = Self.advice(for: paces, projected: projected)
      let names = Self.names(counted)
      let reason = switch advice {
      case .less: "\(names) \(counted.count == 1 ? "runs" : "together run") out before reset"
      case .more: "\(names) \(counted.count == 1 ? "has" : "together have") room to spare"
      case .onPace: "\(names) \(counted.count == 1 ? "lasts" : "together last") about until reset"
      }
      self.init(
        verdict: .pace(advice),
        pressure: projected,
        accessibilityLabel: "Overall: \(UsagePaceText.verdict(advice).lowercased()) — \(reason)"
      )
      return
    }
    let measured = usage.reports.flatMap { report in
      report.limits.compactMap { limit in limit.usedFraction.map { (report: report, limit: limit, used: min(max($0, 0), 1)) } }
    }
    guard let top = measured.max(by: { $0.used < $1.used }) else { return nil }
    let window = "\(DrawerUsageText.providerName(top.report.provider)) \(top.limit.label)"
    self.init(
      verdict: .measured(top.used),
      pressure: top.used,
      accessibilityLabel: "Overall: \(DrawerUsageText.percent(top.used)) of \(window) used — no forecast yet"
    )
  }

  var title: String {
    switch verdict {
    case let .pace(advice): UsagePaceText.verdict(advice)
    case let .measured(used): "\(DrawerUsageText.percent(used)) Used"
    }
  }

  var energy: Double { Self.energy(pressure: pressure) }

  static func energy(pressure: Double) -> Double {
    guard pressure.isFinite, pressure > 0.5 else { return 0 }
    return min(1, log(pressure / 0.5) / log(6))
  }

  private static func advice(for paces: [OMPUsageForecast.Pace], projected: Double) -> OMPUsageForecast.Pace.Advice {
    if paces.count == 1 { return paces[0].advice }
    let highs = paces.compactMap { pace in pace.range.flatMap { $0.count == 2 ? $0[1] : nil } }
    guard highs.count == paces.count else { return OMPUsageForecast.Pace.advice(for: projected) }
    if projected > 1 { return .less }
    return mean(highs) < 1 ? .more : .onPace
  }

  private static func mean(_ values: [Double]) -> Double {
    values.reduce(0, +) / Double(values.count)
  }

  private static func names(_ headlines: [UsagePaceHeadline]) -> String {
    headlines.map { DrawerUsageText.providerName($0.provider) }.formatted(.list(type: .and))
  }
}
