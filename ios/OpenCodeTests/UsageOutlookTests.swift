import Foundation
import Testing
@testable import OpenCode

struct UsageOutlookTests {
  private static let usageJSON = """
  {"generatedAt":1800000000000,"reports":[
    {"provider":"anthropic","plan":"Max","limits":[
      {"id":"anthropic:5h","label":"5 Hour","window":null,"usedFraction":0.2,"resetsAt":1800010000000,"status":"ok"},
      {"id":"anthropic:7d","label":"7 Day","window":null,"usedFraction":0.5,"resetsAt":1800500000000,"status":"ok"}]},
    {"provider":"google-ai-ultra","plan":null,"limits":[
      {"id":"google:day","label":"Daily","window":null,"usedFraction":0.4,"resetsAt":1800010000000,"status":"ok"}]},
    {"provider":"openai-codex","plan":null,"limits":[
      {"id":"codex:week","label":"Weekly","window":null,"usedFraction":0.63,"resetsAt":1800010000000,"status":"ok"}]}]}
  """

  private static func usage(geminiUsed: Double = 0.4) throws -> OMPUsage {
    let json = usageJSON.replacingOccurrences(of: "\"usedFraction\":0.4,", with: "\"usedFraction\":\(geminiUsed),")
    return try JSONDecoder().decode(OMPUsage.self, from: Data(json.utf8))
  }

  private static func window(
    _ id: String, projected: Double, range: [Double]? = nil, advice: OMPUsageForecast.Pace.Advice? = nil
  ) -> OMPUsageForecast.Window {
    OMPUsageForecast.Window(
      limitId: id,
      resetsAt: 1_800_010_000_000,
      forecast: OMPUsageForecast.Projection(points: [], pace: OMPUsageForecast.Pace(projectedAtReset: projected, range: range, advice: advice))
    )
  }

  private static func forecast(_ providers: [(String, [OMPUsageForecast.Window])]) -> OMPUsageForecast {
    OMPUsageForecast(generatedAt: 0, providers: providers.map { .init(provider: $0.0, label: nil, windows: $0.1) })
  }

  @Test
  func aUsedUpSubscriptionLeavesTheVerdictToTheRest() throws {
    let forecast = Self.forecast([
      ("anthropic", [
        Self.window("anthropic:5h", projected: 0.21, range: [0.11, 0.32]),
        Self.window("anthropic:7d", projected: 0.43, range: [0.2, 0.65]),
      ]),
      ("google-ai-ultra", [Self.window("google:day", projected: 3.43, range: [2.35, 4.51], advice: .less)]),
      ("openai-codex", [Self.window("codex:week", projected: 0.86, range: [0.64, 1.08], advice: .onPace)]),
    ])
    let outlook = try #require(UsageOutlook(usage: Self.usage(geminiUsed: 1), forecast: forecast))
    #expect(outlook.title == "Use More")
    #expect(abs(outlook.pressure - 0.645) < 1e-9)
    #expect(outlook.accessibilityLabel == "Overall: use more — Claude and Codex together have room to spare")

    let counted = try #require(UsageOutlook(usage: Self.usage(geminiUsed: 0.9), forecast: forecast))
    #expect(counted.verdict == .pace(.less), "Not used up yet, it still counts")
  }

  @Test
  func onlyUsedUpSubscriptionsMeanUseLess() throws {
    let outlook = try #require(UsageOutlook(usage: Self.usage(geminiUsed: 1), forecast: Self.forecast([
      ("google-ai-ultra", [Self.window("google:day", projected: 3.03, range: [2, 4], advice: .less)]),
    ])))
    #expect(outlook.verdict == .pace(.less))
    #expect(outlook.accessibilityLabel == "Overall: use less — Gemini runs out before reset")
  }

  @Test
  func subscriptionsAreWeighedTogether() throws {
    func title(_ claude: (Double, [Double]), _ codex: (Double, [Double])) throws -> String {
      try #require(UsageOutlook(usage: Self.usage(), forecast: Self.forecast([
        ("anthropic", [Self.window("anthropic:7d", projected: claude.0, range: claude.1)]),
        ("openai-codex", [Self.window("codex:week", projected: codex.0, range: codex.1)]),
      ]))).title
    }
    #expect(try title((1.2, [1.1, 1.3]), (0.4, [0.3, 0.5])) == "Use More")
    #expect(try title((1.2, [1.1, 1.3]), (0.9, [0.8, 1.0])) == "Use Less")
    #expect(try title((1.0, [0.8, 1.3]), (0.8, [0.6, 1.0])) == "On Pace")
  }

  @Test
  func withoutPaceItShowsTheHighestMeasuredUse() throws {
    let outlook = try #require(UsageOutlook(usage: Self.usage(), forecast: nil))

    #expect(outlook.verdict == .measured(0.63))
    #expect(outlook.title == "\(DrawerUsageText.percent(0.63)) Used")
    #expect(outlook.accessibilityLabel.hasPrefix("Overall: "))
    #expect(outlook.accessibilityLabel.hasSuffix(" of Codex Weekly used — no forecast yet"))
    #expect(UsageOutlook(usage: OMPUsage(generatedAt: 0, reports: []), forecast: nil) == nil)
  }

  @Test
  @MainActor
  func rippleResumesUntilUsageRefreshes() {
    let clock = UsageRippleClock()
    let first = Date(timeIntervalSince1970: 100)
    let second = first.addingTimeInterval(60)
    #expect(clock.time(at: 10, refreshedAt: first) == 0)
    #expect(clock.time(at: 12, refreshedAt: first) == 2)
    clock.pause()
    #expect(clock.time(at: 50, refreshedAt: first) == 2)
    #expect(clock.time(at: 55, refreshedAt: first) == 7)
    #expect(clock.time(at: 70, refreshedAt: second) == 0)
    #expect(clock.time(at: 71, refreshedAt: second) == 1)
    clock.pause()
    #expect(clock.time(at: 90, refreshedAt: second.addingTimeInterval(20)) == 0)
  }

  @Test
  func energyGrowsWithPressureAndIsBounded() {
    #expect(UsageOutlook.energy(pressure: 0.3) == 0)
    #expect(UsageOutlook.energy(pressure: 3.5) == 1)
    #expect(UsageOutlook.energy(pressure: 9) == 1)
    #expect(UsageOutlook.energy(pressure: .nan) == 0)
    #expect(UsageOutlook.energy(pressure: 0.7) < UsageOutlook.energy(pressure: 1))
    #expect(UsageOutlook.energy(pressure: 1) < UsageOutlook.energy(pressure: 2))
    #expect(UsageRippleRenderer.wave(energy: 1).wavelength < UsageRippleRenderer.wave(energy: 0).wavelength)
    #expect(UsageRippleRenderer.wave(energy: 1).duration < UsageRippleRenderer.wave(energy: 0).duration)
  }
}
