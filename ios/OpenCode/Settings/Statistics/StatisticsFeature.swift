import ComposableArchitecture
import Foundation
import Sharing

nonisolated struct StatisticsCache: Codable, Equatable, Sendable {
  static let fileName = "statistics-cache.json"

  struct Entry: Codable, Equatable, Sendable {
    var report: OMPReport
    var etag: String?
    var checkedAt: Date
  }

  private(set) var devices: [OMPReport.Device] = []
  private var entries: [String: [String: Entry]] = [:]

  init() {}

  func entry(for selection: OMPReportSelection) -> Entry? {
    entries[selection.device]?[selection.range.rawValue]
  }

  func activity(for device: String) -> OMPReport.Activity? {
    entries[device]?.values.max { $0.checkedAt < $1.checkedAt }?.report.activity
  }

  mutating func store(_ report: OMPReport, etag: String?, for selection: OMPReportSelection, at now: Date) {
    devices = report.devices
    let known = Set(report.devices.map(\.id) + [OMPReportSelection.allDevices, selection.device])
    entries = entries.filter { known.contains($0.key) }
    entries[selection.device, default: [:]][selection.range.rawValue] = Entry(report: report, etag: etag, checkedAt: now)
  }

  mutating func confirm(_ selection: OMPReportSelection, at now: Date) {
    entries[selection.device]?[selection.range.rawValue]?.checkedAt = now
  }
}

extension SharedKey where Self == BackgroundFileStorageKey<[String: StatisticsCache]>.Default {
  nonisolated static var statisticsCache: Self {
    Self[BackgroundFileStorageKey(.cachesDirectory.appending(component: StatisticsCache.fileName)), default: [:]]
  }
}

@Reducer
struct StatisticsFeature {
  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    var selection = OMPReportSelection()
    var hasOpened = false
    var isLoading = false
    var isUnsupported = false
    var errorMessage: String?
    @Shared(.statisticsCache) var cacheByServer: [String: StatisticsCache]

    init(server: OpenCodeServer) {
      self.server = server
    }

    var devices: [OMPReport.Device] {
      cacheByServer[server.persistenceID]?.devices ?? []
    }

    var entry: StatisticsCache.Entry? {
      cacheByServer[server.persistenceID]?.entry(for: selection)
    }

    var activity: OMPReport.Activity? {
      cacheByServer[server.persistenceID]?.activity(for: selection.device)
    }
  }

  enum Action: Equatable, Sendable {
    case task
    case refresh
    case deviceChanged(String)
    case rangeChanged(OMPReportRange)
    case loaded(OMPReportSelection, Result<OMPReportFetch, OpenCodeClientError>)
  }

  @Dependency(\.ompExtras) var ompExtras
  @Dependency(\.date.now) var now

  nonisolated private enum CancelID { case load }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .task:
        guard !state.hasOpened else { return .none }
        state.hasOpened = true
        return load(&state)

      case .refresh:
        return load(&state)

      case let .deviceChanged(device):
        guard state.selection.device != device else { return .none }
        state.selection.device = device
        return load(&state)

      case let .rangeChanged(range):
        guard state.selection.range != range else { return .none }
        state.selection.range = range
        return load(&state)

      case let .loaded(selection, .success(fetch)):
        guard selection == state.selection else { return .none }
        state.isLoading = false
        state.isUnsupported = false
        return apply(fetch, for: selection, &state)

      case let .loaded(selection, .failure(error)):
        guard selection == state.selection else { return .none }
        state.isLoading = false
        state.isUnsupported = false
        state.errorMessage = error.message
        return .none
      }
    }
  }

  private func apply(_ fetch: OMPReportFetch, for selection: OMPReportSelection, _ state: inout State) -> Effect<Action> {
    let serverID = state.server.persistenceID
    switch fetch {
    case let .updated(report, etag):
      state.$cacheByServer.withLock { caches in
        var cache = caches[serverID] ?? StatisticsCache()
        cache.store(report, etag: etag, for: selection, at: now)
        caches[serverID] = cache
      }
      let isListed = report.devices.contains { $0.id == selection.device }
      guard selection.device != OMPReportSelection.allDevices, !isListed else { return .none }
      state.selection.device = OMPReportSelection.allDevices
      return load(&state)

    case .notModified:
      guard state.entry != nil else { return .none }
      state.$cacheByServer.withLock { caches in
        var cache = caches[serverID] ?? StatisticsCache()
        cache.confirm(selection, at: now)
        caches[serverID] = cache
      }
      return .none

    case .unsupported:
      state.isUnsupported = true
      guard state.cacheByServer[serverID] != nil else { return .none }
      state.$cacheByServer.withLock { $0[serverID] = nil }
      return .none
    }
  }

  private func load(_ state: inout State) -> Effect<Action> {
    state.isLoading = true
    state.errorMessage = nil
    let server = state.server
    let selection = state.selection
    let etag = state.entry?.etag
    return .run { [ompExtras] send in
      do throws(OpenCodeClientError) {
        await send(.loaded(selection, .success(try await ompExtras.report(server, selection, etag))))
      } catch {
        await send(.loaded(selection, .failure(error)))
      }
    }
    .cancellable(id: CancelID.load, cancelInFlight: true)
  }
}
