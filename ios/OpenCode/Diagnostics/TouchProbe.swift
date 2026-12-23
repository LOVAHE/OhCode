import Dependencies
import Foundation
import UIKit

nonisolated enum TouchProbeFormat {
  static let maximumRecognizers = 64

  /// `_UIHostingView<ModifiedContent<…>>` → `_UIHostingView<SessionView>` when
  /// the root names a screen, otherwise `_UIHostingView`; module prefixes go.
  static func typeName(_ name: String) -> String {
    let base = name.split(separator: "<", maxSplits: 1).first.map(String.init) ?? name
    let short = base.split(separator: ".").last.map(String.init) ?? base
    if name.contains("<SessionView>") { return short + "<SessionView>" }
    return short
  }

  static func frame(_ rect: CGRect) -> String {
    String(format: "(%.0f,%.0f %.0fx%.0f)", rect.minX, rect.minY, rect.width, rect.height)
  }

  static func point(_ point: CGPoint) -> String {
    String(format: "(%.0f,%.0f)", point.x, point.y)
  }

  static func stateName(_ state: UIGestureRecognizer.State) -> String {
    switch state {
    case .possible: "possible"
    case .began: "began"
    case .changed: "changed"
    case .ended: "ended"
    case .cancelled: "cancelled"
    case .failed: "failed"
    @unknown default: "unknown"
    }
  }
}

/// A token bucket: `capacity` touches at once, then `perSecond`.
nonisolated struct TouchProbeThrottle: Equatable, Sendable {
  var capacity: Double = 30
  var perSecond: Double = 1
  private(set) var tokens: Double = 30
  private(set) var last: TimeInterval?
  /// Touches refused since the last one taken.
  private(set) var dropped = 0

  init(capacity: Double = 30, perSecond: Double = 1) {
    self.capacity = capacity
    self.perSecond = perSecond
    tokens = capacity
  }

  /// Whether a touch at `now` is recorded; on success, how many were dropped before it.
  /// Expensive exclusions run only when the bucket has room; exempt touches
  /// do not consume a token or clear the dropped count.
  mutating func take(now: TimeInterval, unless excluded: () -> Bool = { false }) -> Int? {
    if let last { tokens = min(capacity, tokens + max(0, now - last) * perSecond) }
    last = now
    guard tokens >= 1 else {
      dropped += 1
      return nil
    }
    guard !excluded() else { return nil }
    tokens -= 1
    defer { dropped = 0 }
    return dropped
  }
}

@MainActor
enum TouchProbe {
  static var isAvailable: Bool { InternalBuild.isEnabled && !isTesting }

  static func start() {
    guard isAvailable else { return }
    TouchProbeRuntime.shared.install()
  }

  static func registerTranscript(_ controller: TranscriptListViewController) {
    TouchProbeRuntime.shared.safety.register(controller)
  }

  /// A transcript's page or session changed: catchers the safety net
  /// released over the old one take touches again, and the touch-recovery
  /// sampler watches the switch settle.
  static func transcriptPageChanged(reason: String) {
    let safety = TouchProbeRuntime.shared.safety
    safety.restoreCatchers(reason: reason)
    safety.touchRecovery.arm()
  }
}

@MainActor
private final class TouchProbeRuntime: NSObject, UIGestureRecognizerDelegate {
  fileprivate static let shared = TouchProbeRuntime()

  private var recognizers: [ObjectIdentifier: TouchProbeRecognizer] = [:]
  private var observers: [NSObjectProtocol] = []
  let safety = TranscriptTouchSafety()

  var isInstalled: Bool { !observers.isEmpty }

  func install() {
    guard !isInstalled else { return }
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main) { [weak self] note in
        guard let window = note.object as? UIWindow else { return }
        MainActor.assumeIsolated { self?.attach(to: window) }
      },
    ]
    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
      scene.windows.forEach(attach)
    }
    AppLog.app.notice("transcript_touch_watch installed")
  }

  private func attach(to window: UIWindow) {
    recognizers = recognizers.filter { $0.value.view != nil }
    let id = ObjectIdentifier(window)
    guard recognizers[id]?.view !== window else { return }
    let recognizer = TouchProbeRecognizer(runtime: self)
    recognizer.cancelsTouchesInView = false
    recognizer.delaysTouchesBegan = false
    recognizer.delaysTouchesEnded = false
    recognizer.delegate = self
    window.addGestureRecognizer(recognizer)
    recognizers[id] = recognizer
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    true
  }

  fileprivate func began(at point: CGPoint, hit: UIView?, in window: UIWindow, time: TimeInterval, recognizers: [UIGestureRecognizer]?) -> Bool {
    safety.began(at: point, hit: hit, in: window, time: time, recognizers: recognizers)
  }

  fileprivate func moved(_ touch: UITouch, in window: UIWindow) -> Bool {
    safety.moved(to: touch.location(in: window), in: window, recognizers: touch.gestureRecognizers?.filter { !($0 is TouchProbeRecognizer) })
  }

  fileprivate func ended(at point: CGPoint?, in window: UIWindow, cancelled: Bool, time: TimeInterval) {
    safety.ended(at: point, in: window, cancelled: cancelled, time: time)
  }
}

/// Never recognizes and never delays or cancels touches; it only watches.
@MainActor
private final class TouchProbeRecognizer: UIGestureRecognizer {
  private weak var runtime: TouchProbeRuntime?
  private var following = false

  init(runtime: TouchProbeRuntime) {
    self.runtime = runtime
    super.init(target: nil, action: nil)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesBegan(touches, with: event)
    guard numberOfTouches == 1, let touch = touches.first, let window = view as? UIWindow else {
      // A second finger makes it a pinch or a two-finger gesture, not a drag.
      if following, let window = view as? UIWindow { runtime?.ended(at: nil, in: window, cancelled: true, time: event.timestamp) }
      following = false
      state = .failed
      return
    }
    following = runtime?.began(
      at: touch.location(in: window), hit: touch.view, in: window, time: touch.timestamp,
      recognizers: touch.gestureRecognizers?.filter { !($0 is TouchProbeRecognizer) }
    ) == true
    if !following { state = .failed }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesMoved(touches, with: event)
    guard following, let touch = touches.first, let window = view as? UIWindow else { return }
    // A touch nothing follows any more (a scroll the list took) leaves
    // every gesture's arbitration for the rest of its moves.
    if runtime?.moved(touch, in: window) != true {
      following = false
      state = .failed
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    finish(touches, event: event, cancelled: false)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesCancelled(touches, with: event)
    finish(touches, event: event, cancelled: true)
  }

  override func reset() {
    super.reset()
    following = false
  }

  private func finish(_ touches: Set<UITouch>, event: UIEvent, cancelled: Bool) {
    if following, let window = view as? UIWindow {
      runtime?.ended(at: touches.first?.location(in: window), in: window, cancelled: cancelled, time: touches.first?.timestamp ?? event.timestamp)
    }
    following = false
    state = .failed
  }
}
