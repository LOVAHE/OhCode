import Observation
import SwiftUI
import UIKit

/// The drawer's tunables (Developer Mode → Tuning Panel).
nonisolated enum DrawerTunables {
  static let cardOpenScale = Tunable<CGFloat>("drawer.card.openScale", "Card scale when open", default: 0.95, in: 0.85...1, step: 0.005)
  static let cardOmega = Tunable<CGFloat>("drawer.card.omega", "Card spring ω", default: 14, in: 8...40, step: 0.5)
  static let listParallax = Tunable<CGFloat>("drawer.list.parallax", "List parallax (× width)", default: 0.08, in: 0...0.3, step: 0.01)
  static let dimDark = Tunable<CGFloat>("drawer.dim.dark", "List dim (dark)", default: 0.7, in: 0...1, step: 0.02)
  static let dimLight = Tunable<CGFloat>("drawer.dim.light", "List dim (light)", default: 0.6, in: 0...1, step: 0.02)
  static let dimPower = Tunable<CGFloat>("drawer.dim.power", "List dim falloff power", default: 1.3, in: 0.5...3, step: 0.05)
  static let shortcutBlur = Tunable<CGFloat>("drawer.shortcuts.blur", "Shortcut exit blur", default: 6, in: 0...16, step: 0.5)
  static let shortcutScale = Tunable<CGFloat>("drawer.shortcuts.scale", "Shortcut exit scale", default: 0.96, in: 0.85...1.0, step: 0.01)
}

extension MotionRole {
  /// `UIView.transition(.transitionCrossDissolve)` on the role's curve
  /// (`Motion.reduced` under Reduce Motion): the view's old picture fades
  /// into its new one, for a pose or a whole list changing in place. For the
  /// eased roles (`swap`, `dim`, `reduced`); a spring cross-dissolves over
  /// its duration, eased in and out.
  @MainActor
  func crossDissolve(
    _ view: UIView,
    _ phase: MotionPhase = .enter,
    reduceMotion: Bool,
    changes: @escaping () -> Void,
    completion: ((Bool) -> Void)? = nil
  ) {
    let curve = curve(phase, reduceMotion: reduceMotion)
    let ease: UIView.AnimationOptions = if case .easeOut = curve { .curveEaseOut } else { .curveEaseInOut }
    UIView.transition(
      with: view,
      duration: curve.duration,
      options: [.transitionCrossDissolve, ease, .allowUserInteraction],
      animations: changes,
      completion: completion
    )
  }
}

extension UIViewController {
  /// A pose change that would move under Reduce Motion lands at once under
  /// a cross-fade instead (`Motion.reduced`); unanimated, or off screen, it
  /// simply lands.
  func crossFadesUnderReduceMotion(_ animated: Bool, _ changes: @escaping () -> Void) {
    guard animated, viewIfLoaded?.window != nil else { return changes() }
    Motion.reduced.crossDissolve(view, reduceMotion: true, changes: changes)
  }
}

/// Inputs driving the drawer's `Catch Up` shortcut presence.
nonisolated struct DrawerShortcutInputs: Equatable, Sendable {
  var showsCatchUp: Bool
  var catchUpCount: Int
  /// Catch Up just finished with nothing left (`CatchUpFinish.swift`):
  /// that finish's identity, so the row plays each finish once.
  var catchUpFinish: Int?
  var canMarkAllRead: Bool
  var searchIsEmpty: Bool
  var serverID: String
  var isDrawerVisible: Bool
  var reducedMotion: Bool
}

