import ComposableArchitecture
import Sharing
import SwiftUI

extension SharedKey where Self == BackgroundFileStorageKey<[String: OMPUsageCache]>.Default {
  nonisolated static var ompUsageCache: Self {
    Self[BackgroundFileStorageKey(.cachesDirectory.appending(component: OMPUsageCache.fileName)), default: [:]]
  }
}

@Reducer
struct DrawerUsageFeature {
  @ObservableState
  struct State: Equatable {
    var serverID: String?
    var isLoading = false
    var failed = false
    var isRefreshing = false
    var replays = 0
    @Shared(.ompUsageCache) var cacheByServer: [String: OMPUsageCache]

    init() {}

    var usage: OMPUsage? {
      serverID.flatMap { cacheByServer[$0]?.usage }
    }

    var forecast: OMPUsageForecast? {
      serverID.flatMap { cacheByServer[$0]?.forecast }
    }
  }

  enum Action: Equatable, Sendable {
    case opened(OpenCodeServer)
    case refreshTapped(OpenCodeServer)
    case loaded(serverID: String, Result<OMPUsage, OpenCodeClientError>)
    case forecastLoaded(serverID: String, Result<OMPUsageForecastFetch, OpenCodeClientError>)
  }

  @Dependency(\.ompExtras) var ompExtras
  @Dependency(\.date.now) var now

  nonisolated private enum CancelID { case load }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case let .opened(server):
        select(&state, serverID: server.persistenceID)
        if state.cacheByServer[server.persistenceID]?.isFresh(at: now) == true {
          state.isLoading = false
          return .none
        }
        return load(&state, server: server, refresh: false)

      case let .refreshTapped(server):
        let effect = load(&state, server: server, refresh: true)
        state.isRefreshing = true
        return effect

      case let .loaded(serverID, .success(usage)):
        guard serverID == state.serverID else { return .none }
        state.isLoading = false
        state.failed = false
        if state.isRefreshing { state.replays += 1 }
        state.isRefreshing = false
        state.$cacheByServer.withLock { caches in
          var cache = caches[serverID] ?? OMPUsageCache()
          cache.storeUsage(usage, at: now)
          caches[serverID] = cache
        }
        return .none

      case let .loaded(serverID, .failure):
        guard serverID == state.serverID else { return .none }
        state.isLoading = false
        state.failed = true
        state.isRefreshing = false
        return .none

      case let .forecastLoaded(serverID, .success(fetch)):
        guard serverID == state.serverID else { return .none }
        state.$cacheByServer.withLock { caches in
          var cache = caches[serverID] ?? OMPUsageCache()
          cache.storeForecast(fetch, at: now)
          caches[serverID] = cache
        }
        return .none

      case .forecastLoaded(_, .failure):
        return .none
      }
    }
  }

  private func select(_ state: inout State, serverID: String) {
    guard state.serverID != serverID else { return }
    state.serverID = serverID
    state.failed = false
    state.isRefreshing = false
  }

  private func load(_ state: inout State, server: OpenCodeServer, refresh: Bool) -> Effect<Action> {
    let serverID = server.persistenceID
    select(&state, serverID: serverID)
    state.isLoading = true
    let request = state.cacheByServer[serverID]?.forecastRequest ?? OMPUsageForecastRequest()
    return .run { [ompExtras] send in
      do throws(OpenCodeClientError) {
        let usage = try await ompExtras.usage(server, refresh)
        await send(.loaded(serverID: serverID, .success(usage)))
      } catch {
        await send(.loaded(serverID: serverID, .failure(error)))
        return
      }
      do throws(OpenCodeClientError) {
        await send(.forecastLoaded(serverID: serverID, .success(try await ompExtras.usageForecast(server, request))))
      } catch {
        await send(.forecastLoaded(serverID: serverID, .failure(error)))
      }
    }
    .cancellable(id: CancelID.load, cancelInFlight: true)
  }
}

enum DrawerUsageTone: Equatable {
  case normal
  case warning
  case critical

  init(fraction: Double?, status: String) {
    let status = status.lowercased()
    let exhausted = ["exhaust", "exceed", "block", "reached", "depleted", "critical"].contains { status.contains($0) }
    let warning = ["warn", "near", "high", "approach"].contains { status.contains($0) }
    if exhausted || (fraction ?? 0) >= 0.9 {
      self = .critical
    } else if warning || (fraction ?? 0) >= 0.7 {
      self = .warning
    } else {
      self = .normal
    }
  }

  var color: Color {
    switch self {
    case .normal: ThemePalette.accent
    case .warning: .orange
    case .critical: .red
    }
  }
}

