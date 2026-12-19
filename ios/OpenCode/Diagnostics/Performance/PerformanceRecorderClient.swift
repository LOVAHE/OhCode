import ComposableArchitecture
import Foundation

nonisolated struct PerformanceRecorderClient: Sendable {
  var start: @MainActor @Sendable (_ frameProbe: Bool, _ serverID: String?) -> Void
  var stopAndSend: @Sendable (_ server: OpenCodeServer?) async -> PerfStoredReport?
  var status: @Sendable () -> PerfLiveStatus?
  var liveStatus: @Sendable () -> AsyncStream<PerfLiveStatus?>
  var reports: @Sendable () async -> [PerfStoredReport]
  var send: @Sendable (_ id: String, _ server: OpenCodeServer) async -> PerfStoredReport?
  var fileURL: @Sendable (_ id: String) -> URL
}

nonisolated extension PerformanceRecorderClient: DependencyKey {
  static let liveValue = Self(
    start: { frameProbe, serverID in
      PerfRecording.start(options: PerfReport.Options(frameProbe: frameProbe), serverID: serverID)
    },
    stopAndSend: { server in
      guard let report = await PerfRecording.stop(reason: "user") else { return nil }
      guard let server else { return report }
      return await PerfUploader.upload(report.id, server: server) ?? report
    },
    status: { PerfRecording.status() },
    liveStatus: {
      AsyncStream { continuation in
        let task = Task.detached(priority: .utility) {
          while !Task.isCancelled {
            continuation.yield(PerfRecording.status())
            try? await Task.sleep(for: .seconds(1))
          }
          continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    },
    reports: { await Task.detached(priority: .utility) { PerfStore.live.reports() }.value },
    send: { id, server in await PerfUploader.upload(id, server: server) },
    fileURL: { PerfStore.live.reportURL($0) }
  )

  static let testValue = Self(
    start: { _, _ in },
    stopAndSend: { _ in nil },
    status: { nil },
    liveStatus: { AsyncStream { $0.finish() } },
    reports: { [] },
    send: { _, _ in nil },
    fileURL: { _ in URL(fileURLWithPath: "/dev/null") }
  )
}

nonisolated extension DependencyValues {
  var performanceRecorder: PerformanceRecorderClient {
    get { self[PerformanceRecorderClient.self] }
    set { self[PerformanceRecorderClient.self] = newValue }
  }
}
