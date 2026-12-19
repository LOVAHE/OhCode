import ComposableArchitecture
import Foundation
import Synchronization

nonisolated enum PerfUploader {
  static let path = "/api/omp/perf"
  static let retrySpacing: TimeInterval = 300
  static let localOnlyRetryAge: TimeInterval = 7 * 24 * 3600

  private static let pending = Atomic<Bool>(false)
  private static let running = Atomic<Bool>(false)
  private static let localOnlyRetried = Atomic<Bool>(false)

  private struct Response: Decodable { var id: String? }

  static func upload(_ id: String, server: OpenCodeServer, store: PerfStore = .live) async -> PerfStoredReport? {
    guard let data = store.reportData(id) else { return nil }
    let result: PerfStoredReport?
    do throws(OpenCodeClientError) {
      let response = try await OpenCodeClient.perform(
        path: path, method: "POST", body: data, timeout: 60, retry: .once, server: server
      )
      let gatewayID = (try? JSONDecoder().decode(Response.self, from: response.data))?.id
      result = store.update(id) {
        $0.status = .sent
        $0.gatewayID = gatewayID
        $0.attempts += 1
        $0.lastAttemptAt = Date()
        $0.lastError = nil
        $0.lastStatus = 200
      }
      AppLog.network.notice("Performance report sent: bytes=\(data.count)")
    } catch {
      let status = error.statusCode
      let unsupported = [404, 405, 413, 501].contains(status ?? 0)
      result = store.update(id) {
        $0.status = unsupported ? .localOnly : .pending
        $0.attempts += 1
        $0.lastAttemptAt = Date()
        $0.lastError = status.map { "HTTP \($0)" } ?? "unreachable"
        $0.lastStatus = status
      }
      AppLog.network.notice("Performance report not sent: status=\(status.map(String.init) ?? "none") kept=\(unsupported ? "local" : "pending")")
    }
    refreshPending(store: store)
    return result
  }

  static func refreshPending(store: PerfStore = .live) {
    pending.store(store.reports().contains { $0.status == .pending }, ordering: .relaxed)
  }

  static func retryPending(store: PerfStore = .live, force: Bool = false, foreground: Bool = false) async {
    let owesLocalOnly = foreground && !localOnlyRetried.load(ordering: .relaxed)
    guard force || owesLocalOnly || pending.load(ordering: .relaxed) else { return }
    guard running.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged else { return }
    defer { running.store(false, ordering: .releasing) }
    let includesLocalOnly = foreground && !localOnlyRetried.exchange(true, ordering: .relaxed)
    let now = Date()
    let due = store.reports().filter { report in
      switch report.status {
      case .pending:
        force || report.lastAttemptAt.map { now.timeIntervalSince($0) >= retrySpacing } ?? true
      case .localOnly:
        includesLocalOnly && report.canSend && now.timeIntervalSince(report.createdAt) < localOnlyRetryAge
      case .sent:
        false
      }
    }
    guard !due.isEmpty else {
      refreshPending(store: store)
      return
    }
    let servers = await MainActor.run { savedServers() }
    for report in due {
      guard let server = servers.first(where: { $0.persistenceID == report.serverID }) ?? servers.first else { break }
      _ = await upload(report.id, server: server, store: store)
    }
  }

  @MainActor
  private static func savedServers() -> [OpenCodeServer] {
    @Shared(.savedServer) var savedServer: OpenCodeServer?
    @Shared(.savedServers) var savedServers: [OpenCodeServer]
    return (savedServer.map { [$0] } ?? []) + savedServers
  }
}
