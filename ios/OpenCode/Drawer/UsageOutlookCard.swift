import MetalKit
import SwiftUI

final class UsageRippleClock {
  struct Frame: Equatable {
    var progress: Float = 0
    var phase: Float = 0
    var energy: Float
  }

  var titleSize: CGSize = .zero
  private var frame: Frame?
  private var replays = 0
  private var lastFrame: CFTimeInterval?

  func pause() {
    lastFrame = nil
  }

  func advance(to now: CFTimeInterval, replays: Int, energy: Float) -> Frame {
    let elapsed = Float(max(0, now - (lastFrame ?? now)))
    lastFrame = now
    guard var next = frame, self.replays == replays else {
      let first = Frame(energy: energy)
      self.replays = replays
      frame = first
      return first
    }
    next.energy += (energy - next.energy) * (1 - exp(-3 * elapsed))
    let step = elapsed / UsageRippleRenderer.wave(energy: next.energy).duration
    next.progress = min(1, next.progress + step)
    next.phase += 2 * step
    if next.progress == 1 { next.phase.formTruncatingRemainder(dividingBy: 1) }
    frame = next
    return next
  }
}

struct UsageOutlookCard: View {
  let outlook: UsageOutlook
  let clock: UsageRippleClock
  let replays: Int
  var isCompact = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.isScreenHidden) private var isScreenHidden
  @Environment(\.self) private var environment
  @ScaledMetric(relativeTo: .largeTitle) private var height: CGFloat = 148
  @ScaledMetric(relativeTo: .title) private var compactHeight: CGFloat = 92
  @State private var titleSize: CGSize = .zero

  private static let compactRadius: CGFloat = 20
  private static let pageRadius: CGFloat = 24

  var body: some View {
    let color = tint
    ZStack {
      field(color: color)
      Text(outlook.title)
        .font(isCompact ? .title.weight(.bold) : .largeTitle.weight(.bold))
        .foregroundStyle(color)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.7)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
          titleSize = size
          clock.titleSize = size
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }
    .frame(maxWidth: .infinity, minHeight: isCompact ? compactHeight : height)
    .background {
      if isCompact {
        RoundedRectangle(cornerRadius: Self.compactRadius, style: .continuous)
          .fill(.fill.quaternary)
      }
    }
    .clipShape(.rect(cornerRadius: isCompact ? Self.compactRadius : 0, style: .continuous))
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isHeader)
    .accessibilityLabel(outlook.accessibilityLabel)
    .accessibilityIdentifier("usage-pace-headline")
  }

  private var tint: Color {
    switch outlook.verdict {
    case let .pace(advice): UsagePaceText.color(advice)
    case .measured: ThemePalette.text
    }
  }

  private func field(color: Color) -> some View {
    let dark = colorScheme == .dark
    let title = titleSize == .zero ? clock.titleSize : titleSize
    let lit = rgba(color)
    let toward: SIMD4<Float> = dark ? [1, 1, 1, 1] : [0, 0, 0, 1]
    let config = UsageRippleRenderer.Config(
      energy: Float(outlook.energy),
      tint: lit,
      tintCore: lit + (toward - lit) * (dark ? 0.45 : 0.3),
      ink: rgba(ThemePalette.text),
      clear: [Float(title.width / 2 + 14), Float(title.height / 2 + 10)],
      cornerRadius: Float(isCompact ? Self.compactRadius : Self.pageRadius),
      highContrast: contrast == .increased,
      replays: replays
    )
    return DotScopeMetalView(
      state: config,
      fps: UsageRippleRenderer.framesPerSecond,
      isStill: reduceMotion,
      isPaused: isScreenHidden || scenePhase != .active,
      isDark: dark,
      makeRenderer: { UsageRippleRenderer.make(clock: clock) }
    ) { renderer in
      renderer.config = config
      return true
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func rgba(_ color: Color) -> SIMD4<Float> {
    let resolved = color.resolve(in: environment)
    return [resolved.red, resolved.green, resolved.blue, 1]
  }
}

final class UsageRippleRenderer: NSObject, MTKViewDelegate, DotScopeMetalRenderer {
  struct Config: Equatable {
    var energy: Float
    var tint: SIMD4<Float>
    var tintCore: SIMD4<Float>
    var ink: SIMD4<Float>
    var clear: SIMD2<Float>
    var cornerRadius: Float
    var highContrast: Bool
    var replays: Int
  }

  private struct Uniforms {
    var grid: SIMD4<Float>
    var origin: SIMD4<Float>
    var wave: SIMD4<Float>
    var look: SIMD4<Float>
    var centre: SIMD4<Float>
    var tint: SIMD4<Float>, tintCore: SIMD4<Float>, ink: SIMD4<Float>
  }

  static let framesPerSecond = 30
  private static let pitch: Float = 3.5

  var device: MTLDevice { shared.device }
  private let shared: DotScopeMetalShared
  var config: Config?
  private let clock: UsageRippleClock
  var isDark = true
  var isStill = false

  nonisolated private static let sharedPipeline = DotScopeMetalShared.make(fragment: "usageRippleFragment")

  static func make(clock: UsageRippleClock) -> UsageRippleRenderer? {
    sharedPipeline.map { UsageRippleRenderer($0, clock: clock) }
  }

  private init(_ shared: DotScopeMetalShared, clock: UsageRippleClock) {
    self.shared = shared
    self.clock = clock
    super.init()
  }

  func resetClock() {
    clock.pause()
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    if isStill { view.setNeedsDisplay() }
  }

  nonisolated static func wave(energy: Float) -> (wavelength: Float, amplitude: Float, sharpness: Float, duration: Float) {
    let e = min(max(energy, 0), 1)
    return (mix(30, 13, e), mix(0.45, 1, e), mix(1.6, 5, e), mix(4.2, 2.6, e))
  }

  nonisolated private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float {
    a + (b - a) * t
  }

  func draw(in view: MTKView) {
    PerfRecording.redraw("UsageRipple", kind: "metal")
    guard let config else { return }
    let size = view.drawableSize
    let scale = Float(view.contentScaleFactor)
    guard size.width >= 1, size.height >= 1, scale > 0 else { return }

    let widthPx = Float(size.width), heightPx = Float(size.height)
    let widthPt = widthPx / scale, heightPt = heightPx / scale
    let pitchPx = max(3, (Self.pitch * scale).rounded())
    let cols = floor(widthPx / pitchPx), rows = floor(heightPx / pitchPx)
    let originX = floor((widthPx - cols * pitchPx) / 2), originY = floor((heightPx - rows * pitchPx) / 2)

    let frame = isStill
      ? UsageRippleClock.Frame(progress: 1, energy: config.energy)
      : clock.advance(to: AnimationTimeScale.shared.now(), replays: config.replays, energy: config.energy)
    let wave = Self.wave(energy: frame.energy)
    let centre = SIMD2<Float>(widthPt / 2, heightPt / 2)
    let reach = (centre.x * centre.x + centre.y * centre.y).squareRoot() + 2 * wave.wavelength
    let eased = 1 - (1 - frame.progress) * (1 - frame.progress)

    let uniforms = Uniforms(
      grid: [pitchPx, cols, rows, scale],
      origin: [originX, originY, widthPt, heightPt],
      wave: [reach * eased + frame.phase * wave.wavelength, wave.wavelength, wave.amplitude, wave.sharpness],
      look: [isDark ? 1 : 0, eased, config.cornerRadius, config.highContrast ? 1.25 : 1],
      centre: [centre.x, centre.y, max(config.clear.x, 1), max(config.clear.y, 1)],
      tint: config.tint, tintCore: config.tintCore, ink: config.ink
    )
    guard let commands = shared.queue.makeCommandBuffer() else { return }
    shared.encodeTriangle(in: view, commands: commands, uniforms: uniforms)
  }
}