/// One shortcut row's `PresenceGate` + analytical `SpringSolver` (`0...1`),
/// opening on `Motion.layout` and closing on `Motion.collapse`, keeping the
/// row mounted while its height and insets collapse to zero and preserving
/// velocity across mid-flight reversals.
nonisolated struct DrawerShortcutSlot: Equatable, Sendable {
  var gate: PresenceGate
  var solver: SpringSolver
  var generation: Int?
  var delayRemaining: CGFloat = 0

  init(isOpen: Bool = false) {
    let initial: CGFloat = isOpen ? 1 : 0
    self.gate = PresenceGate(isOpen: isOpen)
    self.solver = SpringSolver(.layout, value: initial, target: initial, positionEpsilon: 0.004, velocityEpsilon: 0.04)
    self.generation = nil
  }

  var isMounted: Bool { gate.isMounted }
  var wantsOpen: Bool { gate.wantsOpen }
  var progress: CGFloat { min(1, max(0, solver.value)) }
  var isSettled: Bool {
    delayRemaining <= 0 && solver.isSettled && (gate.wantsOpen || !gate.isMounted)
  }

  func needsSnap(to open: Bool) -> Bool {
    gate.wantsOpen != open || gate.isMounted != open || !isSettled
  }

  func needsRetarget(to open: Bool) -> Bool {
    open != gate.wantsOpen || (open && !gate.isPresented)
  }

  mutating func snap(to open: Bool) {
    gate = PresenceGate(isOpen: open)
    let value: CGFloat = open ? 1 : 0
    solver = SpringSolver(.layout, value: value, target: value, positionEpsilon: 0.004, velocityEpsilon: 0.04)
    generation = nil
    delayRemaining = 0
  }

  mutating func retarget(to open: Bool, delay: CGFloat = 0, reducedMotion: Bool) {
    guard open != gate.wantsOpen || (open && !gate.isPresented) else { return }
    if let gen = gate.request(open) {
      generation = gen
    } else if let gen = gate.beginAnimation(to: open) {
      generation = gen
    }
    delayRemaining = max(0, delay)
    solver.retarget(to: open ? 1 : 0, role: .layout, open ? .enter : .exit, reduceMotion: reducedMotion)
  }

  mutating func step(dt: CGFloat) -> Bool {
    if delayRemaining > 0 {
      delayRemaining = max(0, delayRemaining - dt)
      return false
    }
    let result = solver.step(dt: dt, snapWhenSettled: true)
    if result.isSettled {
      if let gen = generation {
        gate.complete(generation: gen)
        generation = nil
      } else if !gate.wantsOpen, gate.isMounted {
        gate.complete(generation: gate.generation)
        if gate.isMounted {
          gate = PresenceGate(isOpen: false)
        }
      }
    }
    return isSettled
  }
}

/// Steps `Catch Up` on a 120 Hz `MotionDisplayLink` so its height, insets,
/// scale, and blur move on one spring with the session rows below it.
@MainActor @Observable
final class DrawerShortcutMotion {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  var catchUp = DrawerShortcutSlot()
  @ObservationIgnored var displayedCatchUpCount = 1
  @ObservationIgnored var displayedCanMarkAllRead = false
  /// When the drawer first showed Catch Up finished (virtual reference
  /// time): the row's clock, kept until new unread puts the count back.
  private(set) var finishStart: TimeInterval?
  /// The finish the row has played. Search, a hidden drawer, or the row
  /// folding and coming back resume its clock and never start it again.
  @ObservationIgnored private(set) var playedFinish: Int?

  @ObservationIgnored private var displayLink: MotionDisplayLink?
  @ObservationIgnored private var hasSyncedInitial = false
  @ObservationIgnored private var lastServerID: String?
  @ObservationIgnored private var lastSearchEmpty = true

  init() {
    displayLink = MotionDisplayLink(surface: "drawer.shortcuts") { [weak self] tick in
      guard let self else { return .stop }
      return self.step(dt: tick.dt)
    }
  }

  var isRunning: Bool { displayLink?.isRunning ?? false }

  func drawerDidHide() {
    displayLink?.stop()
    snapCatchUp(to: catchUp.wantsOpen)
  }

  private func snapCatchUp(to wantsCatchUp: Bool) {
    guard catchUp.needsSnap(to: wantsCatchUp) else { return }
    var still = Transaction(animation: nil)
    still.disablesAnimations = true
    withTransaction(still) { catchUp.snap(to: wantsCatchUp) }
  }

  /// The finished row arrives in place with the drawer (Catch Up kept it
  /// hidden) and starts its clock once per finish; new unread puts the
  /// plain row back.
  private func syncFinish(_ inputs: DrawerShortcutInputs, wantsCatchUp: Bool) {
    guard let finish = inputs.catchUpFinish else {
      if inputs.catchUpCount > 0 { finishStart = nil }
      return
    }
    guard finish != playedFinish, wantsCatchUp, inputs.isDrawerVisible else { return }
    playedFinish = finish
    var still = Transaction(animation: nil)
    still.disablesAnimations = true
    withTransaction(still) {
      if catchUp.needsSnap(to: true) { catchUp.snap(to: true) }
      finishStart = AnimationTimeScale.shared.referenceNow()
    }
  }

  func isCatchUpMounted(fallback: Bool) -> Bool {
    hasSyncedInitial ? catchUp.isMounted : fallback
  }

  func catchUpProgress(fallback: Bool) -> CGFloat {
    hasSyncedInitial ? catchUp.progress : (fallback ? 1 : 0)
  }

  func catchUpWantsOpen(fallback: Bool) -> Bool {
    hasSyncedInitial ? catchUp.wantsOpen : fallback
  }

