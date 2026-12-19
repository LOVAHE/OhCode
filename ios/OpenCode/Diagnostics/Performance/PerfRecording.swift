import Foundation
import QuartzCore
import Synchronization
import UIKit

nonisolated enum PerfRecording {
  static let timeLimitSeconds: Double = 30 * 60
  static let sampleIntervalSeconds: Double = 5

  private static let active = Atomic<Bool>(false)
  private static let current = Mutex<PerfLiveSession?>(nil)

  @inline(__always) static var isOn: Bool { active.load(ordering: .relaxed) }

  @inline(__always) static func begin() -> UInt64? {
    isOn ? PerfClock.now() : nil
  }

  private static var session: PerfLiveSession? {
    isOn ? current.withLock { $0 } : nil
  }

  static func request(
    start: UInt64, method: String, path: String, url: URL?, status: Int?,
    requestBytes: Int, responseBytes: Int, attempt: Int, error: String?
  ) {
    guard let session else { return }
    let end = PerfClock.now()
    let route = PerfRedaction.route(path)
    guard route != PerfUploader.path else { return }
    let entry = PerfRequestEntry(
      t: (session.ms(start) * 10).rounded() / 10,
      durMs: (Double(end > start ? end - start : 0) / 1e5).rounded() / 10,
      method: method, route: route, query: PerfRedaction.query(url), status: status,
      reqBytes: requestBytes, respBytes: responseBytes, retry: max(0, attempt - 1),
      bg: session.isBackground, error: error
    )
    session.update { $0.add(request: entry) }
  }

  static func sseConnecting() {
    guard let session else { return }
    let ms = session.ms(PerfClock.now())
    let background = session.isBackground
    session.update {
      $0.aggregate.sseConnecting(at: ms)
      $0.aggregate.fire(source: "sse.connect", at: ms, background: background)
    }
  }

  static func sseConnected(status: Int) -> UInt64? {
    guard let session else { return nil }
    let now = PerfClock.now()
    session.update { $0.aggregate.sseConnected(at: session.ms(now), status: status) }
    return now
  }

  static func sseLine(_ line: String) {
    guard let session else { return }
    let ms = session.ms(PerfClock.now())
    let type: String?
    if line.hasPrefix("data:") {
      type = PerfRedaction.sseEventType(line)
    } else if line.hasPrefix(":") {
      type = nil
    } else {
      type = "other"
    }
    let background = session.isBackground
    session.update {
      $0.aggregate.sseLine(at: ms, bytes: line.utf8.count, type: type)
      if type == nil { $0.aggregate.fire(source: "sse.heartbeat", at: ms, background: background) }
    }
  }

  static func sseEnded(connectedAt: UInt64?, reason: String) {
    guard let session else { return }
    let now = PerfClock.now()
    let connectedMs = connectedAt.map { Double(now > $0 ? now - $0 : 0) / 1e6 }
    session.update { $0.aggregate.sseEnded(at: session.ms(now), connectedMs: connectedMs, reason: reason) }
  }

  static func sseEndReason(_ error: any Error, poolReset: Bool, watchdog: String?) -> String {
    if poolReset { return "poolReset" }
    if let watchdog { return "watchdog." + watchdog }
    if error is CancellationError || (error as? URLError)?.code == .cancelled { return "cancelled" }
    if let error = error as? OpenCodeClientError {
      if let status = error.statusCode { return "http.\(status)" }
      if let transport = error.transport { return "transport." + transport.rawValue }
      return "ended"
    }
    return "error." + DiagnosticsErrorCategory(error).description
  }

  static func action(_ action: Any, start: UInt64) {
    guard let session else { return }
    let reduced = PerfClock.now()
    let name = PerfRedaction.caseName(action)
    let named = PerfClock.now()
    let background = session.isBackground
    session.meter?.actionReduced()
    session.update {
      $0.aggregate.record(
        action: name, at: session.ms(start), durationMs: Double(reduced > start ? reduced - start : 0) / 1e6, background: background
      )
      $0.aggregate.reducerHookMs += Double(named - reduced) / 1e6
    }
  }

  static func redraw(_ source: StaticString, kind: StaticString = "timeline") {
    guard isOn else { return }
    session?.meter?.redraw(source, kind: kind)
  }

  @MainActor
  static func displayLinkTick(_ link: CADisplayLink, source: String, kind: StaticString = "displayLink") {
    guard isOn else { return }
    session?.meter?.displayLinkTick(link, source: source, kind: kind)
  }

  static func fire(_ source: String) {
    guard let session else { return }
    let ms = session.ms(PerfClock.now())
    let background = session.isBackground
    session.update { $0.aggregate.fire(source: source, at: ms, background: background) }
  }

  static func backgroundTaskEnded(_ name: String, began: UInt64) {
    guard let session else { return }
    let now = PerfClock.now()
    let background = session.isBackground
    let label = PerfRedaction.label(name)
    session.update {
      $0.aggregate.record(
        backgroundTask: label, endedAt: session.ms(now), durationMs: Double(now > began ? now - began : 0) / 1e6, background: background
      )
      $0.aggregate.fire(source: "backgroundTask", at: session.ms(began), background: background)
    }
  }

  static func metricKitReceived(_ payload: MetricKitPayload) {
    DispatchQueue.global(qos: .utility).async {
      PerfStore.live.add(metricKit: payload)
    }
  }

  @MainActor
  static func start(options: PerfReport.Options, serverID: String?) {
    guard !isOn else { return }
    let session = PerfLiveSession(options: options, serverID: serverID, store: .live)
    session.startRunning()
    current.withLock { $0 = session }
    active.store(true, ordering: .releasing)
    AppLog.app.notice("Performance recording started: frameProbe=\(options.frameProbe)")
  }

  static func stop(reason: String) async -> PerfStoredReport? {
    active.store(false, ordering: .releasing)
    let taken: PerfLiveSession? = current.withLock { value in
      let taken = value
      value = nil
      return taken
    }
    guard let session = taken else { return nil }
    await MainActor.run { session.stopRunning() }
    let report = await session.finish(reason: reason)
    AppLog.app.notice("Performance recording stopped: reason=\(reason) bytes=\(report?.bytes ?? 0)")
    PerfUploader.refreshPending()
    return report
  }

  static func status() -> PerfLiveStatus? {
    session?.status()
  }

  @MainActor
  static func launch() {
    Task.detached(priority: .utility) {
      let store = PerfStore.live
      if !isOn, let interrupted = store.loadActive() {
        _ = PerfLiveSession.save(
          meta: interrupted.meta, data: interrupted.data, durationMs: interrupted.data.aggregate.lastEventMs,
          reason: "interrupted", sampleIntervalMs: sampleIntervalSeconds * 1_000, store: store
        )
        store.clearActive()
      }
      PerfUploader.refreshPending(store: store)
      await PerfUploader.retryPending(store: store)
    }
    _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
      Task.detached(priority: .utility) { await PerfUploader.retryPending(foreground: true) }
    }
  }
}

