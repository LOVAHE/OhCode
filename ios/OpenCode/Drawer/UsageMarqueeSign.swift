import MetalKit
import SwiftUI

struct UsageMarqueeSign: View {
  let marquee: UsageMarquee
  var onSelect: (Int) -> Void = { _ in }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.isScreenHidden) private var isScreenHidden
  @Environment(\.displayScale) private var displayScale
  @Environment(\.self) private var environment
  @ScaledMetric(relativeTo: .title3) private var pitch: CGFloat = 3.5
  @State private var epoch = Date()
  @State private var appearance = 0
  @State private var isOnScreen = true
  @State private var size: CGSize = .zero

  private var dotPitch: CGFloat { min(max(pitch, 3), 6) }
  private var isPaused: Bool { isScreenHidden || !isOnScreen || scenePhase != .active }

  var body: some View {
    let cycles = reduceMotion && marquee.segments.count > 1 && !isPaused
    TimelineView(UsageMarqueeCycle(start: epoch, isActive: cycles)) { context in
      scope(shown: shown(at: context.date))
    }
    .frame(height: (dotPitch * 14.5).rounded())
    .frame(maxWidth: .infinity)
    .contentShape(.rect)
    .onTapGesture(coordinateSpace: .local) { select(at: $0) }
    .openCodeGlass(in: .capsule)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    .onScrollVisibilityChange(threshold: 0.01) { isOnScreen = $0 }
    .onChange(of: isScreenHidden) { _, hidden in
      if !hidden { appearance += 1 }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Pace")
    .accessibilityValue(marquee.segments.map(\.accessibility).joined(separator: ". "))
    .accessibilityAddTraits(.isHeader)
    .accessibilityActions {
      if marquee.segments.count > 1 {
        ForEach(marquee.segments, id: \.report) { segment in
          Button("Show \(segment.name)") { onSelect(segment.report) }
        }
      }
    }
    .accessibilityIdentifier("usage-pace-headline")
  }

  private func scope(shown: Int) -> some View {
    let dark = colorScheme == .dark
    let highContrast = contrast == .increased
    let config = UsageMarqueeRenderer.Config(
      marquee: marquee,
      shown: shown,
      still: reduceMotion,
      epoch: epoch,
      appearance: appearance,
      pitch: Float(dotPitch),
      palette: palette(dark: dark, highContrast: highContrast),
      highContrast: highContrast
    )
    return DotScopeMetalView(
      state: config,
      fps: UsageMarqueeRenderer.framesPerSecond,
      isStill: false,
      isPaused: isPaused,
      isDark: dark,
      makeRenderer: UsageMarqueeRenderer.make
    ) { renderer in
      renderer.config = config
      return true
    }
    .accessibilityHidden(true)
  }

  private func shown(at date: Date) -> Int {
    UsageMarquee.shown(elapsed: date.timeIntervalSince(epoch), lead: marquee.lead, count: marquee.segments.count)
  }

  private func select(at location: CGPoint) {
    let scale = max(displayScale, 1)
    let grid = DotScopeGrid(
      pixelWidth: Int(size.width * scale),
      pixelHeight: Int(size.height * scale),
      scale: Float(scale),
      pitch: Float(dotPitch)
    )
    let column = Int(((Float(location.x * scale) - grid.originX) / grid.pitch).rounded(.down))
    let now = Date()
    let owner = marquee.owner(
      atColumn: column,
      columns: grid.columns,
      still: reduceMotion,
      shown: shown(at: now),
      step: UsageMarquee.step(elapsed: now.timeIntervalSince(epoch))
    )
    guard let owner = owner ?? (marquee.segments.count == 1 ? 0 : nil) else { return }
    onSelect(marquee.segments[owner].report)
  }

  private func palette(dark: Bool, highContrast: Bool) -> UsageMarqueeRenderer.Palette {
    let traits = UITraitCollection { traits in
      traits.userInterfaceStyle = dark ? .dark : .light
      traits.accessibilityContrast = highContrast || !dark ? .high : .normal
    }
    func system(_ color: UIColor) -> SIMD4<Float> {
      var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
      color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
      return [Float(r), Float(g), Float(b), 1]
    }
    func themed(_ color: Color) -> SIMD4<Float> {
      let resolved = color.resolve(in: environment)
      return [resolved.red, resolved.green, resolved.blue, 1]
    }
    return UsageMarqueeRenderer.Palette(
      more: system(.systemGreen),
      less: system(.systemRed),
      onPace: themed(ThemePalette.accent),
      measured: themed(ThemePalette.text),
      ink: themed(ThemePalette.text)
    )
  }
}

