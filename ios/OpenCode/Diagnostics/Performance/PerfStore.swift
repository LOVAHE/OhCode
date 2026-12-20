import Foundation
import Synchronization

nonisolated struct PerfStoredReport: Codable, Equatable, Identifiable, Sendable {
  enum Status: String, Codable, Equatable, Sendable {
    case pending
    case sent
    case localOnly
  }

  var id: String
  var createdAt: Date
  var startedAt: Date
  var durationMs: Double
  var endReason: String
  var bytes: Int
  var status: Status
  var serverID: String?
  var gatewayID: String?
  var attempts = 0
  var lastAttemptAt: Date?
  var lastError: String?
  var lastStatus: Int?

  var isTooLarge: Bool { lastStatus == 413 || lastError == "HTTP 413" }

  var canSend: Bool {
    status == .pending || (status == .localOnly && !isTooLarge)
  }
}

nonisolated struct PerfActiveMeta: Codable, Equatable, Sendable {
  var id: String
  var startedAt: Date
  var options: PerfReport.Options
  var serverID: String?
}

nonisolated final class PerfStore: @unchecked Sendable {
  static let maxReports = 10
  static let maxMetricKitPayloads = 20
  static let maxMetricKitBytes = 3 * 1_024 * 1_024

  let directory: URL
  private let lock = NSLock()
  private let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }()
  private let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }()

  init(directory: URL) {
    self.directory = directory
  }

  static let live = PerfStore(
    directory: .applicationSupportDirectory
      .appending(component: "OpenCode", directoryHint: .isDirectory)
      .appending(component: "Diagnostics", directoryHint: .isDirectory)
      .appending(component: "Performance", directoryHint: .isDirectory)
  )

  private var activeDirectory: URL { directory.appending(component: "active", directoryHint: .isDirectory) }
  private var metaURL: URL { activeDirectory.appending(component: "meta.json") }
  private var aggregateURL: URL { activeDirectory.appending(component: "aggregate.json") }
  private var requestsURL: URL { activeDirectory.appending(component: "requests.jsonl") }
  private var reportsDirectory: URL { directory.appending(component: "reports", directoryHint: .isDirectory) }
  private var indexURL: URL { reportsDirectory.appending(component: "index.json") }
  private var metricKitURL: URL { directory.appending(component: "metrickit-inbox.json") }

  func beginActive(_ meta: PerfActiveMeta) {
    lock.withLock {
      clearActiveLocked()
      ensure(activeDirectory)
      write(meta, to: metaURL)
      FileManager.default.createFile(atPath: requestsURL.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }
  }

  @discardableResult
  func persistActive(aggregate: PerfAggregate, newRequests: ArraySlice<PerfRequestEntry>) -> Int {
    lock.withLock {
      guard FileManager.default.fileExists(atPath: metaURL.path) else { return 0 }
      var written = 0
      if let data = try? encoder.encode(aggregate), writeData(data, to: aggregateURL) {
        written += data.count
      }
      if !newRequests.isEmpty {
        var lines = Data()
        for entry in newRequests {
          if let line = try? encoder.encode(entry) {
            lines.append(line)
            lines.append(0x0A)
          }
        }
        if append(lines, to: requestsURL) { written += lines.count }
      }
      return written
    }
  }

  func loadActive() -> (meta: PerfActiveMeta, data: PerfRecordingData)? {
    lock.withLock {
      guard let meta: PerfActiveMeta = read(metaURL) else { return nil }
      var data = PerfRecordingData()
      if let aggregate: PerfAggregate = read(aggregateURL) { data.aggregate = aggregate }
      if let contents = try? Data(contentsOf: requestsURL) {
        for line in contents.split(separator: 0x0A) {
          guard let entry = try? decoder.decode(PerfRequestEntry.self, from: line) else { continue }
          if data.requests.count < PerfRecordingData.maxRequests { data.requests.append(entry) } else { data.requestsDropped += 1 }
        }
      }
      return (meta, data)
    }
  }

  var hasActive: Bool {
    lock.withLock { FileManager.default.fileExists(atPath: metaURL.path) }
  }

  func clearActive() {
    lock.withLock { clearActiveLocked() }
  }

  private func clearActiveLocked() {
    for url in [metaURL, aggregateURL, requestsURL] {
      remove(url)
    }
    remove(activeDirectory)
  }

  func save(report data: Data, entry: PerfStoredReport) {
    lock.withLock {
      ensure(reportsDirectory)
      guard writeData(data, to: reportURL(entry.id)) else { return }
      var index = readIndex()
      index.removeAll { $0.id == entry.id }
      index.append(entry)
      prune(&index)
      write(index, to: indexURL)
    }
  }

  func clearReports() {
    lock.withLock {
      remove(reportsDirectory)
      remove(metricKitURL)
    }
  }

  func reports() -> [PerfStoredReport] {
    lock.withLock { readIndex().sorted { $0.createdAt > $1.createdAt } }
  }

  func update(_ id: String, _ change: (inout PerfStoredReport) -> Void) -> PerfStoredReport? {
    lock.withLock {
      var index = readIndex()
      guard let position = index.firstIndex(where: { $0.id == id }) else { return nil }
      change(&index[position])
      write(index, to: indexURL)
      return index[position]
    }
  }

  func reportData(_ id: String) -> Data? {
    lock.withLock { try? Data(contentsOf: reportURL(id)) }
  }

  func reportURL(_ id: String) -> URL {
    reportsDirectory.appending(component: "\(PerfRedaction.label(id)).json")
  }

  private func prune(_ index: inout [PerfStoredReport]) {
    while index.count > Self.maxReports {
      let ordered = index.sorted { lhs, rhs in
        let lhsPending = lhs.status == .pending, rhsPending = rhs.status == .pending
        return lhsPending != rhsPending ? !lhsPending : lhs.createdAt < rhs.createdAt
      }
      guard let oldest = ordered.first else { return }
      remove(reportURL(oldest.id))
      index.removeAll { $0.id == oldest.id }
    }
  }

  private func readIndex() -> [PerfStoredReport] {
    read(indexURL) ?? []
  }

  func add(metricKit payload: MetricKitPayload) {
    lock.withLock {
      var payloads: [MetricKitPayload] = read(metricKitURL) ?? []
      guard !payloads.contains(where: { $0.id == payload.id }) else { return }
      payloads.append(MetricKitStore.boundedSinglePayload(payload, maxBytes: MetricKitStore.defaultMaximumSinglePayloadBytes))
      if payloads.count > Self.maxMetricKitPayloads { payloads.removeFirst(payloads.count - Self.maxMetricKitPayloads) }
      while payloads.count > 1, payloads.reduce(0, { $0 + $1.byteCount }) > Self.maxMetricKitBytes { payloads.removeFirst() }
      ensure(directory)
      write(payloads, to: metricKitURL)
    }
  }

  func pendingMetricKit() -> [MetricKitPayload] {
    lock.withLock { read(metricKitURL) ?? [] }
  }

  func removeMetricKit(_ ids: Set<UUID>) {
    guard !ids.isEmpty else { return }
    lock.withLock {
      guard let payloads: [MetricKitPayload] = read(metricKitURL) else { return }
      let remaining = payloads.filter { !ids.contains($0.id) }
      if remaining.isEmpty {
        remove(metricKitURL)
      } else {
        write(remaining, to: metricKitURL)
      }
    }
  }

  private func ensure(_ url: URL) {
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
      AppLog.app.error("Performance store: creating \(url.lastPathComponent) failed: \(OpenCodeClient.logDescription(error))")
    }
  }

  private func write(_ value: some Encodable, to url: URL) {
    guard let data = try? encoder.encode(value) else { return }
    writeData(data, to: url)
  }

  @discardableResult
  private func writeData(_ data: Data, to url: URL) -> Bool {
    do {
      try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      return true
    } catch {
      AppLog.app.error("Performance store: writing \(url.lastPathComponent) failed: \(OpenCodeClient.logDescription(error))")
      return false
    }
  }

  private func append(_ data: Data, to url: URL) -> Bool {
    do {
      let handle = try FileHandle(forWritingTo: url)
      defer { try? handle.close() }
      _ = try handle.seekToEnd()
      try handle.write(contentsOf: data)
      return true
    } catch {
      AppLog.app.error("Performance store: appending to \(url.lastPathComponent) failed: \(OpenCodeClient.logDescription(error))")
      return false
    }
  }

  private func remove(_ url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      AppLog.app.error("Performance store: removing \(url.lastPathComponent) failed: \(OpenCodeClient.logDescription(error))")
    }
  }

  private func read<Value: Decodable>(_ url: URL) -> Value? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? decoder.decode(Value.self, from: data)
  }
}
