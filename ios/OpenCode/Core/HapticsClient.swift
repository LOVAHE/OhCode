import AVFoundation
import ComposableArchitecture
import os
import SwiftUI
import UIKit

/// Every haptic the app plays, named by what it means. `feedback` is the one
/// place that says how each feels; reducers play them through `HapticsClient`
/// and views through `.haptic(_:trigger:)`.
///
/// Haptics confirm what the finger did: a control acting, a choice changing,
/// a commit, a backing out, or a drag crossing the point where letting go
/// acts. Copies play `.tap`. Navigation (opening a sheet, a session,
/// scrolling, Jump to latest; opening the session sheet from the title is
/// the exception and taps) and closing a menu or panel stay quiet, like
/// the system's own. Requests and notices that arrive in the background
/// play nothing. Haptics aren't motion, so
/// they play under Reduce Motion; the system's System Haptics switch
/// silences the generators.
nonisolated enum Haptic: String, CaseIterable, Sendable {
  /// A control acted: Send, Copy, a mic press, a menu opening.
  case tap
  /// A light control acted: the + menu opening, and choosing one of its
  /// rows. As light as a pick (Kit: “too powerful on those two pluses. They
  /// should be lighter”).
  case lightTap
  /// A choice changed: a toggle, a picker, pin, mute, read, a row reached by sliding.
  case selection
  /// A firm commit: deleting a session, stopping a shell.
  case confirm
  /// Backing out of something in progress: cancelling dictation, Stop.
  case cancel
  /// A drag crossed the point where letting go acts: Catch Up's card,
  /// arming a held mic's lock or cancel.
  case threshold
  /// A drag or tap committed the session drawer to opening or closing.
  case snap
  /// Something on screen needs the user: a pending request docked, an urgent notice.
  case attention
  case success
  case warning
  case error

  var feedback: HapticFeedback {
    switch self {
    case .tap: .impact(.light)
    case .lightTap: .selection
    case .selection: .selection
    case .confirm: .impact(.medium, intensity: 0.75)
    case .cancel: .impact(.soft, intensity: 0.85)
    case .threshold: .impact(.light)
    case .snap: .impact(.soft, intensity: 0.7)
    case .attention: .impact(.rigid, intensity: 0.7)
    case .success: .notification(.success)
    case .warning: .notification(.warning)
    case .error: .notification(.error)
    }
  }
}

/// One UIKit feedback: which generator, and how strongly.
nonisolated enum HapticFeedback: Hashable, Sendable {
  case selection
  case impact(UIKit.UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat = 1)
  case notification(UIKit.UINotificationFeedbackGenerator.FeedbackType)
}

@available(*, unavailable, message: "Use @Dependency(\\.haptics) or .haptic(_:trigger:condition:) instead of UIFeedbackGenerator (OpenCode/HapticsClient.swift).")
nonisolated struct UIFeedbackGenerator {}

@available(*, unavailable, message: "Use @Dependency(\\.haptics) or .haptic(_:trigger:condition:) instead of UIImpactFeedbackGenerator (OpenCode/HapticsClient.swift).")
nonisolated struct UIImpactFeedbackGenerator {
  typealias FeedbackStyle = UIKit.UIImpactFeedbackGenerator.FeedbackStyle
  init() {}
  init(style: FeedbackStyle) {}
}

@available(*, unavailable, message: "Use @Dependency(\\.haptics) or .haptic(_:trigger:condition:) instead of UISelectionFeedbackGenerator (OpenCode/HapticsClient.swift).")
nonisolated struct UISelectionFeedbackGenerator {
  init() {}
}

@available(*, unavailable, message: "Use @Dependency(\\.haptics) or .haptic(_:trigger:condition:) instead of UINotificationFeedbackGenerator (OpenCode/HapticsClient.swift).")
nonisolated struct UINotificationFeedbackGenerator {
  typealias FeedbackType = UIKit.UINotificationFeedbackGenerator.FeedbackType
  init() {}
}

