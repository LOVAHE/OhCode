import QuartzCore
import Synchronization
import UIKit

nonisolated final class PerfMainMeter: @unchecked Sendable {
  static let stallNs: UInt64 = 100_000_000

  private struct Source {
    var kind: String
    var ticks = 0
    var hitches = 0
  }

  private struct LinkTiming {
    var last: CFTimeInterval
    var period: CFTimeInterval
  }

  private struct State {
    var second = 0
    var wakeups = 0
    var wokeInForeground = false
    var busyNs: UInt64 = 0
    var iterationStart: UInt64 = 0
    var actions = 0
    var sources: [String: Source] = [:]
    var links: [ObjectIdentifier: LinkTiming] = [:]
    var probeFrames = 0
    var probeHitches = 0
    var probeMaxFrameMs = 0.0
    var probeLast: CFTimeInterval = 0
    var probePeriod: CFTimeInterval = 0
    var screen = "unknown"
    var lastDeviceRead = -10
  }

  private let startNs: UInt64
  private let state = Mutex(State())
  private let names = Mutex<[Int: String]>([:])
  private let deliver: @Sendable (PerfSecond) -> Void
  private let stall: @Sendable (_ atMs: Double, _ durationMs: Double, _ screen: String) -> Void
  private let isBackground: @Sendable () -> Bool
  let device = Mutex(PerfDeviceState())
  private var observers: [CFRunLoopObserver] = []
  private var probe: CADisplayLink?

  init(
    startNs: UInt64,
    isBackground: @escaping @Sendable () -> Bool,
    deliver: @escaping @Sendable (PerfSecond) -> Void,
    stall: @escaping @Sendable (_ atMs: Double, _ durationMs: Double, _ screen: String) -> Void
  ) {
    self.startNs = startNs
    self.isBackground = isBackground
    self.deliver = deliver
    self.stall = stall
  }

  @MainActor
  func start(frameProbe: Bool) {
    let woke = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, Int.min) { [weak self] _, _ in
      self?.mainWoke()
    }
    let sleeping = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { [weak self] _, _ in
      self?.mainWillSleep()
    }
    for observer in [woke, sleeping].compactMap({ $0 }) {
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      observers.append(observer)
    }
    UIDevice.current.isBatteryMonitoringEnabled = true
    readDevice()
    if frameProbe {
      let link = CADisplayLink(target: PerfFrameProbeTarget(self), selector: #selector(PerfFrameProbeTarget.tick(_:)))
      link.add(to: .main, forMode: .common)
      probe = link
    }
  }

  @MainActor
  func stop() {
    for observer in observers {
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
      CFRunLoopObserverInvalidate(observer)
    }
    observers = []
    probe?.invalidate()
    probe = nil
    UIDevice.current.isBatteryMonitoringEnabled = false
    flush(now: PerfClock.now(), force: true)
  }

  @MainActor
  func setProbePaused(_ paused: Bool) {
    probe?.isPaused = paused
  }

  private func mainWoke() {
    let now = PerfClock.now()
    roll(now)
    let foreground = !isBackground()
    state.withLock {
      $0.wakeups += 1
      $0.iterationStart = now
      if foreground { $0.wokeInForeground = true }
    }
  }

  private func mainWillSleep() {
    let now = PerfClock.now()
    let busy: UInt64 = state.withLock { state in
      guard state.iterationStart > 0, now > state.iterationStart else { return 0 }
      let busy = now - state.iterationStart
      state.busyNs += busy
      state.iterationStart = 0
      return busy
    }
    guard busy >= Self.stallNs else { return }
    let screen = MainActor.assumeIsolated { VisibleScreen.current ?? "unknown" }
    stall(ms(now - busy), Double(busy) / 1e6, screen)
  }

  func actionReduced() {
    roll(PerfClock.now())
    state.withLock { $0.actions += 1 }
  }

  func redraw(_ source: StaticString, kind: StaticString) {
    let name = sourceName(source)
    roll(PerfClock.now())
    state.withLock { state in
      if state.sources[name] == nil { state.sources[name] = Source(kind: kind.description) }
      state.sources[name]!.ticks += 1
    }
  }

  @MainActor
  func displayLinkTick(_ link: CADisplayLink, source: String, kind: StaticString) {
    roll(PerfClock.now())
    let id = ObjectIdentifier(link)
    let timestamp = link.timestamp
    let period = link.targetTimestamp - link.timestamp
    state.withLock { state in
      if state.sources[source] == nil { state.sources[source] = Source(kind: kind.description) }
      state.sources[source]!.ticks += 1
      if let timing = state.links[id], timing.period > 0, timestamp - timing.last > timing.period * 1.5, timestamp - timing.last < 0.5 {
        state.sources[source]!.hitches += 1
      }
      if state.links.count > 256 { state.links.removeAll() }
      state.links[id] = LinkTiming(last: timestamp, period: period)
    }
  }

  @MainActor
  fileprivate func probeTick(_ link: CADisplayLink) {
    roll(PerfClock.now())
    let timestamp = link.timestamp
    let period = link.targetTimestamp - link.timestamp
    state.withLock { state in
      if state.probeLast > 0, state.probePeriod > 0, timestamp - state.probeLast < 0.5 {
        let frame = timestamp - state.probeLast
        state.probeFrames += 1
        state.probeMaxFrameMs = max(state.probeMaxFrameMs, frame * 1_000)
        if frame > state.probePeriod * 1.5 { state.probeHitches += 1 }
      }
      state.probeLast = timestamp
      state.probePeriod = period
    }
  }

  private func ms(_ uptime: UInt64) -> Double {
    Double(uptime > startNs ? uptime - startNs : 0) / 1e6
  }

  private func roll(_ now: UInt64) {
    flush(now: now, force: false)
  }

  private func flush(now: UInt64, force: Bool) {
    let second = Int(ms(now) / 1_000)
    let current = state.withLock { $0.second }
    guard force || second != current else { return }
    let screen: String
    if Thread.isMainThread {
      screen = MainActor.assumeIsolated { VisibleScreen.current ?? "unknown" }
      if second - state.withLock({ $0.lastDeviceRead }) >= 5 {
        MainActor.assumeIsolated { readDevice() }
        state.withLock { $0.lastDeviceRead = second }
      }
    } else {
      screen = state.withLock { $0.screen }
    }
    let backgroundNow = isBackground()
    let finished: PerfSecond? = state.withLock { state in
      guard force || state.second != second else { return nil }
      let background = backgroundNow && !state.wokeInForeground
      let hasActivity = state.wakeups > 0 || state.actions > 0 || !state.sources.isEmpty || state.probeFrames > 0
      let result = hasActivity ? PerfSecond(
        atMs: Double(state.second) * 1_000,
        screen: background ? "background" : state.screen,
        background: background,
        runLoopWakeups: state.wakeups,
        mainBusyMs: Double(state.busyNs) / 1e6,
        actions: state.actions,
        redraw: state.sources.map { (source: $0.key, kind: $0.value.kind, ticks: $0.value.ticks, hitches: $0.value.hitches) },
        probeFrames: state.probeFrames,
        probeHitches: state.probeHitches,
        probeMaxFrameMs: state.probeMaxFrameMs
      ) : nil
      state.second = second
      state.wakeups = 0
      state.wokeInForeground = false
      state.busyNs = 0
      state.actions = 0
      state.sources.removeAll(keepingCapacity: true)
      state.probeFrames = 0
      state.probeHitches = 0
      state.probeMaxFrameMs = 0
      state.screen = screen
      return result
    }
    if let finished { deliver(finished) }
  }

  @MainActor
  private func readDevice() {
    let device = UIDevice.current
    let level = device.batteryLevel
    let state: String = switch device.batteryState {
    case .charging: "charging"
    case .full: "full"
    case .unplugged: "unplugged"
    default: "unknown"
    }
    self.device.withLock { $0 = PerfDeviceState(batteryLevel: level >= 0 ? Double(level) : nil, batteryState: state) }
  }

  private func sourceName(_ source: StaticString) -> String {
    guard source.hasPointerRepresentation else { return source.description }
    let key = Int(bitPattern: source.utf8Start)
    if let cached = names.withLock({ $0[key] }) { return cached }
    let name = source.description
    names.withLock { $0[key] = name }
    return name
  }
}

private final class PerfFrameProbeTarget: NSObject {
  private weak var meter: PerfMainMeter?

  init(_ meter: PerfMainMeter) {
    self.meter = meter
  }

  @MainActor @objc func tick(_ link: CADisplayLink) {
    guard let meter else {
      link.invalidate()
      return
    }
    meter.probeTick(link)
  }
}
