import Foundation
import Testing
@testable import OpenCode

struct UsageForecastTests {
  private static let hour = 3_600_000.0
  private static let now = 1_800_000_000_000.0

  private static let payload = """
  {"data":{"generatedAt":1800000000000,"providers":[{"provider":"anthropic","label":"Claude","windows":[
    {"limitId":"anthropic:7d","label":"7 Day","usedFraction":0.78,"resetsAt":1800036000000,
     "history":[{"t":1799990000000,"used":0.61},{"t":1799995000000,"used":0.7}],
     "forecast":{"points":[{"t":1800000000000,"used":0.78,"low":0.78,"high":0.78},
                           {"t":1800018000000,"used":0.95,"low":0.9,"high":0.99},
                           {"t":1800036000000,"used":1,"low":0.97,"high":1}],
                 "exhaustsAt":1800021600000,"exhaustsRange":[1800019800000,1800023400000],
                 "remainingAtReset":null,"ratePerHour":{"current":0.03,"typical":0.01},
                 "confidence":"low","reasons":["running: 3 sessions, 5 subagents","retries rising"]}},
    {"limitId":"anthropic:5h","label":"5 Hour","usedFraction":0.1,"resetsAt":1800010000000,
     "history":[],"forecast":null}
  ]}]}}
  """

  @Test
  func decodesForecastEnvelopeIncludingNullForecast() async throws {
    let fixture = WireFixture { _ in .json(status: 200, body: Self.payload, headers: ["ETag": "\"v1\""]) }
    defer { fixture.close() }

    let fetch = try await OMPExtrasClient.liveValue.usageForecast(fixture.server, OMPUsageForecastRequest())
    guard case let .updated(forecast, etag) = fetch else {
      Issue.record("Expected a forecast, got \(fetch)")
      return
    }

    #expect(etag == "\"v1\"")
    #expect(fixture.requests.map(\.route) == ["GET /api/omp/usage/forecast"])
    #expect(fixture.requests.first?.queryValue("since") == nil)
    #expect(fixture.requests.first?.headers["If-None-Match"] == nil)
    #expect(forecast.generatedAt == Self.now)
    let weekly = try #require(forecast.window(provider: "anthropic", limitID: "anthropic:7d"))
    #expect(weekly.usedFraction == 0.78)
    #expect(weekly.history.count == 2)
    let projection = try #require(weekly.forecast)
    #expect(projection.points.count == 3)
    #expect(projection.points[1].low == 0.9)
    #expect(projection.exhaustsAt == 1_800_021_600_000)
    #expect(projection.exhaustsDateRange?.lowerBound == Date(timeIntervalSince1970: 1_800_019_800))
    #expect(projection.remainingAtReset == nil)
    #expect(projection.ratePerHour == OMPUsageForecast.Rate(current: 0.03, typical: 0.01))
    #expect(projection.isRough)
    #expect(projection.reasons == ["running: 3 sessions, 5 subagents", "retries rising"])
    let hourly = try #require(forecast.window(provider: "anthropic", limitID: "anthropic:5h"))
    #expect(hourly.forecast == nil)
    #expect(hourly.history.isEmpty)
    #expect(forecast.window(provider: "openai-codex", limitID: "anthropic:7d") == nil)
  }

  @Test
  func incrementalRequestSendsSinceAndETag() async throws {
    let fixture = WireFixture { _ in .status(304) }
    defer { fixture.close() }

    let fetch = try await OMPExtrasClient.liveValue.usageForecast(
      fixture.server,
      OMPUsageForecastRequest(since: 1_799_995_000_000, etag: "\"v1\"")
    )

    #expect(fetch == .notModified)
    #expect(fixture.requests.first?.queryValue("since") == "1799995000000")
    #expect(fixture.requests.first?.headers["If-None-Match"] == "\"v1\"")
  }

  @Test(arguments: [404, 501])
  func missingRouteMeansNoForecast(status: Int) async throws {
    let fixture = WireFixture { _ in .status(status) }
    defer { fixture.close() }

    let fetch = try await OMPExtrasClient.liveValue.usageForecast(fixture.server, OMPUsageForecastRequest())

    #expect(fetch == .unsupported)
  }