nonisolated enum DrawerUsageText {
  static let symbol = "gauge.with.dots.needle.50percent"

  static func providerName(_ provider: String) -> String {
    switch provider {
    case "anthropic": "Claude"
    case "openai-codex": "Codex"
    case "google-ai-ultra": "Gemini"
    default: provider.prefix(1).uppercased() + String(provider.dropFirst())
    }
  }

  static func iconProvider(_ provider: String) -> String? {
    switch provider {
    case "anthropic": "anthropic"
    case "openai-codex": "openai"
    case "google-ai-ultra", "gemini": "google"
    default: nil
    }
  }

  static func detail(_ report: OMPUsageReport) -> String? {
    report.plan.flatMap { $0.isEmpty ? nil : $0 }
  }

  static func percent(_ fraction: Double) -> String {
    fraction.formatted(.percent.precision(.fractionLength(0)))
  }

  static func reset(_ date: Date?, now: Date, calendar: Calendar = .current) -> String? {
    guard let date else { return nil }
    guard date > now else { return "Resets soon" }
    let seconds = max(60, date.timeIntervalSince(now).rounded(.up))
    let left = Duration.seconds(seconds).formatted(
      .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2, fractionalPart: .hide)
    )
    let at: String
    if calendar.isDate(date, inSameDayAs: now) {
      at = date.formatted(date: .omitted, time: .shortened)
    } else if date.timeIntervalSince(now) < 6 * 86_400 {
      at = date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    } else {
      at = date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
    return "Resets in \(left) · \(at)"
  }

  static func updated(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
  }
}

nonisolated struct UsagePaceHeadline: Equatable, Sendable {
  var provider: String
  var limit: OMPUsageLimit
  var pace: OMPUsageForecast.Pace
  var resetsAt: Date?
  var sharesProvider = false

  static func pick(usage: OMPUsage, forecast: OMPUsageForecast?) -> Self? {
    usage.reports.compactMap { pick(report: $0, forecast: forecast) }.min(by: isTighter)
  }

  static func pick(report: OMPUsageReport, forecast: OMPUsageForecast?) -> Self? {
    guard let forecast else { return nil }
    let candidates = report.limits.compactMap { limit -> Self? in
      let window = forecast.window(provider: report.provider, limitID: limit.id)
      guard let pace = window?.forecast?.pace else { return nil }
      return Self(
        provider: report.provider,
        limit: limit,
        pace: pace,
        resetsAt: window?.resetDate ?? limit.resetDate,
        sharesProvider: report.limits.count > 1
      )
    }
    return candidates.min(by: isTighter)
  }

  private static func isTighter(_ a: Self, _ b: Self) -> Bool {
    if a.pace.projectedAtReset != b.pace.projectedAtReset { return a.pace.projectedAtReset > b.pace.projectedAtReset }
    return (a.resetsAt ?? .distantFuture) < (b.resetsAt ?? .distantFuture)
  }
}

nonisolated enum UsagePaceText {
  static func verdict(_ advice: OMPUsageForecast.Pace.Advice) -> String {
    switch advice {
    case .more: "Use More"
    case .less: "Use Less"
    case .onPace: "On Pace"
    }
  }

  @MainActor
  static func color(_ advice: OMPUsageForecast.Pace.Advice) -> Color {
    switch advice {
    case .more: .green
    case .less: .red
    case .onPace: ThemePalette.accent
    }
  }

  static func index(_ pace: OMPUsageForecast.Pace) -> String {
    max(pace.projectedAtReset, 0).formatted(.percent.precision(.fractionLength(0)))
  }

  static func ratio(_ pace: OMPUsageForecast.Pace) -> Double? {
    guard let target = pace.targetPerHour, let current = pace.currentPerHour,
          target.isFinite, current.isFinite, target >= 0, current > 0.000_1 else { return nil }
    return target / current
  }

  static func advice(_ pace: OMPUsageForecast.Pace) -> String? {
    guard let ratio = ratio(pace) else { return nil }
    let times = ratio.formatted(.number.precision(.fractionLength(1))) + "×"
    switch pace.advice {
    case .more: return "Room for about \(times) your current pace"
    case .less: return "Slow to about \(times) to last until reset"
    case .onPace: return nil
    }
  }

  static func accessibilitySummary(_ pace: OMPUsageForecast.Pace) -> String {
    let lead = "\(verdict(pace.advice)), on track for \(index(pace)) at reset"
    guard let advice = advice(pace) else { return lead }
    return lead + ". " + advice.replacingOccurrences(of: "×", with: " times")
  }
}
