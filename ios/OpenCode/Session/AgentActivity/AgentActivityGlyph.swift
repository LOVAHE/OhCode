import SwiftUI

extension EnvironmentValues {
  @Entry var agentActivityScope: String? = nil
}

/// The agent activity glyph: a small round LED orb whose dots draw one of
/// Kit's designs per state (`ActivityGyro`), morphing with momentum from one
/// to the next. The dots and glow are the dot orb's
/// (`prototypes/ios-kit/dot-orb/layer.js`): a 7 × 7 grid masked to a disc.
/// It redraws at most 30 times a second, only while something moves or cools
/// and only while it's on screen in the active app; Done and Failed flash,
/// settle and stop, and Reduce Motion shows each state's still pose.
struct AgentActivityGlyph: View {
  var source: AgentActivitySource = .running
  /// The layout box. The orb is 2 pt narrower (4 pt from 24 pt up), and its glow spills past it.
  var size: CGFloat = 18
  /// Hidden behind something that stands in for it: hold the pose, draw nothing new.
  var isPaused = false
  @Environment(\.accessibilityReduceMotion) private var reducedMotion
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.appIsActive) private var appIsActive
  @Environment(\.transcriptTimelineGate) private var timelineGate
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.agentActivityScope) private var scope
  #if DEBUG
  @Environment(\.glyphStepTrace) private var glyphStepTrace
  #endif
  @State private var localModel = AgentActivityGlyphModel()
  @State private var isVisible = false
  /// Bumped when the glyph comes to rest or changes state, to pause or slow the timeline.
  @State private var rests = 0

  var body: some View {
    let model = scope.flatMap { scope in
      source.animationKey.map { AgentActivityGlyphModels.shared.model(for: scope + "|" + $0) }
    } ?? localModel
    let lab = AgentActivityLab.shared.override
    let identity = source.fixedIdentity ?? source.identityKey.map(AgentActivityIdentity.init(key:))
    let now = Date.timeIntervalSinceReferenceDate
    let current = source.activity(at: now, lab: lab)
    let _ = rests
    let resting = model.rests(in: current)
    // Done and Failed hold, and so does any resting state only a new source
    // can change. Under Reduce Motion every state holds a still pose; a slow
    // tick still notices the next state where time or the ledger brings it.
    // Hidden, off screen or with the app inactive it stops; resuming steps on
    // from the held pose (by 1/60 s, and no step is over 1/30 s), so nothing
    // jumps. Hosted transcript cells read visibility from `timelineGate`
    // rather than `scenePhase`.
    let hostPaused = timelineGate?.isPaused ?? (scenePhase != .active)
    let settled = resting && (current.isFinal || source.holdsStill || !source.changesUnseen(at: now, lab: lab))
    let paused = isPaused || hostPaused || !isVisible || !appIsActive || settled
    let still = reducedMotion || source.holdsStill
    // 30 Hz: the model steps by the real time between frames, so motion keeps its speed.
    let interval: Double? = still && resting ? 0.5 : AgentActivityOrb.frameInterval
    TimelineView(.animation(minimumInterval: interval, paused: paused)) { context in
      let _ = PerfRecording.redraw("AgentActivityGlyph.orb")
      let frame = model.advance(
        to: context.date.timeIntervalSinceReferenceDate, source: source, lab: lab, reduceMotion: still
      )
      #if DEBUG
      let _ = frame.stepped && !paused ? glyphStepTrace.map(GlyphAdvanceProbe.stepped) : nil
      #endif
      let shows = frame.activity != .idle
      AgentActivityOrb.view(
        field: frame.field,
        size: size,
        dark: colorScheme == .dark,
        scale: displayScale,
        identity: shows && frame.hues == nil ? identity : nil,
        hues: shows ? frame.hues : nil
      )
      .onChange(of: frame.resting) { _, resting in
        if resting { rests += 1 }
      }
      .onChange(of: frame.activity) {
        rests += 1
      }
    }
    .frame(width: size, height: size)
    .allowsHitTesting(false)
    .accessibilityLabel(current.isFinal ? current.label : "Running")
    .accessibilityValue(current.isFinal ? "" : current.label)
    .onAppear { isVisible = true }
    .onDisappear { isVisible = false }
  }
}