nonisolated struct UsageMarqueeCycle: TimelineSchedule {
  var start: Date
  var isActive: Bool

  func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
    guard isActive else { return AnyIterator([startDate].makeIterator()) }
    var iterator = PeriodicTimelineSchedule(from: start, by: UsageMarquee.cycle)
      .entries(from: startDate, mode: mode)
      .makeIterator()
    return AnyIterator { iterator.next() }
  }
}

final class UsageMarqueeRenderer: NSObject, MTKViewDelegate, DotScopeMetalRenderer {
  struct Palette: Equatable {
    var more: SIMD4<Float>
    var less: SIMD4<Float>
    var onPace: SIMD4<Float>
    var measured: SIMD4<Float>
    var ink: SIMD4<Float>

    func color(_ tone: UsageMarquee.Tone) -> SIMD4<Float> {
      switch tone {
      case .more: more
      case .less: less
      case .onPace: onPace
      case .measured: measured
      }
    }
  }

  struct Config: Equatable {
    var marquee: UsageMarquee
    var shown: Int
    var still: Bool
    var epoch: Date
    var appearance: Int
    var pitch: Float
    var palette: Palette
    var highContrast: Bool
  }

  private struct Uniforms {
    var grid: SIMD4<Float>
    var origin: SIMD4<Float>
    var state: SIMD4<Float>
    var ink: SIMD4<Float>
  }

  private struct Shown: Equatable {
    var layout: UsageMarquee.Layout
    var colors: [SIMD4<Float>]
    var step: Int
  }

  static let framesPerSecond = 15
  static let changeDuration: CFTimeInterval = 0.45
  static let revealDuration: CFTimeInterval = 0.6
  static let afterglow: CFTimeInterval = 0.07

  var device: MTLDevice { buffers.shared.device }
  var config: Config?
  var isDark = true
  var isStill = false
  private(set) var isSettled = false

  private let buffers: DotScopeFieldBuffers
  private var lastFrame: CFTimeInterval?
  private var current: Shown?
  private var leaving: Shown?
  private var changedAt: CFTimeInterval = -.infinity
  private var revealedAt: CFTimeInterval = -.infinity
  private var appearance: Int?
  private var light: [SIMD4<Float>] = []
  private var target: [SIMD4<Float>] = []

  nonisolated private static let pipeline = DotScopeMetalShared.make(fragment: "usageMarqueeFragment")

  static func make() -> UsageMarqueeRenderer? {
    pipeline.map(UsageMarqueeRenderer.init)
  }

  private init(_ shared: DotScopeMetalShared) {
    buffers = DotScopeFieldBuffers(shared)
    super.init()
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    if isSettled { view.setNeedsDisplay() }
  }

  func resetClock() {
    lastFrame = nil
  }

