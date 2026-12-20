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
    let tightest = usage.reports.compactMap { UsagePaceHeadline.pick(report: $0, forecast: forecast) }
    if let pressure = tightest.map(\.pace.projectedAtReset).max() {
      let over = tightest.filter { $0.pace.advice == .less }
      let advice: OMPUsageForecast.Pace.Advice
      let reason: String
      if !over.isEmpty {
        advice = .less
        reason = "\(Self.names(over)) \(over.count == 1 ? "runs" : "run") out before reset"
      } else if tightest.allSatisfy({ $0.pace.advice == .more }) {
        advice = .more
        reason = tightest.count == 1 ? "\(Self.names(tightest)) has room to spare" : "every subscription has room to spare"
      } else {
        advice = .onPace
        reason = "nothing runs out before reset"
      }
      self.init(
        verdict: .pace(advice),
        pressure: pressure,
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

  private static func names(_ headlines: [UsagePaceHeadline]) -> String {
    headlines.map { DrawerUsageText.providerName($0.provider) }.formatted(.list(type: .and))
  }
}