extension AgentActivitySource {
  /// How fast the orb's own time runs: the Working line's Done or Failed
  /// plays inside its shorter finale.
  fileprivate var rate: Double {
    guard case let .session(working) = self, working.phase != .running else { return 1 }
    return WorkingActivity.finaleRate
  }

  fileprivate var pace: Double {
    switch self {
    case .summary, .todo: 0.5
    case .running, .session, .subagent, .lab: 1
    }
  }

  fileprivate var animationKey: String? {
    switch self {
    case let .subagent(agent): agent.sessionID.map { "subagent|" + $0 }
    case .summary: "summary"
    case let .session(working): "working|" + (working.key ?? "")
    case let .todo(todo): todo.key.map { "todo|" + $0 }
    case .running, .lab: nil
    }
  }

  fileprivate var fixedIdentity: AgentActivityIdentity? {
    switch self {
    case let .todo(todo): todo.status == .active ? AgentActivityIdentity(hue: TodoActivity.hue) : nil
    case let .subagent(agent): agent.hue.map(AgentActivityIdentity.init(hue:))
    case .running, .session, .summary, .lab: nil
    }
  }

  fileprivate var holdsStill: Bool {
    guard case let .todo(todo) = self else { return false }
    return todo.holdsStill
  }

  fileprivate var identityKey: String? {
    switch self {
    case let .subagent(agent): return agent.showsIdentity ? agent.sessionID : nil
    case let .session(working): return working.identity
    case .summary:
      let keys = hueKeys
      return keys.count == 1 ? keys[0] : nil
    case .running, .lab, .todo: return nil
    }
  }

  fileprivate var hueKeys: [String] {
    guard case let .summary(subagents, _) = self else { return [] }
    return Set(subagents.compactMap { $0.showsIdentity ? $0.sessionID : nil }).sorted()
  }

  fileprivate var phase: Double? {
    switch self {
    case let .subagent(agent): agent.sessionID.map(AgentActivityIdentity.phase(for:))
    case let .summary(subagents, _): AgentActivityIdentity.phase(fusing: Set(subagents.compactMap(\.sessionID)).sorted())
    case .running, .session, .lab, .todo: nil
    }
  }

  fileprivate var motion: AgentActivityIdentity.Motion? {
    switch self {
    case let .subagent(agent): agent.showsIdentity ? agent.sessionID.map(AgentActivityIdentity.motion(for:)) : nil
    case .summary: AgentActivityIdentity.motion(fusing: hueKeys)
    case .running, .session, .lab, .todo: nil
    }
  }
}

nonisolated struct AgentActivityKickGate: Equatable, Sendable {
  var spacing: Double
  var last = -Double.infinity
  var owed = false

  mutating func fire(_ arrived: Int, at clock: Double) -> Bool {
    if arrived > 0 { owed = true }
    guard owed, clock - last >= spacing else { return false }
    owed = false
    last = clock
    return true
  }
}

/// Visual state outlives a mounted glyph, not a reducer or its effects. A
/// returning session resumes its held phase instead of drawing a new seed.
@MainActor
class GlyphModelCache<Model> {
  private let make: @MainActor () -> Model
  private var models: [String: Model] = [:]
  private var order: [String] = []

  init(_ make: @escaping @MainActor () -> Model) {
    self.make = make
  }

  func model(for key: String) -> Model {
    let model = models[key] ?? make()
    models[key] = model
    if order.last != key {
      order.removeAll { $0 == key }
      order.append(key)
    }
    while order.count > 64 { models[order.removeFirst()] = nil }
    return model
  }
}

@MainActor
final class AgentActivityGlyphModels: GlyphModelCache<AgentActivityGlyphModel> {
  fileprivate static let shared = AgentActivityGlyphModels()

  init() {
    super.init(AgentActivityGlyphModel.init)
  }
}