/// A finger on the onboarding's Resonance field, felt as a texture rather
/// than a control: Core Haptics where the device has it (`FieldHaptics.swift`),
/// the vocabulary's lightest feedback elsewhere. `strength` (0 … 1) is how
/// lit the field is under the finger.
nonisolated enum FieldHapticEvent: Equatable, Sendable {
  /// The field is on screen: the engine (or the fallback's generators) wakes
  /// now, so the first touch doesn't wait for it.
  case prepare
  /// The finger landed: a soft, low tap, and the texture wakes.
  case touchDown(strength: Double)
  /// It moved: the texture's intensity follows its speed (pt/s) and the light under it.
  case drag(speed: Double, strength: Double)
  /// It crossed a wave's crest: one fine grain.
  case crossed(strength: Double)
  /// It lifted: the texture fades, with a release tap if it had moved.
  case lift(moved: Bool)
}

nonisolated enum PressHapticEvent: String, Sendable {
  case began, down, up, ended

  var selector: Selector {
    switch self {
    case .began: NSSelectorFromString("userInteractionStarted")
    case .down: NSSelectorFromString("pressedDown")
    case .up: NSSelectorFromString("pressedUp")
    case .ended: NSSelectorFromString("userInteractionEnded")
    }
  }
}

nonisolated struct HapticsClient: Sendable {
  var play: @MainActor @Sendable (Haptic) -> Void = { _ in }
  /// The Resonance field's texture under a finger (`FieldHapticEvent`).
  var field: @MainActor @Sendable (FieldHapticEvent) -> Void = { _ in }
  /// A touch that may end in `haptic` began: wake its generator so it plays without delay.
  var prepare: @MainActor @Sendable (Haptic) -> Void = { _ in }
  var press: @MainActor @Sendable (PressHapticEvent) -> Void = { _ in }
}

nonisolated extension HapticsClient: DependencyKey {
  static let liveValue = Self(
    play: { LiveHaptics.shared.play($0) },
    field: { HapticsClient.liveField($0) },
    prepare: { LiveHaptics.shared.prepare($0.feedback) },
    press: { LiveHaptics.shared.press($0) }
  )

  static let testValue = Self()
}

extension View {
  /// Plays `haptic` when `trigger` changes and `condition` holds: the views'
  /// way into the vocabulary, as `HapticsClient` is the reducers'.
  func haptic<T: Equatable>(
    _ haptic: Haptic,
    trigger: T,
    condition: @escaping (_ old: T, _ new: T) -> Bool = { _, _ in true }
  ) -> some View {
    modifier(HapticTrigger(haptic: haptic, trigger: trigger, condition: condition))
  }
}

private struct HapticTrigger<Trigger: Equatable>: ViewModifier {
  let haptic: Haptic
  let trigger: Trigger
  let condition: (Trigger, Trigger) -> Bool
  @Dependency(\.haptics) private var haptics

  func body(content: Content) -> some View {
    content.onChange(of: trigger) { old, new in
      if condition(old, new) { haptics.play(haptic) }
    }
  }
}

/// The app's only feedback generators: one per kind, made on first use and
/// prepared again after each play, so the next one has no latency.
@MainActor
final class LiveHaptics {
  static let shared = LiveHaptics()
  private let isActive: @MainActor () -> Bool
  private var selectionGenerator: UIKit.UISelectionFeedbackGenerator?
  private var notificationGenerator: UIKit.UINotificationFeedbackGenerator?
  private var impactGenerators: [UIKit.UIImpactFeedbackGenerator.FeedbackStyle: UIKit.UIImpactFeedbackGenerator] = [:]
  private var clickGenerator: NSObject?

  init(
    isActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
  ) {
    self.isActive = isActive
  }

  /// Plays nothing while the app isn't active (requests and notices also
  /// arrive in the background). Returns whether the app could feel it.
  @discardableResult
  func play(_ haptic: Haptic) -> Bool {
    trace(haptic.rawValue)
    guard isActive() else { return false }
    guard !isLabRunWithoutHardwareHaptics else { return true }
    occur(haptic.feedback)
    return true
  }

