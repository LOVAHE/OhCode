import Foundation

nonisolated struct UsageRunway: Equatable, Sendable {
  struct Sample: Equatable, Sendable {
    var date: Date
    var remaining: Double
  }

  struct Spread: Equatable, Sendable {
    var date: Date
    var low: Double
    var high: Double
  }

  static let historyShare = 0.4

  let start: Date
  let now: Date
  let resetsAt: Date
  let history: [Sample]
  let projected: [Sample]
  let exhausted: [Sample]
  let spread: [Spread]
  let exhaustsAt: Date?
  let currentRemaining: Double
  let isRough: Bool

  init?(window: OMPUsageForecast.Window, resetsAt fallbackReset: Date?) {
    guard let forecast = window.forecast,
          let first = forecast.points.first,
          let resetsAt = window.resetDate ?? fallbackReset
    else { return nil }
    let now = first.date
    guard resetsAt > now else { return nil }
    let points = forecast.points.filter { $0.date >= now && $0.date <= resetsAt }
    let span = resetsAt.timeIntervalSince(now)
    let earliest = now.addingTimeInterval(-span * Self.historyShare / (1 - Self.historyShare))
    let observed = window.history
      .map { Sample(date: $0.date, remaining: Self.remaining($0.used)) }
      .filter { $0.date < now }
      .sorted { $0.date < $1.date }
    let start = max(earliest, observed.first?.date ?? now)
    let current = Sample(date: now, remaining: Self.remaining(first.used))

    self.start = start
    self.now = now
    self.resetsAt = resetsAt
    self.currentRemaining = current.remaining
    self.isRough = forecast.isRough
    self.history = observed.isEmpty ? [] : Self.clipped(observed + [current], from: start)

    let line = points.map { Sample(date: $0.date, remaining: Self.remaining($0.used)) }
    let exhaustsAt = forecast.exhaustsDate.flatMap { $0 < resetsAt ? max($0, now) : nil }
    self.exhaustsAt = exhaustsAt
    if let exhaustsAt {
      let zero = Sample(date: exhaustsAt, remaining: 0)
      let before = line.filter { $0.date < exhaustsAt }
      projected = before.isEmpty ? [] : before + [zero]
      exhausted = Self.extended([zero] + line.filter { $0.date > exhaustsAt }.map { Sample(date: $0.date, remaining: 0) }, to: resetsAt)
    } else {
      projected = Self.extended(line, to: resetsAt)
      exhausted = []
    }
    spread = points.compactMap { point in
      guard point.low != nil || point.high != nil else { return nil }
      let low = Self.remaining(point.high ?? point.used)
      let high = Self.remaining(point.low ?? point.used)
      return Spread(date: point.date, low: min(low, high), high: max(low, high))
    }
  }

  static func remaining(_ used: Double) -> Double {
    min(max(1 - used, 0), 1)
  }

  private static func clipped(_ samples: [Sample], from start: Date) -> [Sample] {
    guard let firstInside = samples.firstIndex(where: { $0.date >= start }) else { return [] }
    guard firstInside > 0, samples[firstInside].date > start else { return Array(samples[firstInside...]) }
    let before = samples[firstInside - 1]
    let after = samples[firstInside]
    let total = after.date.timeIntervalSince(before.date)
    let progress = total > 0 ? start.timeIntervalSince(before.date) / total : 0
    let edge = Sample(date: start, remaining: before.remaining + (after.remaining - before.remaining) * progress)
    return [edge] + samples[firstInside...]
  }

  private static func extended(_ samples: [Sample], to end: Date) -> [Sample] {
    guard let last = samples.last, last.date < end else { return samples }
    return samples + [Sample(date: end, remaining: last.remaining)]
  }
}

nonisolated enum UsageRunwayText {
  static func caption(
    _ forecast: OMPUsageForecast.Projection,
    resetsAt: Date?,
    now: Date,
    calendar: Calendar = .current
  ) -> String? {
    if let exhaustsAt = forecast.exhaustsDate, resetsAt.map({ exhaustsAt < $0 }) ?? true {
      if exhaustsAt <= now { return "Used up until it resets" }
      if let range = forecast.exhaustsDateRange, isWide(range, exhaustsAt: exhaustsAt, now: now) {
        if let resetsAt, range.upperBound >= resetsAt {
          return "Could run out as early as \(moment(range.lowerBound, now: now, calendar: calendar))"
        }
        let lower = moment(range.lowerBound, now: now, calendar: calendar)
        let upper = moment(range.upperBound, now: range.lowerBound, calendar: calendar)
        return "Runs out between \(lower) and \(upper)"
      }
      return "Runs out around \(moment(exhaustsAt, now: now, calendar: calendar))"
    }
    guard let remaining = forecast.remainingAtReset ?? forecast.points.last.map({ 1 - $0.used }) else { return nil }
    let clamped = min(max(remaining, 0), 1)
    if clamped < 0.005 { return "Just about lasts until it resets" }
    return "About \(clamped.formatted(.percent.precision(.fractionLength(0)))) left at reset"
  }

  static func runsOut(
    _ forecast: OMPUsageForecast.Projection,
    resetsAt: Date?
  ) -> Bool {
    guard let exhaustsAt = forecast.exhaustsDate else { return false }
    return resetsAt.map { exhaustsAt < $0 } ?? true
  }

  static func confidenceNote(_ forecast: OMPUsageForecast.Projection) -> String? {
    forecast.isRough ? "Rough estimate" : nil
  }

  static func reasons(_ forecast: OMPUsageForecast.Projection) -> String? {
    let parts = forecast.reasons
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !parts.isEmpty else { return nil }
    let joined = parts.joined(separator: " · ")
    return joined.prefix(1).uppercased() + joined.dropFirst()
  }

  static func pace(_ forecast: OMPUsageForecast.Projection) -> String? {
    guard let current = forecast.ratePerHour?.current, current.isFinite, current >= 0 else { return nil }
    let now = "Using about \(hourly(current)) an hour"
    guard let typical = forecast.ratePerHour?.typical, typical.isFinite, typical > 0 else { return now }
    return "\(now) · usually \(hourly(typical))"
  }

  static func accessibilitySummary(
    _ forecast: OMPUsageForecast.Projection,
    resetsAt: Date?,
    now: Date,
    calendar: Calendar = .current
  ) -> String? {
    guard let caption = caption(forecast, resetsAt: resetsAt, now: now, calendar: calendar) else { return nil }
    var sentence = "At the current pace, " + caption.prefix(1).lowercased() + caption.dropFirst()
    if forecast.isRough { sentence += ", rough estimate" }
    return sentence
  }

  static func moment(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    if calendar.isDate(date, inSameDayAs: now) {
      return date.formatted(date: .omitted, time: .shortened)
    }
    if abs(date.timeIntervalSince(now)) < 6 * 86_400 {
      return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
    return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
  }

  static func isWide(_ range: ClosedRange<Date>, exhaustsAt: Date, now: Date) -> Bool {
    let width = range.upperBound.timeIntervalSince(range.lowerBound)
    return width > max(2 * 3_600, exhaustsAt.timeIntervalSince(now) * 0.25)
  }

  private static func hourly(_ fraction: Double) -> String {
    fraction.formatted(.percent.precision(.fractionLength(fraction < 0.1 ? 0...1 : 0...0)))
  }
}