  @Test
  func serverErrorsStillThrow() async {
    let fixture = WireFixture { _ in .json(status: 500, body: #"{"error":"boom"}"#) }
    defer { fixture.close() }

    await #expect(throws: OpenCodeClientError.self) {
      _ = try await OMPExtrasClient.liveValue.usageForecast(fixture.server, OMPUsageForecastRequest())
    }
  }

  @Test
  func exhaustionBeforeResetNamesTheTime() {
    let projection = Self.projection(exhaustsAt: Self.now + 6 * Self.hour)
    let resetsAt = Self.date(Self.now + 10 * Self.hour)
    let exhaustsAt = Self.date(Self.now + 6 * Self.hour)

    let caption = UsageRunwayText.caption(projection, resetsAt: resetsAt, now: Self.date(Self.now))

    #expect(caption == "Runs out around \(UsageRunwayText.moment(exhaustsAt, now: Self.date(Self.now)))")
    #expect(UsageRunwayText.runsOut(projection, resetsAt: resetsAt))
  }

  @Test
  func wideExhaustionRangeShowsBothEnds() {
    let lower = Self.now + 3 * Self.hour
    let upper = Self.now + 8 * Self.hour
    let projection = Self.projection(exhaustsAt: Self.now + 5 * Self.hour, range: [lower, upper])
    let now = Self.date(Self.now)

    let caption = UsageRunwayText.caption(projection, resetsAt: Self.date(Self.now + 10 * Self.hour), now: now)

    let start = UsageRunwayText.moment(Self.date(lower), now: now)
    let end = UsageRunwayText.moment(Self.date(upper), now: Self.date(lower))
    #expect(caption == "Runs out between \(start) and \(end)")
  }

  @Test
  func rangeReachingResetSaysHowEarlyItCouldRunOut() {
    let lower = Self.now + 3 * Self.hour
    let projection = Self.projection(exhaustsAt: Self.now + 6 * Self.hour, range: [lower, Self.now + 12 * Self.hour])
    let now = Self.date(Self.now)

    let caption = UsageRunwayText.caption(projection, resetsAt: Self.date(Self.now + 10 * Self.hour), now: now)

    #expect(caption == "Could run out as early as \(UsageRunwayText.moment(Self.date(lower), now: now))")
  }

  @Test
  func narrowRangeKeepsASingleTime() {
    let exhaustsAt = Self.now + 6 * Self.hour
    let projection = Self.projection(exhaustsAt: exhaustsAt, range: [exhaustsAt - Self.hour / 2, exhaustsAt + Self.hour / 2])
    let now = Self.date(Self.now)

    let caption = UsageRunwayText.caption(projection, resetsAt: Self.date(Self.now + 10 * Self.hour), now: now)

    #expect(caption == "Runs out around \(UsageRunwayText.moment(Self.date(exhaustsAt), now: now))")
  }

  @Test
  func lastingUntilResetShowsWhatIsLeft() {
    let projection = Self.projection(exhaustsAt: Self.now + 12 * Self.hour, remainingAtReset: 0.12)
    let resetsAt = Self.date(Self.now + 10 * Self.hour)

    let caption = UsageRunwayText.caption(projection, resetsAt: resetsAt, now: Self.date(Self.now))

    #expect(caption == "About \(0.12.formatted(.percent.precision(.fractionLength(0)))) left at reset")
    #expect(!UsageRunwayText.runsOut(projection, resetsAt: resetsAt))
  }

  @Test
  func remainingFallsBackToTheLastPoint() {
    let projection = OMPUsageForecast.Projection(
      points: [.init(t: Self.now, used: 0.5), .init(t: Self.now + 10 * Self.hour, used: 0.75)]
    )

    let caption = UsageRunwayText.caption(projection, resetsAt: Self.date(Self.now + 10 * Self.hour), now: Self.date(Self.now))

    #expect(caption == "About \(0.25.formatted(.percent.precision(.fractionLength(0)))) left at reset")
  }

  @Test
  func alreadyExhaustedSaysSo() {
    let projection = Self.projection(exhaustsAt: Self.now - Self.hour)

    let caption = UsageRunwayText.caption(projection, resetsAt: Self.date(Self.now + Self.hour), now: Self.date(Self.now))

    #expect(caption == "Used up until it resets")
  }

  @Test
  func lowConfidenceIsMarkedRough() {
    let rough = Self.projection(exhaustsAt: nil, remainingAtReset: 0.4, confidence: "low")
    let steady = Self.projection(exhaustsAt: nil, remainingAtReset: 0.4, confidence: "high")
    let resetsAt = Self.date(Self.now + 10 * Self.hour)
    let now = Self.date(Self.now)

    #expect(UsageRunwayText.confidenceNote(rough) == "Rough estimate")
    #expect(UsageRunwayText.confidenceNote(steady) == nil)
    #expect(UsageRunwayText.accessibilitySummary(rough, resetsAt: resetsAt, now: now)?.hasSuffix(", rough estimate") == true)
    #expect(UsageRunwayText.accessibilitySummary(steady, resetsAt: resetsAt, now: now)?.hasPrefix("At the current pace, about ") == true)
  }

  @Test
  func reasonsReadAsOneSentenceCaseLine() {
    let projection = Self.projection(exhaustsAt: nil, reasons: ["running: 3 sessions", " ", "retries rising"])

    #expect(UsageRunwayText.reasons(projection) == "Running: 3 sessions · retries rising")
    #expect(UsageRunwayText.reasons(Self.projection(exhaustsAt: nil)) == nil)
  }

  @Test
  func runwaySplitsAtExhaustion() throws {
    let window = OMPUsageForecast.Window(
      limitId: "anthropic:7d",
      resetsAt: Self.now + 10 * Self.hour,
      history: [.init(t: Self.now - 2 * Self.hour, used: 0.5)],
      forecast: Self.projection(exhaustsAt: Self.now + 5 * Self.hour)
    )

    let runway = try #require(UsageRunway(window: window, resetsAt: nil))

    #expect(runway.exhaustsAt == Self.date(Self.now + 5 * Self.hour))
    #expect(runway.projected.last == .init(date: Self.date(Self.now + 5 * Self.hour), remaining: 0))
    #expect(runway.exhausted.first?.date == Self.date(Self.now + 5 * Self.hour))
    #expect(runway.exhausted.last?.date == Self.date(Self.now + 10 * Self.hour))
    #expect(runway.exhausted.allSatisfy { $0.remaining == 0 })
    #expect(runway.history.last == .init(date: Self.date(Self.now), remaining: 0.5))
    #expect(runway.start == Self.date(Self.now - 2 * Self.hour))
  }

  @Test
  func runwayNeedsAForecast() {
    let window = OMPUsageForecast.Window(limitId: "anthropic:5h", resetsAt: Self.now + Self.hour)

    #expect(UsageRunway(window: window, resetsAt: nil) == nil)
  }

  private static func date(_ milliseconds: Double) -> Date {
    Date(timeIntervalSince1970: milliseconds / 1000)
  }

  private static func projection(
    exhaustsAt: Double?,
    range: [Double]? = nil,
    remainingAtReset: Double? = nil,
    confidence: String = "medium",
    reasons: [String] = []
  ) -> OMPUsageForecast.Projection {
    OMPUsageForecast.Projection(
      points: [
        .init(t: now, used: 0.5, low: 0.5, high: 0.5),
        .init(t: now + 4 * hour, used: 0.9, low: 0.8, high: 1),
        .init(t: now + 10 * hour, used: 1, low: 0.9, high: 1),
      ],
      exhaustsAt: exhaustsAt,
      exhaustsRange: range,
      remainingAtReset: remainingAtReset,
      confidence: confidence,
      reasons: reasons
    )
  }

  private static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
  }

