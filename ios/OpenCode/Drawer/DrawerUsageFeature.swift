import ComposableArchitecture
import Sharing
import SwiftUI

extension SharedKey where Self == InMemoryKey<[String: OMPUsage]>.Default {
  nonisolated static var ompUsageByServer: Self {
    Self[.inMemory("omp-usage-by-server"), default: [:]]
  }
}

@Reducer
struct DrawerUsageFeature {
  @ObservableState
  struct State: Equatable {
    var serverID: String?
    var isLoading = false
    var failed = false
    @Shared(.ompUsageByServer) var usageByServer: [String: OMPUsage]

    init() {}

    var usage: OMPUsage? {
      serverID.flatMap { usageByServer[$0] }
    }
  }

  enum Action: Equatable, Sendable {
    case opened(OpenCodeServer)
    case refreshTapped(OpenCodeServer)
    case loaded(serverID: String, Result<OMPUsage, OpenCodeClientError>)
  }

  @Dependency(\.ompExtras) var ompExtras

  nonisolated private enum CancelID { case load }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case let .opened(server):
        return load(&state, server: server, refresh: false)

      case let .refreshTapped(server):
        return load(&state, server: server, refresh: true)

      case let .loaded(serverID, .success(usage)):
        guard serverID == state.serverID else { return .none }
        state.isLoading = false
        state.failed = false
        if state.usageByServer[serverID] != usage {
          state.$usageByServer.withLock { $0[serverID] = usage }
        }
        return .none

      case let .loaded(serverID, .failure):
        guard serverID == state.serverID else { return .none }
        state.isLoading = false
        state.failed = true
        return .none
      }
    }
  }

  private func load(_ state: inout State, server: OpenCodeServer, refresh: Bool) -> Effect<Action> {
    let serverID = server.persistenceID
    if state.serverID != serverID {
      state.serverID = serverID
      state.failed = false
    }
    state.isLoading = true
    return .run { [ompExtras] send in
      do throws(OpenCodeClientError) {
        await send(.loaded(serverID: serverID, .success(try await ompExtras.usage(server, refresh))))
      } catch {
        await send(.loaded(serverID: serverID, .failure(error)))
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

enum DrawerUsageText {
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
    case "google-ai-ultra": "google"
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