  func draw(in view: MTKView) {
    PerfRecording.redraw("UsageMarquee", kind: "metal")
    guard let config, let grid = buffers.prepareGrid(in: view, pitch: config.pitch) else { return }
    let now = CACurrentMediaTime()
    let elapsed = min(0.1, now - (lastFrame ?? now))
    lastFrame = now

    let next = Shown(
      layout: config.marquee.layout(columns: grid.columns, still: config.still, shown: config.shown),
      colors: config.marquee.segments.map { config.palette.color($0.tone) },
      step: UsageMarquee.step(elapsed: Date().timeIntervalSince(config.epoch))
    )
    if appearance != config.appearance || light.count != grid.count {
      appearance = config.appearance
      light = Array(repeating: .zero, count: grid.count)
      target = light
      leaving = nil
      changedAt = -.infinity
      revealedAt = now
    } else if let current, current.layout != next.layout || current.colors != next.colors {
      leaving = current
      changedAt = now
    }
    current = next

    let fade = Self.ease((now - changedAt) / Self.changeDuration)
    let reveal = Self.ease((now - revealedAt) / Self.revealDuration)
    let settled = !next.layout.scrolls && fade >= 1 && reveal >= 1
    isSettled = settled
    let keep: Float = settled ? 0 : Float(exp(-elapsed / Self.afterglow))

    for d in target.indices { target[d] = .zero }
    paint(next, grid: grid, weight: Float(fade))
    if fade < 1, let leaving { paint(leaving, grid: grid, weight: Float(1 - fade)) }
    if reveal < 1 { sweep(grid: grid, progress: reveal, still: config.still, ink: config.palette.ink) }

    buffers.draw(in: view, grid: grid, uniforms: uniforms(grid: grid, config: config)) { field in
      for d in 0..<grid.count {
        let goal = target[d]
        let previous = light[d]
        let faded = previous.w * keep
        light[d] = goal.w >= faded ? goal : SIMD4(previous.x, previous.y, previous.z, faded)
        field[d] = light[d]
      }
    }
  }

  private static func ease(_ progress: Double) -> Double {
    guard progress < 1 else { return 1 }
    guard progress > 0 else { return 0 }
    return 0.5 - 0.5 * cos(.pi * progress)
  }

  private func paint(_ shown: Shown, grid: DotScopeGrid, weight: Float) {
    guard weight > 0 else { return }
    let top = max(0, (grid.rows - UsageLEDFont.rows) / 2)
    let rows = min(UsageLEDFont.rows, grid.rows)
    for column in 0..<grid.columns {
      let line: UsageMarquee.Line
      let index: Int
      switch shown.layout {
      case let .fixed(fixed, at):
        line = fixed
        index = column - at
        guard line.masks.indices.contains(index) else { continue }
      case let .scrolling(scrolling, start):
        line = scrolling
        guard line.count > 0 else { continue }
        index = UsageMarquee.wrapped(start + shown.step + column - UsageMarquee.inset, line.count)
      }
      let owner = line.owners[index]
      let mask = line.masks[index]
      guard owner >= 0, mask != 0, shown.colors.indices.contains(owner) else { continue }
      let color = shown.colors[owner]
      for row in 0..<rows where UsageLEDFont.isLit(mask, row: row) {
        let d = (top + row) * grid.columns + column
        if weight > target[d].w { target[d] = SIMD4(color.x, color.y, color.z, weight) }
      }
    }
  }

  private func sweep(grid: DotScopeGrid, progress: Double, still: Bool, ink: SIMD4<Float>) {
    if still {
      for d in target.indices { target[d].w *= Float(progress) }
      return
    }
    let front = Float(progress) * Float(grid.columns + 6)
    for column in 0..<grid.columns {
      let lit = min(1, max(0, (front - Float(column)) / 4))
      let beam = max(0, 1 - abs(front - Float(column)) / 1.5) * 0.35
      for row in 0..<grid.rows {
        let d = row * grid.columns + column
        target[d].w *= lit
        if beam > target[d].w { target[d] = SIMD4(ink.x, ink.y, ink.z, beam) }
      }
    }
  }

  private func uniforms(grid: DotScopeGrid, config: Config) -> Uniforms {
    Uniforms(
      grid: [grid.pitch, Float(grid.columns), Float(grid.rows), grid.scale],
      origin: [grid.originX, grid.originY, grid.width, grid.height],
      state: [isDark ? 1 : 0, config.highContrast ? 1.4 : 1, grid.height / 2, isDark ? 0.35 : 0.2],
      ink: config.palette.ink
    )
  }
}
