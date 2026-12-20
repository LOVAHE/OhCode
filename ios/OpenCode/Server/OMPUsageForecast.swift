import Foundation

nonisolated struct OMPUsageForecast: Codable, Equatable, Sendable {
  struct Provider: Codable, Equatable, Sendable {
    let provider: String
    let label: String?
    let windows: [Window]
  }

  struct Window: Codable, Equatable, Sendable {
    let limitId: String
    let label: String?
    let usedFraction: Double?
    let resetsAt: Double?
    let history: [Sample]
    let forecast: Projection?

    var resetDate: Date? { resetsAt.map(OMPUsageForecast.date) }

    private enum CodingKeys: String, CodingKey {
      case limitId, label, usedFraction, resetsAt, history, forecast
    }

    init(
      limitId: String,
      label: String? = nil,
      usedFraction: Double? = nil,
      resetsAt: Double? = nil,
      history: [Sample] = [],
      forecast: Projection? = nil
    ) {
      self.limitId = limitId
      self.label = label
      self.usedFraction = usedFraction
      self.resetsAt = resetsAt
      self.history = history
      self.forecast = forecast
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      limitId = try container.decode(String.self, forKey: .limitId)
      label = try container.decodeIfPresent(String.self, forKey: .label)
      usedFraction = try container.decodeIfPresent(Double.self, forKey: .usedFraction)
      resetsAt = try container.decodeIfPresent(Double.self, forKey: .resetsAt)
      history = try container.decodeIfPresent([Sample].self, forKey: .history) ?? []
      forecast = try container.decodeIfPresent(Projection.self, forKey: .forecast)
    }
  }

  struct Sample: Codable, Equatable, Sendable {
    let t: Double
    let used: Double

    var date: Date { OMPUsageForecast.date(t) }
  }

  struct Point: Codable, Equatable, Sendable {
    let t: Double
    let used: Double
    let low: Double?
    let high: Double?

    var date: Date { OMPUsageForecast.date(t) }

    init(t: Double, used: Double, low: Double? = nil, high: Double? = nil) {
      self.t = t
      self.used = used
      self.low = low
      self.high = high
    }
  }

  struct Rate: Codable, Equatable, Sendable {
    let current: Double?
    let typical: Double?
  }

  struct Pace: Codable, Equatable, Sendable {
    enum Advice: String, Codable, Equatable, Sendable {
      case more
      case less
      case onPace
    }

    let projectedAtReset: Double
    let range: [Double]?
    let advice: Advice
    let targetPerHour: Double?
    let currentPerHour: Double?

    private enum CodingKeys: String, CodingKey {
      case projectedAtReset, range, advice, targetPerHour, currentPerHour
    }

    init(
      projectedAtReset: Double,
      range: [Double]? = nil,
      advice: Advice? = nil,
      targetPerHour: Double? = nil,
      currentPerHour: Double? = nil
    ) {
      self.projectedAtReset = projectedAtReset
      self.range = range
      self.advice = advice ?? Self.advice(for: projectedAtReset)
      self.targetPerHour = targetPerHour
      self.currentPerHour = currentPerHour
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let projected = try container.decode(Double.self, forKey: .projectedAtReset)
      guard projected.isFinite else {
        throw DecodingError.dataCorruptedError(forKey: .projectedAtReset, in: container, debugDescription: "Not finite")
      }
      let advice = (try? container.decodeIfPresent(String.self, forKey: .advice)).flatMap { Advice(rawValue: $0) }
      self.init(
        projectedAtReset: projected,
        range: (try? container.decodeIfPresent([Double].self, forKey: .range)) ?? nil,
        advice: advice,
        targetPerHour: (try? container.decodeIfPresent(Double.self, forKey: .targetPerHour)) ?? nil,
        currentPerHour: (try? container.decodeIfPresent(Double.self, forKey: .currentPerHour)) ?? nil
      )
    }

    static func advice(for projected: Double) -> Advice {
      if projected < 0.95 { return .more }
      if projected > 1.05 { return .less }
      return .onPace
    }
  }

  struct Projection: Codable, Equatable, Sendable {
    let points: [Point]
    let exhaustsAt: Double?
    let exhaustsRange: [Double]?
    let remainingAtReset: Double?
    let ratePerHour: Rate?
    let confidence: String
    let reasons: [String]
    let pace: Pace?

    var exhaustsDate: Date? { exhaustsAt.map(OMPUsageForecast.date) }

    var exhaustsDateRange: ClosedRange<Date>? {
      guard let range = exhaustsRange, range.count == 2 else { return nil }
      let bounds = range.map(OMPUsageForecast.date)
      return min(bounds[0], bounds[1])...max(bounds[0], bounds[1])
    }

    var isRough: Bool { confidence.lowercased() == "low" }

    private enum CodingKeys: String, CodingKey {
      case points, exhaustsAt, exhaustsRange, remainingAtReset, ratePerHour, confidence, reasons, pace
    }

    init(
      points: [Point],
      exhaustsAt: Double? = nil,
      exhaustsRange: [Double]? = nil,
      remainingAtReset: Double? = nil,
      ratePerHour: Rate? = nil,
      confidence: String = "medium",
      reasons: [String] = [],
      pace: Pace? = nil
    ) {
      self.points = points
      self.exhaustsAt = exhaustsAt
      self.exhaustsRange = exhaustsRange
      self.remainingAtReset = remainingAtReset
      self.ratePerHour = ratePerHour
      self.confidence = confidence
      self.reasons = reasons
      self.pace = pace
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      points = try container.decodeIfPresent([Point].self, forKey: .points) ?? []
      exhaustsAt = try container.decodeIfPresent(Double.self, forKey: .exhaustsAt)
      exhaustsRange = try container.decodeIfPresent([Double].self, forKey: .exhaustsRange)
      remainingAtReset = try container.decodeIfPresent(Double.self, forKey: .remainingAtReset)
      ratePerHour = try container.decodeIfPresent(Rate.self, forKey: .ratePerHour)
      confidence = try container.decodeIfPresent(String.self, forKey: .confidence) ?? "low"
      reasons = try container.decodeIfPresent([String].self, forKey: .reasons) ?? []
      pace = (try? container.decodeIfPresent(Pace.self, forKey: .pace)) ?? nil
    }
  }

  let generatedAt: Double
  let providers: [Provider]

  var generatedDate: Date { Self.date(generatedAt) }

  func window(provider: String, limitID: String) -> Window? {
    providers.first { $0.provider == provider }?.windows.first { $0.limitId == limitID }
  }

  static func date(_ milliseconds: Double) -> Date {
    Date(timeIntervalSince1970: milliseconds / 1000)
  }
}

nonisolated struct OMPUsageForecastRequest: Equatable, Sendable {
  var since: Double?
  var etag: String?

  init(since: Double? = nil, etag: String? = nil) {
    self.since = since
    self.etag = etag
  }
}

nonisolated enum OMPUsageForecastFetch: Equatable, Sendable {
  case updated(OMPUsageForecast, etag: String?)
  case notModified
  case unsupported
}