/// The glyph's simulation, kept across body updates: purely visual state.
@MainActor
final class AgentActivityGlyphModel {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  struct Frame {
    var field: GyroField?
    /// Nothing moves until the state changes or an event arrives.
    var resting = false
    /// Time moved on since the last frame.
    var stepped = false
    var activity: AgentActivity = .idle
    var hues: AgentActivityOrb.Hues?
  }

  static let hueSpeed = Gyro.TAU / 24
  static let resumeGap = 0.25

  static func step(gap: TimeInterval) -> TimeInterval {
    gap > resumeGap ? 1.0 / 60 : min(max(0, gap), 0.1)
  }

  private var gyro: ActivityGyro?
  private var reduceMotion = false
  private var last: TimeInterval?
  private var counts = AgentActivityCounts()
  private var source: AgentActivitySource?
  private var phase: Double?
  private var hues: [(key: String, hue: Double, weight: GyroValue)] = []
  private var hueTurn = 0.0
  private var motion: AgentActivityIdentity.Motion?
  private var speed = GyroValue(1, config: Gyro.SLOW, precision: 0.002)
  private var mirror = GyroValue(0, config: .smooth(0.8), precision: 0.002)
  private var course: Double?
  private var rotation = GyroValue(0, config: Gyro.SLOW, precision: 0.002)
  private var failing = false
  private var cells = (rotation: 0.0, plain: GyroCell.seven, mirrored: GyroCell.seven.map { $0.turned(0, mirrored: true) })
  private var easing = false
  private var clock = 0.0
  private var toolKicks = AgentActivityKickGate(spacing: 0.6)
  private var outputKicks = AgentActivityKickGate(spacing: 0.2)

  /// Showing `activity` and still.
  func rests(in activity: AgentActivity) -> Bool { gyro?.op == activity && gyro?.isResting == true && !easing }

  func advance(to now: TimeInterval, source: AgentActivitySource, lab: AgentActivityOverride?, reduceMotion: Bool) -> Frame {
    let activity = source.activity(at: now, lab: lab)
    let counts = source.counts(at: now, lab: lab)
    let changed = source != self.source
    let phase = changed ? source.phase : self.phase
    let fresh = gyro == nil || reduceMotion != self.reduceMotion
    if fresh {
      // First sight: the state as it stands, settled, never an entrance.
      gyro = ActivityGyro(activity, reduceMotion: reduceMotion, seed: phase ?? Double(abs(ObjectIdentifier(self).hashValue % 97)) / 13)
      self.reduceMotion = reduceMotion
      self.counts = counts
      self.phase = phase
      last = now
    }
    guard let gyro else { return Frame() }
    let gap = max(0, now - (last ?? now))
    let resumed = gap > Self.resumeGap
    if changed {
      if case .summary = source { self.counts = counts }
      self.phase = phase
      self.source = source
      retarget(hues: source.hueKeys, immediate: reduceMotion)
      if let motion = source.motion {
        self.motion = motion
        if let heading = motion.heading { course = heading - .pi }
      }
    }
    let failing = activity == .failed
    if fresh || changed || failing != self.failing {
      self.failing = failing
      let still = reduceMotion || motion == nil
      let immediate = fresh || reduceMotion
      speed.to(reduceMotion ? 1 : motion?.speed ?? source.pace, immediate: immediate)
      mirror.to(still ? 0 : motion?.clockwise == true ? 1 : 0, immediate: immediate)
      if let course {
        if fresh { rotation.set(course) }
        let quarter = Double.pi / 2
        let target = failing ? (rotation.value / quarter).rounded() * quarter : course
        rotation.to(rotation.value + Gyro.wrap(target - rotation.value), immediate: immediate)
      }
    }
    if gyro.op != activity { gyro.set(activity) }
    // What arrived during a pause has passed; live events kick at most once per gate's spacing.
    let new = resumed ? AgentActivityCounts() : counts.since(self.counts)
    self.counts = counts
    if resumed { toolKicks.owed = false; outputKicks.owed = false }
    if toolKicks.fire(new.tool, at: clock) { gyro.event(.tool) }
    if outputKicks.fire(new.output, at: clock) { gyro.event(.output) }
    // The Working line's finale plays faster, in steps no longer than usual.
    let rawDt = Self.step(gap: gap) * source.rate
    let dt = AnimationTimeScale.shared.scaledDelta(rawDt)
    last = now
    speed.step(dt)
    let mirrorMoving = mirror.step(dt)
    let rotationMoving = rotation.step(dt)
    if cells.rotation != rotation.value {
      cells = (
        rotation.value,
        GyroCell.seven.map { $0.turned(rotation.value, mirrored: false) },
        GyroCell.seven.map { $0.turned(rotation.value, mirrored: true) }
      )
    }
    let run = dt * max(0, speed.value)
    clock += run
    var remaining = run
    while remaining > 1e-6 {
      let step = min(1 / 30, remaining)
      gyro.step(step)
      remaining -= step
    }
    var huesMoving = false
    for i in hues.indices { huesMoving = hues[i].weight.step(dt) || huesMoving }
    hues.removeAll { $0.weight.target == 0 && $0.weight.value < 1e-3 }
    if !reduceMotion, hues.count > 1 {
      hueTurn = (hueTurn + run * Self.hueSpeed * (2 * mirror.value - 1)).truncatingRemainder(dividingBy: Gyro.TAU)
    }
    easing = huesMoving || mirrorMoving || rotationMoving
    return Frame(
      field: gyro.render(cells.plain, mirrored: cells.mirrored, mirror: Gyro.clamp(mirror.value, 0, 1), dt: run),
      resting: gyro.isResting && !easing,
      stepped: dt > 0,
      activity: activity,
      hues: blend
    )
  }