  func prepare(_ feedback: HapticFeedback) {
    guard isActive(), !isLabRunWithoutHardwareHaptics else { return }
    generator(for: feedback).prepare()
  }

  func press(_ event: PressHapticEvent) {
    trace("press_\(event.rawValue)")
    guard isActive(), !isLabRunWithoutHardwareHaptics else { return }
    if clickGenerator == nil { clickGenerator = PrivateAPI.makeClickFeedbackGenerator() }
    if let clickGenerator {
      _ = clickGenerator.perform(event.selector)
      return
    }
    switch event {
    case .began: generator(for: Haptic.confirm.feedback).prepare()
    case .down: occur(Haptic.confirm.feedback)
    case .up: occur(Haptic.tap.feedback)
    case .ended: break
    }
  }

  private func occur(_ feedback: HapticFeedback) {
    switch feedback {
    case .selection:
      let generator = selection()
      generator.selectionChanged()
      generator.prepare()
    case let .impact(style, intensity):
      let generator = impact(style)
      generator.impactOccurred(intensity: intensity)
      generator.prepare()
    case let .notification(type):
      let generator = notification()
      generator.notificationOccurred(type)
      generator.prepare()
    }
  }

  private func generator(for feedback: HapticFeedback) -> UIKit.UIFeedbackGenerator {
    switch feedback {
    case .selection: selection()
    case let .impact(style, _): impact(style)
    case .notification: notification()
    }
  }

  private func selection() -> UIKit.UISelectionFeedbackGenerator {
    if let selectionGenerator { return selectionGenerator }
    let generator = UIKit.UISelectionFeedbackGenerator()
    selectionGenerator = generator
    return generator
  }

  private func notification() -> UIKit.UINotificationFeedbackGenerator {
    if let notificationGenerator { return notificationGenerator }
    let generator = UIKit.UINotificationFeedbackGenerator()
    notificationGenerator = generator
    return generator
  }

  private func impact(_ style: UIKit.UIImpactFeedbackGenerator.FeedbackStyle) -> UIKit.UIImpactFeedbackGenerator {
    if let generator = impactGenerators[style] { return generator }
    let generator = UIKit.UIImpactFeedbackGenerator(style: style)
    impactGenerators[style] = generator
    return generator
  }

  private var isLabRunWithoutHardwareHaptics: Bool {
#if DEBUG
    return ProcessInfo.processInfo.environment["OPENCODE_LAB_SERVER_URL"] != nil
#else
    return false
#endif
  }

  /// Records what a haptic request met, for Developer Mode traces. The
  /// audio session is read off the main thread.
  private func trace(_ kind: String) {
#if DEBUG
    HapticLabCaption.show(kind)
#endif
    guard DiagnosticsRecorder.shared.isEnabled || LabMarks.isEnabled else { return }
    let active = isActive()
    Task.detached {
      let audio = AudioSessionHaptics.AudioState.current()
      let every = LabMarks.isEnabled || DeveloperMode.isEnabled
      let met = AudioSessionHaptics.Met(appActive: active, audio: audio)
      guard AudioSessionHaptics.traced.withLock({ $0.admits(met, every: every) }) else { return }
      LabMarks.mark(AudioSessionHaptics.traceLine(kind: kind, appActive: active, audio: audio))
    }
  }
}