  func sync(_ inputs: DrawerShortcutInputs) {
    if inputs.catchUpCount > 0 {
      displayedCatchUpCount = inputs.catchUpCount
      displayedCanMarkAllRead = inputs.canMarkAllRead
    } else {
      displayedCanMarkAllRead = false
    }
    let wantsCatchUp = inputs.searchIsEmpty && inputs.showsCatchUp
    syncFinish(inputs, wantsCatchUp: wantsCatchUp)
    if !hasSyncedInitial || inputs.serverID != lastServerID || inputs.searchIsEmpty != lastSearchEmpty {
      hasSyncedInitial = true
      lastServerID = inputs.serverID
      lastSearchEmpty = inputs.searchIsEmpty
      displayLink?.stop()
      snapCatchUp(to: wantsCatchUp)
      return
    }
    guard inputs.isDrawerVisible else {
      displayLink?.stop()
      snapCatchUp(to: wantsCatchUp)
      return
    }
    if catchUp.needsRetarget(to: wantsCatchUp) {
      var still = Transaction(animation: nil)
      still.disablesAnimations = true
      withTransaction(still) {
        catchUp.retarget(to: wantsCatchUp, delay: 0, reducedMotion: inputs.reducedMotion)
      }
    }
    if !catchUp.isSettled {
      displayLink?.start()
    } else {
      displayLink?.stop()
    }
  }

  private func step(dt: CGFloat) -> MotionDisplayLink.Action {
    var still = Transaction(animation: nil)
    still.disablesAnimations = true
    return withTransaction(still) {
      catchUp.step(dt: dt) ? .stop : .continue
    }
  }
}

/// The drawer's settle on `Motion.release`: a critically damped spring (no
/// bounce) stepped by the display link from the finger's release velocity.
/// On `Motion.release` it arrives (within a point of the edge) about 0.28 s
/// from rest across the whole drawer and sooner from a flick or a short way,
/// then settles a few frames later. The page stack, Settings and the
/// browser's back swipes settle on that (`BackSwipeSpring`). The drawer's
/// card runs slower and heavier (`DrawerTunables.cardOmega`) and lands a
/// flick softly: a release faster than its spring would take decays into
/// the edge instead of stopping on it.
nonisolated struct DrawerSpring: Equatable {
  enum Event: Equatable {
    /// First within `arrivalTolerance` of the edge: what the eye reads as
    /// shut or open. Haptics play earlier, when the release commits.
    case arrived
    /// At rest on the edge; the spring is done.
    case settled
  }

  var position: CGFloat
  /// Points per second.
  var velocity: CGFloat
  let target: CGFloat
  /// Where the card can be: the drawer's two edges. The target is one of
  /// them, so the spring never leaves it.
  let bounds: ClosedRange<CGFloat>
  let omega: CGFloat
  private(set) var hasArrived = false

  /// `Motion.release`'s natural frequency (`Motion.releaseOmega`): from
  /// rest, 330 pt arrives in about 0.28 s.
  static var omega: CGFloat { Motion.release.curve().springParameters.omega }
  static let arrivalTolerance: CGFloat = 1
  static let maxLandingOmega: CGFloat = 60

  init(
    position: CGFloat,
    velocity: CGFloat,
    target: CGFloat,
    bounds: ClosedRange<CGFloat>,
    omega: CGFloat = DrawerSpring.omega,
    landsSoftly: Bool = false
  ) {
    self.bounds = bounds
    let position = min(max(position, bounds.lowerBound), bounds.upperBound)
    let target = min(max(target, bounds.lowerBound), bounds.upperBound)
    self.position = position
    self.velocity = velocity
    self.target = target
    self.omega = landsSoftly ? Self.landingOmega(omega, distance: target - position, velocity: velocity) : omega
  }

  static func landingOmega(_ omega: CGFloat, distance: CGFloat, velocity: CGFloat) -> CGFloat {
    guard distance != 0, velocity * distance > 0 else { return omega }
    return min(max(omega, abs(velocity) / abs(distance)), max(omega, maxLandingOmega))
  }

  /// Advances `dt` seconds with the exact critically damped solution, so a
  /// long frame never overshoots or goes unstable. The drawer stops at its
  /// edge rather than passing it.
  mutating func step(_ dt: CGFloat) -> [Event] {
    var events: [Event] = []
    let x0 = position - target
    let evaluated = SpringSolver.evaluate(
      from: position,
      to: target,
      initialVelocity: velocity,
      omega: omega,
      zeta: 1,
      elapsed: dt
    )
    var x = evaluated.value - target
    var v = evaluated.velocity
    if (x0 != 0 && x * x0 < 0) || !bounds.contains(target + x) {
      // A hard flick reaches the edge before the spring would, or a release
      // right at the edge still moves outwards: stop on the edge.
      x = 0
      v = 0
    }
    position = target + x
    velocity = v
    if !hasArrived, abs(x) <= Self.arrivalTolerance {
      hasArrived = true
      events.append(.arrived)
    }
    if hasArrived, abs(x) < 0.25, abs(v) < 8 {
      position = target
      velocity = 0
      events.append(.settled)
    }
    return events
  }
}