  private func retarget(hues keys: [String], immediate: Bool) {
    let shown = hues.contains { $0.weight.value > 1e-3 }
    for i in hues.indices where !keys.contains(hues[i].key) {
      hues[i].weight.to(0, Gyro.SLOW, immediate: immediate)
    }
    for key in keys {
      if let i = hues.firstIndex(where: { $0.key == key }) {
        hues[i].weight.to(1, Gyro.SLOW, immediate: immediate)
        continue
      }
      var weight = GyroValue(0, config: Gyro.SLOW, precision: 0.002)
      weight.to(1, immediate: immediate || !shown)
      let entry = (key: key, hue: AgentActivityIdentity.hue(for: key), weight: weight)
      hues.insert(entry, at: hues.firstIndex { $0.key > key } ?? hues.endIndex)
    }
  }

  private var blend: AgentActivityOrb.Hues? {
    if hues.isEmpty { return nil }
    if hues.count == 1, hues[0].weight.target == 1, hues[0].weight.value == 1 { return nil }
    return AgentActivityOrb.Hues(members: hues.map { (hue: $0.hue, weight: max(0, $0.weight.value)) }, turn: hueTurn + rotation.value)
  }
}

/// Draws the orb: its soft radial glow, then each dot with its white-hot
/// core and a faint halo, in one GPU pass via `ShaderLibrary.activityOrbField`.
nonisolated enum AgentActivityOrb {
  static let frameInterval = 1.0 / 30

  static func margin(_ size: CGFloat) -> CGFloat { (size * 0.42).rounded() }
  static func diameter(_ size: CGFloat) -> CGFloat { size - (size >= 24 ? 4 : 2) }

  // `prototypes/ios-kit/dot-orb/index.js`'s palette: the scope's cool pearl and four phosphor accents.
  // Done's green and Failed's red are round 4's settled solids (Deep green, Warm red), and `hot` is the
  // flash they cool from (`prototypes/activity-glyph/round4.html`).
  typealias RGB = SIMD3<Double>
  struct Palette {
    var base: RGB, core: RGB
    var accents: [ActivityAccent: (RGB, RGB)]
    var hot: [ActivityAccent: (RGB, RGB)]
  }

  static let dark = Palette(
    base: DotScopeMetalShared.coolPearlDark.base, core: DotScopeMetalShared.coolPearlDark.core,
    accents: [
      .orange: (RGB(1.0, 0.64, 0.30), RGB(1.0, 0.88, 0.70)), .red: (RGB(1.0, 0.32, 0.24), RGB(1.0, 0.56, 0.46)),
      .green: (RGB(0.20, 0.80, 0.42), RGB(0.50, 0.93, 0.62)), .blue: (RGB(0.42, 0.66, 1.0), RGB(0.80, 0.90, 1.0)),
    ],
    hot: [.green: (RGB(0.86, 1.0, 0.90), RGB(1, 1, 1)), .red: (RGB(1.0, 0.90, 0.84), RGB(1, 1, 1))]
  )
  // A step darker than the scope's light ink, to carry beside 15 pt text.
  static let light = Palette(
    base: RGB(0.27, 0.32, 0.42), core: RGB(0.09, 0.12, 0.2),
    accents: [
      .orange: (RGB(0.95, 0.52, 0.12), RGB(0.78, 0.36, 0.02)), .red: (RGB(0.85, 0.17, 0.12), RGB(0.66, 0.08, 0.05)),
      .green: (RGB(0.06, 0.55, 0.26), RGB(0.02, 0.42, 0.18)), .blue: (RGB(0.1, 0.45, 0.95), RGB(0.02, 0.28, 0.72)),
    ],
    hot: [.green: (RGB(0.36, 0.86, 0.52), RGB(0.22, 0.76, 0.40)), .red: (RGB(1.0, 0.46, 0.36), RGB(0.96, 0.32, 0.24))]
  )

  // The layer's look: glow sigma (cells), unlit grid, dot scale, glow strength and its light-mode share.
  static let sigma = 2.2, unlit = 1.0, dotScale = 1.0, glowStrength = 1.5, lightGlow = 0.45, shaderGlow = 0.55

  struct Hues {
    var members: [(hue: Double, weight: Double)]
    var turn = 0.0
  }

  static let hueEdge = 0.42

  private struct HueArc {
    var centre: Double, half: Double
    var base: RGB, core: RGB
  }

  private static func arcs(_ hues: Hues, palette: Palette, dark: Bool, tint: Double) -> [HueArc] {
    let total = hues.members.reduce(0) { $0 + max(0, $1.weight) }
    guard total > 1e-6 else { return [] }
    let share = (1 - tint) * min(1, total)
    var arcs: [HueArc] = []
    arcs.reserveCapacity(hues.members.count)
    var start = 0.0
    for member in hues.members {
      let span = Gyro.TAU * max(0, member.weight) / total
      let pair = AgentActivityIdentity(hue: member.hue).pair(dark: dark)
      arcs.append(HueArc(
        centre: hues.turn + start + span / 2, half: span / 2,
        base: mix(palette.base, pair.base, share), core: mix(palette.core, pair.core, share)
      ))
      start += span
    }
    return arcs
  }

  private static func blend(_ arcs: [HueArc], at angle: Double) -> (base: RGB, core: RGB) {
    var total = 0.0, base = RGB.zero, core = RGB.zero
    for arc in arcs {
      let inside = arc.half - abs(Gyro.wrap(angle - arc.centre))
      let w = Gyro.sstep(-hueEdge, hueEdge, inside) * min(1, arc.half / hueEdge)
      total += w; base += arc.base * w; core += arc.core * w
    }
    return total > 1e-6 ? (base / total, core / total) : (arcs[0].base, arcs[0].core)
  }

  private static func saturate(_ c: RGB, _ k: Double) -> RGB {
    let l = c.x * 0.299 + c.y * 0.587 + c.z * 0.114
    return RGB(repeating: l) + (c - RGB(repeating: l)) * k
  }

  private static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * t }

  /// Glow colour, as the scope derives it from a trace's two colours.
  private static func glowColor(_ a: RGB, _ b: RGB, dark: Bool) -> RGB {
    let c = dark ? saturate(mix(a, b, 0.5), 1.5) : mix(saturate(a, 1.95), RGB(1, 1, 1), 0.15)
    return c.clamped(lowerBound: .zero, upperBound: RGB(1, 1, 1))
  }

  /// Single-pass GPU quad rendered by `ShaderLibrary.activityOrbField` (`AgentActivityShaders.metal`).
  /// `cells` places the field's dots: the orb's disc (`GyroCell.seven`), which the shell glyph shares.
  @MainActor
  @ViewBuilder
  static func view(
    field: GyroField?,
    cells: [GyroCell] = GyroCell.seven,
    size: CGFloat,
    dark: Bool,
    scale: CGFloat,
    identity: AgentActivityIdentity? = nil,
    hues: Hues? = nil
  ) -> some View {
    let side = size + 2 * margin(size)
    if let field {
      let packed = pack(
        field,
        cells: cells,
        area: CGSize(width: side, height: side),
        layout: size,
        dark: dark,
        scale: scale,
        identity: identity,
        hues: hues
      )
      Rectangle()
        .fill(.white)
        .frame(width: side, height: side)
        .colorEffect(ShaderLibrary.activityOrbField(.floatArray(packed)))
    } else {
      Color.clear
        .frame(width: side, height: side)
    }
  }

  /// Packs the simulation field into the uniform array for `ShaderLibrary.activityOrbField`:
  /// 268 floats, or 562 when `hues` gives each dot its own neutral pair.
  nonisolated static func pack(
    _ field: GyroField,
    cells: [GyroCell] = GyroCell.seven,
    area: CGSize,
    layout size: CGFloat,
    dark: Bool,
    scale: CGFloat,
    identity: AgentActivityIdentity? = nil,
    hues: Hues? = nil
  ) -> [Float] {
    let palette = dark ? Self.dark : Self.light
    // The accent blended by the state's colour weights.
    var sum = 0.0, accent = RGB.zero, accentCore = RGB.zero
    for (key, weight) in field.weights where weight > 1e-3 {
      guard let pair = palette.accents[key] else { continue }
      sum += weight; accent += pair.0 * weight; accentCore += pair.1 * weight
    }
    let tint = min(1, sum)
    var baseColor = palette.base, coreColor = palette.core
    if let identity {
      let pair = identity.pair(dark: dark)
      baseColor = mix(baseColor, pair.base, 1 - tint); coreColor = mix(coreColor, pair.core, 1 - tint)
    }
    if sum >= 1e-3 { accent /= sum; accentCore /= sum } else { accent = baseColor; accentCore = coreColor }
    var glowRGB = mix(glowColor(baseColor, coreColor, dark: dark), glowColor(accent, accentCore, dark: dark), sum >= 1e-3 ? tint : 0)
    // A flash warms the neutral pair toward its hot colour: lit dots cool from it into the accent, dim ones back to pearl.
    var neutral = baseColor, neutralCore = coreColor
    let heat = Gyro.clamp(field.heat, 0, 1)
    let hot = heat > 1e-3 ? palette.hot(for: field.weights) : nil
    if let hot {
      neutral = mix(neutral, hot.0, heat); neutralCore = mix(neutralCore, hot.1, heat)
      glowRGB = mix(glowRGB, glowColor(hot.0, hot.1, dark: dark), heat)
    }
    let arcs = hues.map { Self.arcs($0, palette: palette, dark: dark, tint: tint) } ?? []
    let length = 23 + 49 * (arcs.isEmpty ? 5 : 11)

    // The grid snaps to device pixels: a whole number of pixels per cell.
    let n = 7.0
    let pitchPixels = max(2, (diameter(size) * scale / n).rounded())
    let pitch = pitchPixels / scale
    let gridSide = n * pitch
    let originX = ((area.width * scale - gridSide * scale) / 2).rounded(.down) / scale
    let originY = ((area.height * scale - gridSide * scale) / 2).rounded(.down) / scale
    let peak = (dark ? 0.3 : 0.19) * shaderGlow * glowStrength * (dark ? 1 : lightGlow)
    let a0 = (dark ? 0.06 : 0.075) * unlit

    return [Float](unsafeUninitializedCapacity: length) { buffer, initializedCount in
      buffer.initialize(repeating: 0)
      let count = min(cells.count, field.dots.count)
      var lit = 0.0, litBase = RGB.zero, litCore = RGB.zero
      var i = 0
      while i < count {
        let cell = cells[i]
        let dot = field.dots[i]
        let idx = cell.row * 7 + cell.column
        if idx >= 0, idx < 49 {
          let base = 23 + idx * 5
          buffer[base] = Float(dot.light)
          buffer[base + 1] = Float(dot.fresh)
          buffer[base + 2] = Float(dot.accent)
          buffer[base + 3] = Float(dot.size * dotScale)
          buffer[base + 4] = 1.0
          if !arcs.isEmpty {
            let pair = blend(arcs, at: atan2(cell.ny, cell.nx))
            let light = Gyro.clamp(dot.light, 0, 1)
            lit += light; litBase += pair.base * light; litCore += pair.core * light
            var dotBase = pair.base, dotCore = pair.core
            if let hot { dotBase = mix(dotBase, hot.0, heat); dotCore = mix(dotCore, hot.1, heat) }
            let tone = 23 + 49 * 5 + idx * 6
            buffer[tone] = Float(dotBase.x)
            buffer[tone + 1] = Float(dotBase.y)
            buffer[tone + 2] = Float(dotBase.z)
            buffer[tone + 3] = Float(dotCore.x)
            buffer[tone + 4] = Float(dotCore.y)
            buffer[tone + 5] = Float(dotCore.z)
          }
        }
        i += 1
      }
      if !arcs.isEmpty {
        var meanBase = RGB.zero, meanCore = RGB.zero
        if lit > 1e-6 {
          meanBase = litBase / lit; meanCore = litCore / lit
        } else {
          var span = 0.0
          for arc in arcs { span += arc.half; meanBase += arc.base * arc.half; meanCore += arc.core * arc.half }
          meanBase /= span; meanCore /= span
        }
        if sum < 1e-3 { accent = meanBase; accentCore = meanCore }
        glowRGB = mix(glowColor(meanBase, meanCore, dark: dark), glowColor(accent, accentCore, dark: dark), sum >= 1e-3 ? tint : 0)
        neutral = meanBase; neutralCore = meanCore
        if let hot {
          neutral = mix(neutral, hot.0, heat); neutralCore = mix(neutralCore, hot.1, heat)
          glowRGB = mix(glowRGB, glowColor(hot.0, hot.1, dark: dark), heat)
        }
      }

      buffer[0] = Float(originX)
      buffer[1] = Float(originY)
      buffer[2] = Float(pitch)
      buffer[3] = Float(scale)
      buffer[4] = Float(field.glow)
      buffer[5] = Float(peak)
      buffer[6] = dark ? 1.0 : 0.0
      buffer[7] = Float(a0)
      buffer[8] = Float(glowRGB.x)
      buffer[9] = Float(glowRGB.y)
      buffer[10] = Float(glowRGB.z)
      buffer[11] = Float(neutral.x)
      buffer[12] = Float(neutral.y)
      buffer[13] = Float(neutral.z)
      buffer[14] = Float(neutralCore.x)
      buffer[15] = Float(neutralCore.y)
      buffer[16] = Float(neutralCore.z)
      buffer[17] = Float(accent.x)
      buffer[18] = Float(accent.y)
      buffer[19] = Float(accent.z)
      buffer[20] = Float(accentCore.x)
      buffer[21] = Float(accentCore.y)
      buffer[22] = Float(accentCore.z)
      initializedCount = length
    }
  }
}

nonisolated extension AgentActivityOrb.Palette {
  /// The flash colour for the state's accents, blended by their weights; nil when none flashes.
  func hot(for weights: [ActivityAccent: Double]) -> (AgentActivityOrb.RGB, AgentActivityOrb.RGB)? {
    var sum = 0.0, a = AgentActivityOrb.RGB.zero, b = AgentActivityOrb.RGB.zero
    for (key, weight) in weights where weight > 1e-3 {
      guard let pair = hot[key] else { continue }
      sum += weight; a += pair.0 * weight; b += pair.1 * weight
    }
    return sum < 1e-3 ? nil : (a / sum, b / sum)
  }
}