  @Test
  func decodesPaceAndToleratesItsAbsenceOrDamage() throws {
    let paced = try Self.decode(OMPUsageForecast.Projection.self, """
    {"points":[],"confidence":"medium","pace":{"projectedAtReset":1.38,"range":[1.2,1.5],"advice":"less",
     "targetPerHour":0.014,"currentPerHour":0.02}}
    """)
    let pace = try #require(paced.pace)
    #expect(pace.projectedAtReset == 1.38)
    #expect(pace.advice == .less)
    #expect(pace.range == [1.2, 1.5])

    let old = try Self.decode(OMPUsageForecast.Projection.self, #"{"points":[],"confidence":"medium"}"#)
    #expect(old.pace == nil)

    let broken = try Self.decode(OMPUsageForecast.Projection.self, #"{"points":[],"pace":{"advice":"more"}}"#)
    #expect(broken.pace == nil)

    let unknownAdvice = try Self.decode(OMPUsageForecast.Projection.self, #"{"points":[],"pace":{"projectedAtReset":0.72,"advice":"later"}}"#)
    #expect(unknownAdvice.pace?.advice == .more)
  }

  @Test
  func paceVerdictAndAdvice() {
    let less = OMPUsageForecast.Pace(projectedAtReset: 1.38, advice: .less, targetPerHour: 0.014, currentPerHour: 0.02)
    #expect(UsagePaceText.verdict(less.advice) == "Use Less")
    #expect(UsagePaceText.index(less) == 1.38.formatted(.percent.precision(.fractionLength(0))))
    #expect(UsagePaceText.advice(less) == "Slow to about \(0.7.formatted(.number.precision(.fractionLength(1))))× to last until reset")

    let more = OMPUsageForecast.Pace(projectedAtReset: 0.72, advice: .more, targetPerHour: 0.028, currentPerHour: 0.02)
    #expect(UsagePaceText.verdict(more.advice) == "Use More")
    #expect(UsagePaceText.advice(more) == "Room for about \(1.4.formatted(.number.precision(.fractionLength(1))))× your current pace")

    let idle = OMPUsageForecast.Pace(projectedAtReset: 0.3, advice: .more, targetPerHour: 0.03, currentPerHour: 0)
    #expect(UsagePaceText.advice(idle) == nil)
    #expect(OMPUsageForecast.Pace(projectedAtReset: 1.0).advice == .onPace)
  }

  @Test
  func headlineIsTheMostConstrainingWindow() throws {
    let usage = try Self.decode(OMPUsage.self, """
    {"generatedAt":1800000000000,"reports":[{"provider":"anthropic","plan":null,"limits":[
      {"id":"anthropic:5h","label":"5 Hour","window":null,"usedFraction":0.2,"resetsAt":1800010000000,"status":"ok"},
      {"id":"anthropic:7d","label":"7 Day","window":null,"usedFraction":0.5,"resetsAt":1800500000000,"status":"ok"}]}]}
    """)
    func window(_ id: String, projected: Double?, resetsAt: Double) -> OMPUsageForecast.Window {
      OMPUsageForecast.Window(
        limitId: id,
        resetsAt: resetsAt,
        forecast: OMPUsageForecast.Projection(points: [], pace: projected.map { OMPUsageForecast.Pace(projectedAtReset: $0) })
      )
    }
    func forecast(_ windows: [OMPUsageForecast.Window]) -> OMPUsageForecast {
      OMPUsageForecast(generatedAt: 0, providers: [.init(provider: "anthropic", label: nil, windows: windows)])
    }

    let highest = UsagePaceHeadline.pick(usage: usage, forecast: forecast([
      window("anthropic:5h", projected: 0.8, resetsAt: 1_800_010_000_000),
      window("anthropic:7d", projected: 1.3, resetsAt: 1_800_500_000_000),
    ]))
    #expect(highest?.limit.id == "anthropic:7d")

    let tie = UsagePaceHeadline.pick(usage: usage, forecast: forecast([
      window("anthropic:5h", projected: 1.1, resetsAt: 1_800_010_000_000),
      window("anthropic:7d", projected: 1.1, resetsAt: 1_800_500_000_000),
    ]))
    #expect(tie?.limit.id == "anthropic:5h")

    #expect(UsagePaceHeadline.pick(usage: usage, forecast: forecast([window("anthropic:5h", projected: nil, resetsAt: 0)])) == nil)
    #expect(UsagePaceHeadline.pick(usage: usage, forecast: nil) == nil)
  }
}
