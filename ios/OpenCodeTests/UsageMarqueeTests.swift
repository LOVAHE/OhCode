import Foundation
import Testing
@testable import OpenCode

struct UsageMarqueeTests {
  private static let usage = """
  {"generatedAt":1800000000000,"reports":[
    {"provider":"anthropic","plan":"Max","limits":[
      {"id":"anthropic:5h","label":"5 Hour","window":null,"usedFraction":0.2,"resetsAt":1800010000000,"status":"ok"},
      {"id":"anthropic:7d","label":"7 Day","window":null,"usedFraction":0.5,"resetsAt":1800500000000,"status":"ok"}]},
    {"provider":"google-ai-ultra","plan":null,"limits":[
      {"id":"google:day","label":"Daily","window":null,"usedFraction":0.4,"resetsAt":1800010000000,"status":"ok"}]},
    {"provider":"openai-codex","plan":null,"limits":[
      {"id":"codex:week","label":"Weekly","window":null,"usedFraction":0.63,"resetsAt":1800010000000,"status":"ok"}]}]}
  """

  private static func decodedUsage() throws -> OMPUsage {
    try JSONDecoder().decode(OMPUsage.self, from: Data(usage.utf8))
  }

  private static func window(_ id: String, projected: Double, advice: OMPUsageForecast.Pace.Advice? = nil) -> OMPUsageForecast.Window {
    OMPUsageForecast.Window(
      limitId: id,
      resetsAt: 1_800_010_000_000,
      forecast: OMPUsageForecast.Projection(points: [], pace: OMPUsageForecast.Pace(projectedAtReset: projected, advice: advice))
    )
  }

  private static let forecast = OMPUsageForecast(generatedAt: 0, providers: [
    .init(provider: "anthropic", label: nil, windows: [window("anthropic:5h", projected: 0.8), window("anthropic:7d", projected: 3.03)]),
    .init(provider: "google-ai-ultra", label: nil, windows: [window("google:day", projected: 0.72)]),
  ])

  @Test
  func everySubscriptionGetsASegmentInItsVerdictColour() throws {
    let marquee = try #require(UsageMarquee(usage: Self.decodedUsage(), forecast: Self.forecast))

    #expect(marquee.segments.map(\.full) == ["CLAUDE · USE LESS · 303%", "GEMINI · USE MORE · 72%", "CODEX · 63% USED"])
    #expect(marquee.segments.map(\.short) == ["USE LESS · 303%", "USE MORE · 72%", "63% USED"])
    #expect(marquee.segments.map(\.tone) == [.less, .more, .measured])
    #expect(marquee.segments.map(\.report) == [0, 1, 2])
    #expect(marquee.lead == 0)
    #expect(marquee.segments[0].accessibility.hasPrefix("Claude 7 Day: Use Less, on track for "))
  }

  @Test
  func withoutAForecastEverySegmentShowsWhatIsUsed() throws {
    let marquee = try #require(UsageMarquee(usage: Self.decodedUsage(), forecast: nil))

    #expect(marquee.segments.map(\.full) == ["CLAUDE · 50% USED", "GEMINI · 40% USED", "CODEX · 63% USED"])
    #expect(marquee.segments.allSatisfy { $0.tone == .measured })
    #expect(UsageMarquee(usage: OMPUsage(generatedAt: 0, reports: []), forecast: nil) == nil)
  }

  @Test
  func theTightestSubscriptionLeads() throws {
    let forecast = OMPUsageForecast(generatedAt: 0, providers: [
      .init(provider: "anthropic", label: nil, windows: [Self.window("anthropic:7d", projected: 0.5)]),
      .init(provider: "openai-codex", label: nil, windows: [Self.window("codex:week", projected: 1.2)]),
    ])

    let marquee = try #require(UsageMarquee(usage: Self.decodedUsage(), forecast: forecast))

    #expect(marquee.lead == 2)
    #expect(marquee.segments[2].tone == .less)
  }

  @Test
  func oneSubscriptionThatFitsStandsStill() {
    let marquee = UsageMarquee(segments: [Self.segment("USE MORE · 72%", short: "72%")])
    let width = UsageLEDFont.columns("USE MORE · 72%").count

    #expect(marquee.layout(columns: width + 2 * UsageMarquee.inset, still: false, shown: 0)
      == .fixed(marquee.line(0, short: false), at: UsageMarquee.inset))
    #expect(marquee.layout(columns: width, still: false, shown: 0)
      == .fixed(marquee.line(0, short: true), at: (width - UsageLEDFont.columns("72%").count) / 2))
    #expect(marquee.layout(columns: 4, still: false, shown: 0).scrolls)
    #expect(!marquee.layout(columns: 4, still: true, shown: 0).scrolls)
  }

  @Test
  func severalSubscriptionsScrollFromTheLeadAndStandStillUnderReduceMotion() throws {
    let marquee = UsageMarquee(segments: [Self.segment("AB", short: "A"), Self.segment("CD", short: "C")], lead: 1)
    let first = UsageLEDFont.columns("AB").count

    guard case let .scrolling(line, start) = marquee.layout(columns: 200, still: false, shown: 0) else {
      Issue.record("Expected a scrolling sign")
      return
    }
    #expect(start == first + UsageMarquee.gap)
    #expect(line.count == first + UsageLEDFont.columns("CD").count + 2 * UsageMarquee.gap)
    #expect(marquee.owner(atColumn: UsageMarquee.inset, columns: 200, still: false, shown: 0, step: 0) == 1)
    #expect(marquee.owner(atColumn: UsageMarquee.inset, columns: 200, still: false, shown: 0, step: line.count - start) == 0)

    #expect(marquee.layout(columns: 200, still: true, shown: 0) == .fixed(marquee.line(0, short: false), at: (200 - first) / 2))
    #expect(UsageMarquee.shown(elapsed: 0, lead: 1, count: 2) == 1)
    #expect(UsageMarquee.shown(elapsed: UsageMarquee.cycle, lead: 1, count: 2) == 0)
  }

  @Test
  func ledFontCoversTheSignsCharacters() {
    #expect(UsageLEDFont.columns("I").count == 3)
    #expect(UsageLEDFont.columns("·").count == 1)
    #expect(UsageLEDFont.columns("AB").count == 11)
    #expect(UsageLEDFont.columns("é") == UsageLEDFont.columns("?"))
    #expect(UsageLEDFont.columns("0123456789%").allSatisfy { $0 < 1 << UsageLEDFont.rows })
    #expect(UsageMarquee.percent(3.03) == "303%")
    #expect(UsageMarquee.percent(-0.2) == "0%")
  }

  private static func segment(_ full: String, short: String) -> UsageMarquee.Segment {
    UsageMarquee.Segment(report: 0, name: "Claude", full: full, short: short, tone: .more, accessibility: full)
  }
}