nonisolated struct PerfLiveStatus: Equatable, Sendable {
  var startedAt: Date
  var elapsedSeconds: Double
  var requests: Int
  var sseLines: Int
  var actions: Int
  var stalls: Int
  var animatingSeconds: Int
  var wakeupsPerMinute: Double?
  var cpuPercent: Double?
  var frameProbe: Bool
}

nonisolated final class PerfLiveSession: @unchecked Sendable {
  let id = UUID().uuidString
  let startedAt = Date()
  let startNs = PerfClock.now()
  let options: PerfReport.Options
  let serverID: String?
  private let store: PerfStore
  private let data = Mutex(PerfRecordingData())
  private let background = Atomic<Bool>(false)
  private let lastPersistNs = Atomic<UInt64>(0)
  private let queue = DispatchQueue(label: "opencode.diagnostics.perf", qos: .utility)
  private(set) var meter: PerfMainMeter?
  private var tokens: [NSObjectProtocol] = []
  private var sampler: DispatchSourceTimer?
  private var samplerSuspended = false
  private var deadline: DispatchSourceTimer?
  private var lastReading: PerfProcessReading?
  private var persistedRequests = 0
  private var persistedEventMs = -1.0

  init(options: PerfReport.Options, serverID: String?, store: PerfStore) {
    self.options = options
    self.serverID = serverID
    self.store = store
  }

  var isBackground: Bool { background.load(ordering: .relaxed) }

  func ms(_ uptime: UInt64) -> Double {
    Double(uptime > startNs ? uptime - startNs : 0) / 1e6
  }

  func update(_ change: (inout PerfRecordingData) -> Void) {
    data.withLock { change(&$0) }
    guard isBackground else { return }
    let now = PerfClock.now()
    let last = lastPersistNs.load(ordering: .relaxed)
    if now &- last > 15_000_000_000, lastPersistNs.compareExchange(expected: last, desired: now, ordering: .relaxed).exchanged {
      queue.async { [self] in persist() }
    }
  }

  @MainActor
  func startRunning() {
    let meter = PerfMainMeter(
      startNs: startNs,
      isBackground: { [weak self] in self?.isBackground ?? false },
      deliver: { [weak self] second in self?.update { $0.aggregate.record(second: second) } },
      stall: { [weak self] atMs, durationMs, screen in
        guard let self else { return }
        let background = isBackground
        update { $0.aggregate.record(stallAt: atMs, durationMs: durationMs, screen: screen, background: background) }
      }
    )
    self.meter = meter
    let state = UIApplication.shared.applicationState
    background.store(state == .background, ordering: .relaxed)
    update { $0.aggregate.record(phase: state == .background ? "background" : state == .inactive ? "inactive" : "active", at: 0) }
    meter.start(frameProbe: options.frameProbe)
    observeLifecycle()
    queue.async { [self] in
      store.beginActive(PerfActiveMeta(id: id, startedAt: startedAt, options: options, serverID: serverID))
      lastReading = PerfProcessProbe.read()
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(
        deadline: .now() + PerfRecording.sampleIntervalSeconds,
        repeating: PerfRecording.sampleIntervalSeconds,
        leeway: .milliseconds(Int(PerfRecording.sampleIntervalSeconds * 500))
      )
      timer.setEventHandler { [weak self] in self?.tick() }
      sampler = timer
      if isBackground { samplerSuspended = true } else { timer.resume() }
      let limit = DispatchSource.makeTimerSource(queue: queue)
      limit.schedule(deadline: .now() + PerfRecording.timeLimitSeconds, leeway: .seconds(15))
      limit.setEventHandler { Task.detached { _ = await PerfRecording.stopAndSend(reason: "timeLimit") } }
      limit.resume()
      deadline = limit
    }
  }

  @MainActor
  func stopRunning() {
    for token in tokens { NotificationCenter.default.removeObserver(token) }
    tokens = []
    meter?.stop()
    queue.sync {
      if let sampler {
        if samplerSuspended { sampler.resume() }
        sampler.cancel()
      }
      sampler = nil
      deadline?.cancel()
      deadline = nil
    }
  }

  @MainActor
  private func observeLifecycle() {
    let center = NotificationCenter.default
    func on(_ name: Notification.Name, _ body: @escaping @Sendable () -> Void) {
      tokens.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in body() })
    }
    on(UIApplication.didBecomeActiveNotification) { [weak self] in
      self?.phase("active")
      Task { @MainActor [weak self] in self?.meter?.setProbePaused(false) }
    }
    on(UIApplication.willResignActiveNotification) { [weak self] in self?.phase("inactive") }
    on(UIApplication.didEnterBackgroundNotification) { [weak self] in
      guard let self else { return }
      phase("background")
      background.store(true, ordering: .relaxed)
      Task { @MainActor [weak self] in self?.meter?.setProbePaused(true) }
      queue.async { [self] in
        takeSample(background: false)
        if let sampler, !samplerSuspended {
          sampler.suspend()
          samplerSuspended = true
        }
        persist()
      }
    }
    on(UIApplication.willEnterForegroundNotification) { [weak self] in
      guard let self else { return }
      phase("foreground")
      background.store(false, ordering: .relaxed)
      queue.async { [self] in
        takeSample(background: true)
        if let sampler, samplerSuspended {
          sampler.resume()
          samplerSuspended = false
        }
        if ms(PerfClock.now()) >= PerfRecording.timeLimitSeconds * 1_000 {
          Task.detached { _ = await PerfRecording.stopAndSend(reason: "timeLimit") }
        }
      }
    }
    on(UIApplication.protectedDataWillBecomeUnavailableNotification) { [weak self] in self?.phase("locked") }
    on(UIApplication.protectedDataDidBecomeAvailableNotification) { [weak self] in self?.phase("unlocked") }
    on(UIApplication.willTerminateNotification) { [weak self] in
      guard let self else { return }
      phase("terminate")
      queue.sync { persist() }
    }
    on(.NSProcessInfoPowerStateDidChange) { [weak self] in
      self?.phase(ProcessInfo.processInfo.isLowPowerModeEnabled ? "lowPower.on" : "lowPower.off")
    }
    on(ProcessInfo.thermalStateDidChangeNotification) { [weak self] in
      self?.phase("thermal." + PerfProcessProbe.thermalName(ProcessInfo.processInfo.thermalState))
    }
  }

  private func phase(_ name: String) {
    let at = ms(PerfClock.now())
    update { $0.aggregate.record(phase: name, at: at) }
  }

  private func tick() {
    takeSample(background: isBackground)
    persist()
  }

  private func takeSample(background: Bool) {
    let began = PerfClock.now()
    let reading = PerfProcessProbe.read(now: began)
    guard let previous = lastReading else {
      lastReading = reading
      return
    }
    guard reading.uptimeNs > previous.uptimeNs + 500_000_000 else { return }
    lastReading = reading
    let device = meter?.device.withLock { $0 } ?? PerfDeviceState()
    let sample = PerfProcessProbe.sample(from: previous, to: reading, atMs: ms(reading.uptimeNs), device: device, background: background)
    let cost = Double(PerfClock.now() - began) / 1e6
    update {
      $0.aggregate.record(sample: sample)
      $0.aggregate.samplerMs += cost
    }
  }

  private func persist() {
    let began = PerfClock.now()
    lastPersistNs.store(began, ordering: .relaxed)
    let (aggregate, requests) = data.withLock { data -> (PerfAggregate, ArraySlice<PerfRequestEntry>) in
      (data.aggregate, data.requests[min(persistedRequests, data.requests.count)...])
    }
    guard aggregate.lastEventMs != persistedEventMs || !requests.isEmpty else { return }
    let bytes = store.persistActive(aggregate: aggregate, newRequests: requests)
    persistedRequests += requests.count
    persistedEventMs = aggregate.lastEventMs
    let cost = Double(PerfClock.now() - began) / 1e6
    data.withLock {
      $0.aggregate.persistMs += cost
      $0.aggregate.persistBytes += bytes
    }
  }

  func status() -> PerfLiveStatus {
    let now = PerfClock.now()
    return data.withLock { data in
      let samples = data.aggregate.samples.suffix(12)
      let span = samples.reduce(0) { $0 + $1.intervalMs }
      return PerfLiveStatus(
        startedAt: startedAt,
        elapsedSeconds: ms(now) / 1_000,
        requests: data.aggregate.routes.values.reduce(0) { $0 + $1.fires.count },
        sseLines: data.aggregate.sse.lines,
        actions: data.aggregate.actions.values.reduce(0) { $0 + $1.count },
        stalls: data.aggregate.stallCount,
        animatingSeconds: data.aggregate.screens.values.reduce(0) { $0 + $1.animatingSeconds },
        wakeupsPerMinute: span > 0 ? Double(samples.reduce(0) { $0 + $1.interruptWakeups + $1.timerWakeups }) / span * 60_000 : nil,
        cpuPercent: samples.last?.cpuPercent,
        frameProbe: options.frameProbe
      )
    }
  }

  func finish(reason: String) async -> PerfStoredReport? {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        takeSample(background: isBackground)
        let snapshot = data.withLock { $0 }
        let report = Self.save(
          meta: PerfActiveMeta(id: id, startedAt: startedAt, options: options, serverID: serverID),
          data: snapshot, durationMs: ms(PerfClock.now()), reason: reason,
          sampleIntervalMs: PerfRecording.sampleIntervalSeconds * 1_000, store: store
        )
        store.clearActive()
        continuation.resume(returning: report)
      }
    }
  }

  static func save(
    meta: PerfActiveMeta, data: PerfRecordingData, durationMs: Double, reason: String,
    sampleIntervalMs: Double, store: PerfStore
  ) -> PerfStoredReport {
    let metricKit = store.pendingMetricKit()
    let device = ProblemReportDevice.current
    let version = AppVersion.current
    let report = PerfReportBuilder.build(.init(
      id: meta.id,
      app: .init(version: version.version, build: version.build, commit: version.commit, distribution: device.distribution),
      device: .init(model: device.model, system: device.system),
      startedAt: meta.startedAt, durationMs: durationMs, endReason: reason, options: meta.options,
      sampleIntervalMs: sampleIntervalMs, data: data, metricKit: metricKit
    ))
    let encoded = PerfReportBuilder.encode(report)
    let entry = PerfStoredReport(
      id: meta.id, createdAt: Date(), startedAt: meta.startedAt, durationMs: report.durationMs,
      endReason: reason, bytes: encoded.count, status: .pending, serverID: meta.serverID
    )
    store.save(report: encoded, entry: entry)
    store.removeMetricKit(Set(metricKit.map(\.id)))
    return entry
  }
}

nonisolated extension PerfRecording {
  static func stopAndSend(reason: String) async -> PerfStoredReport? {
    guard let report = await stop(reason: reason) else { return nil }
    await PerfUploader.retryPending(force: true)
    return PerfStore.live.reports().first { $0.id == report.id } ?? report
  }
}