/// Mutes the session card while the drawer is open. Its alpha is the
/// drawer's progress, so it follows the drag and the settle exactly.
enum DrawerScrim {
  /// Light darkens the white card toward grey. A black scrim would vanish on
  /// the black dark-mode card, so dark mode blends toward grey instead:
  /// the background lifts off the black drawer and the text recedes.
  static let color = UIColor { traits in
    let highContrast = traits.accessibilityContrast == .high
    if traits.userInterfaceStyle == .dark {
      return UIColor(white: 0.24, alpha: highContrast ? 0.7 : 0.6)
    }
    return UIColor(white: 0, alpha: highContrast ? 0.45 : 0.32)
  }

  static let drawerColor = UIColor { traits in
    let highContrast = traits.accessibilityContrast == .high
    if traits.userInterfaceStyle == .dark {
      return UIColor(white: 0.24, alpha: highContrast ? 0.76 : 0.68)
    }
    return UIColor(white: 0, alpha: highContrast ? 0.58 : 0.48)
  }
}

/// The drawer list under the card is darker the more shut it is, and
/// clears a little faster than linearly as the card slides away.
nonisolated enum DrawerDim {
  static func alpha(progress: CGFloat, maximum: CGFloat) -> CGFloat {
    let closed = 1 - min(max(progress, 0), 1)
    return maximum * pow(closed, DrawerTunables.dimPower.value)
  }

  /// Black over the list when the drawer is shut. A black dark-mode list
  /// only shows it in its text, so dark goes a little deeper.
  static let color = UIColor.black
  static func maximum(for traits: UITraitCollection) -> CGFloat {
    traits.userInterfaceStyle == .dark ? DrawerTunables.dimDark.value : DrawerTunables.dimLight.value
  }
}

/// The card shrinks a little about its center as it slides aside, on the
/// same progress as the finger and spring, while the list beneath stays put
/// at full size. Its shut pose is exactly its normal layout.
nonisolated enum DrawerParallax {
  static func transform(progress: CGFloat, width: CGFloat, reducedMotion: Bool) -> CGAffineTransform {
    guard !reducedMotion else { return .identity }
    let closed = 1 - min(max(progress, 0), 1)
    let shift = -closed * width * DrawerTunables.listParallax.value
    return shift == 0 ? .identity : CGAffineTransform(translationX: shift, y: 0)
  }
}

nonisolated enum DrawerCardScale {
  static func scale(progress: CGFloat, reducedMotion: Bool) -> CGFloat {
    guard !reducedMotion else { return 1 }
    let openScale = DrawerTunables.cardOpenScale.value
    return 1 - (1 - openScale) * min(max(progress, 0), 1)
  }

  static func transform(offset: CGFloat, scale: CGFloat) -> CGAffineTransform {
    let slide = CGAffineTransform(translationX: offset, y: 0)
    return scale == 1 ? slide : slide.scaledBy(x: scale, y: scale)
  }
}

/// The session card's corners while the drawer moves: the display's own
/// corner radius from the first frame of a drag or an opening until the
/// card settles shut, so the card reads as the screen sliding aside rather
/// than a shape that grows its corners. There's no public API for the
/// display's radius, so it comes from the screen's size in points, with a
/// conservative fallback for unlisted devices that have a home indicator.
nonisolated enum DrawerCorner {
  static func radius(isMoving: Bool, offset: CGFloat, display: CGFloat) -> CGFloat {
    isMoving || offset > 0 ? display : 0
  }

  /// `size` in points, either orientation.
  static func displayRadius(screen size: CGSize, hasHomeIndicator: Bool, idiom: UIUserInterfaceIdiom) -> CGFloat {
    guard hasHomeIndicator else { return 0 }
    if idiom == .pad { return 18 }
    let key = "\(Int(min(size.width, size.height)))x\(Int(max(size.width, size.height)))"
    return phoneRadii[key] ?? 39
  }

  private static let phoneRadii: [String: CGFloat] = [
    "375x812": 39,     // X, XS, 11 Pro; 12 and 13 mini report 375×812 zoomed
    "360x780": 44,     // 12 mini, 13 mini
    "414x896": 41.5,   // XR, 11, XS Max, 11 Pro Max
    "390x844": 47.33,  // 12, 13, 14, 16e
    "428x926": 53.33,  // 12 and 13 Pro Max, 14 Plus
    "393x852": 55,     // 14 Pro, 15, 15 Pro, 16
    "430x932": 55,     // 14 Pro Max, 15 Plus, 15 Pro Max, 16 Plus
    "402x874": 62,     // 16 Pro, 17, 17 Pro
    "420x912": 62,     // Air
    "440x956": 62,     // 16 Pro Max, 17 Pro Max
  ]
}