/// iOS mutes every haptic and system sound in the app while its audio
/// session records, unless the session allows them. Dictation records, and
/// its controls tick mid-recording.
nonisolated enum AudioSessionHaptics {
  struct AudioState: Equatable, Sendable {
    var category: String
    var mode: String
    var allowsHaptics: Bool
    var dictating: Bool
    var otherAudio: Bool

    static func current() -> Self {
      let session = AVAudioSession.sharedInstance()
      return Self(
        category: session.category.rawValue,
        mode: session.mode.rawValue,
        allowsHaptics: session.allowHapticsAndSystemSoundsDuringRecording,
        dictating: DictationAudioSession.isRecording,
        otherAudio: session.isOtherAudioPlaying
      )
    }
  }

  /// What a haptic request met: the app and the audio session.
  struct Met: Equatable, Sendable {
    var appActive: Bool
    var audio: AudioState
  }

  /// Which haptics get a trace line. Every one in Developer Mode and the
  /// lab; otherwise only one that met something new since the last line, so
  /// a muted haptic still shows what muted it without a timeline event and
  /// journal write for every tap.
  struct TraceFilter: Sendable {
    private var last: Met?

    mutating func admits(_ met: Met, every: Bool) -> Bool {
      defer { last = met }
      return every || met != last
    }
  }

  static let traced = OSAllocatedUnfairLock(initialState: TraceFilter())

  /// One content-free line: what was asked for, whether the app was active,
  /// and what the audio session was doing.
  static func traceLine(kind: String, appActive: Bool, audio: AudioState) -> String {
    let category = audio.category.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
    let mode = audio.mode.replacingOccurrences(of: "AVAudioSessionMode", with: "")
    return "haptic_\(kind) app=\(appActive ? "active" : "inactive") audio=\(category)/\(mode)"
      + " allow=\(audio.allowsHaptics ? 1 : 0) dictating=\(audio.dictating ? 1 : 0)"
      + " other=\(audio.otherAudio ? 1 : 0)"
  }
}

nonisolated extension DependencyValues {
  var haptics: HapticsClient {
    get { self[HapticsClient.self] }
    set { self[HapticsClient.self] = newValue }
  }
}

#if DEBUG
/// `-lab-haptic-caption`: haptics can't be recorded, so a lab recording shows
/// each one LiveHaptics receives as a caption at the top of the screen.
@MainActor
enum HapticLabCaption {
  static let isEnabled = ProcessInfo.processInfo.arguments.contains("-lab-haptic-caption")
  private static var window: UIWindow?
  private static var label: UILabel?
  private static var generation = 0
  private static var recent: [String] = []
  private static var lastShown: ContinuousClock.Instant?

  static func show(_ kind: String) {
    guard isEnabled, let label = label ?? makeLabel() else { return }
    generation += 1
    let shown = generation
    // Haptics a press plays together read as one caption.
    let now = ContinuousClock.now
    if let lastShown, now - lastShown < .milliseconds(500) { recent.append(kind) } else { recent = [kind] }
    lastShown = now
    label.text = "  haptic · \(recent.joined(separator: " + "))  "
    label.layer.removeAllAnimations()
    label.alpha = 1
    Task {
      // motion-allow: sleep-visual-timer -- the caption's 1.2 s read, a dwell
      try? await Task.sleep(for: .seconds(1.2))
      guard shown == generation else { return }
      Motion.dim.animate(reduceMotion: MotionReduce.isEnabled) { label.alpha = 0 }
    }
  }

  private static func makeLabel() -> UILabel? {
    guard let scene = ActiveScene.scene(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first) else { return nil }
    let window = UIWindow(windowScene: scene)
    window.windowLevel = .alert + 1
    window.isUserInteractionEnabled = false
    window.backgroundColor = .clear
    let label = UILabel()
    label.font = .monospacedSystemFont(ofSize: 15, weight: .semibold)
    label.textColor = .white
    label.backgroundColor = .systemOrange
    label.layer.cornerRadius = 8
    label.layer.masksToBounds = true
    label.translatesAutoresizingMaskIntoConstraints = false
    let root = UIViewController()
    root.view.backgroundColor = .clear
    root.view.isUserInteractionEnabled = false
    root.view.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
      label.topAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.topAnchor, constant: 56),
      label.heightAnchor.constraint(equalToConstant: 30),
    ])
    window.rootViewController = root
    window.isHidden = false
    self.window = window
    self.label = label
    return label
  }
}
#endif
