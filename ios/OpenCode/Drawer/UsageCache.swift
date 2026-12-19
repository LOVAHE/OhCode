import Foundation

nonisolated struct OMPUsageCache: Codable, Equatable, Sendable {
  static let fileName = "usage-cache.json"
  static let freshFor: TimeInterval = 5 * 60
  static let resetTolerance: Double = 60_000
  static let historyLimit = 2_000

  var usage: OMPUsage?
  var usageFetchedAt: Date?
  var forecast: OMPUsageForecast?
  var forecastETag: String?
  var forecastFetchedAt: Date?
  var windowStarts: [String: Double]

  init(
    usage: OMPUsage? = nil,
    usageFetchedAt: Date? = nil,
    forecast: OMPUsageForecast? = nil,
    forecastETag: String? = nil,
    forecastFetchedAt: Date? = nil,
    windowStarts: [String: Double] = [:]
  ) {
    self.usage = usage
    self.usageFetchedAt = usageFetchedAt
    self.forecast = forecast
    self.forecastETag = forecastETag
    self.forecastFetchedAt = forecastFetchedAt
    self.windowStarts = windowStarts
  }

  func isFresh(at now: Date) -> Bool {
    guard usage != nil, let usageFetchedAt, let forecastFetchedAt else { return false }
    return [usageFetchedAt, forecastFetchedAt].allSatisfy { fetched in
      let age = now.timeIntervalSince(fetched)
      return age >= 0 && age < Self.freshFor
    }
  }

  var forecastRequest: OMPUsageForecastRequest {
    guard let forecast else { return OMPUsageForecastRequest() }
    let windows = forecast.providers.flatMap(\.windows)
    let lasts = windows.map { $0.history.map(\.t).max() }
    let since: Double? = if !lasts.isEmpty, lasts.allSatisfy({ $0 != nil }) {
      lasts.compactMap { $0 }.min()
    } else {
      nil
    }
    return OMPUsageForecastRequest(since: since, etag: forecastETag)
  }

  mutating func storeUsage(_ usage: OMPUsage, at now: Date) {
    self.usage = usage
    usageFetchedAt = now
  }

  mutating func storeForecast(_ fetch: OMPUsageForecastFetch, at now: Date) {
    switch fetch {
    case let .updated(incoming, etag):
      merge(incoming)
      forecastETag = etag
    case .notModified:
      break
    case .unsupported:
      forecast = nil
      forecastETag = nil
      windowStarts = [:]
    }
    forecastFetchedAt = now
  }

  mutating func merge(_ incoming: OMPUsageForecast) {
    var starts: [String: Double] = [:]
    var providers = incoming.providers.map { provider in
      let windows = provider.windows.map { window in
        let key = Self.windowKey(provider: provider.provider, limitID: window.limitId)
        let stored = forecast?.window(provider: provider.provider, limitID: window.limitId)
        var start = windowStarts[key]
        var kept = stored?.history ?? []
        if let stored, Self.didReset(from: stored.resetsAt, to: window.resetsAt) {
          start = stored.resetsAt
          kept = []
        }
        starts[key] = start
        return OMPUsageForecast.Window(
          limitId: window.limitId,
          label: window.label,
          usedFraction: window.usedFraction,
          resetsAt: window.resetsAt,
          history: Self.mergedHistory(kept, window.history, from: start),
          forecast: window.forecast
        )
      }
      return OMPUsageForecast.Provider(provider: provider.provider, label: provider.label, windows: windows)
    }
    for stored in forecast?.providers ?? [] {
      let missing = stored.windows.filter { incoming.window(provider: stored.provider, limitID: $0.limitId) == nil }
      guard !missing.isEmpty else { continue }
      let parked = missing.map { window in
        let key = Self.windowKey(provider: stored.provider, limitID: window.limitId)
        starts[key] = windowStarts[key]
        return OMPUsageForecast.Window(
          limitId: window.limitId,
          label: window.label,
          usedFraction: window.usedFraction,
          resetsAt: window.resetsAt,
          history: window.history
        )
      }
      if let index = providers.firstIndex(where: { $0.provider == stored.provider }) {
        let current = providers[index]
        providers[index] = OMPUsageForecast.Provider(
          provider: current.provider,
          label: current.label,
          windows: current.windows + parked
        )
      } else {
        providers.append(OMPUsageForecast.Provider(provider: stored.provider, label: stored.label, windows: parked))
      }
    }
    forecast = OMPUsageForecast(generatedAt: incoming.generatedAt, providers: providers)
    windowStarts = starts
  }

  static func windowKey(provider: String, limitID: String) -> String {
    "\(provider)\u{1F}\(limitID)"
  }

  static func didReset(from old: Double?, to new: Double?) -> Bool {
    switch (old, new) {
    case let (old?, new?): abs(new - old) > resetTolerance
    case (nil, nil): false
    default: true
    }
  }

  static func mergedHistory(
    _ stored: [OMPUsageForecast.Sample],
    _ incoming: [OMPUsageForecast.Sample],
    from start: Double?
  ) -> [OMPUsageForecast.Sample] {
    var byTime: [Double: OMPUsageForecast.Sample] = [:]
    for sample in stored + incoming where start.map({ sample.t >= $0 }) ?? true {
      byTime[sample.t] = sample
    }
    let sorted = byTime.values.sorted { $0.t < $1.t }
    return Array(sorted.suffix(historyLimit))
  }
}
