import Foundation
import MetalKit
import SwiftUI
import Testing
@testable import OpenCode

struct DotScopeSimulationTests {
  @Test @MainActor func coveredScopeDrawMeasurement() async throws {
    let renderer = try #require(DotScopeRenderer.make())
    let counter = ScopeDrawCounter(renderer)
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    window.rootViewController = controller
    let ancestor = UIView(frame: CGRect(x: 0, y: 100, width: 390, height: 56))
    let scope = MTKView.makeDotScope(device: renderer.device, delegate: counter)
    scope.frame = ancestor.bounds
    ancestor.addSubview(scope)
    controller.view.addSubview(ancestor)
    window.isHidden = false
    defer { scope.isPaused = true; scope.delegate = nil; window.isHidden = true; window.rootViewController = nil }
    try await Task.sleep(for: .seconds(1))
    let visible = counter.draws
    ancestor.isHidden = true
    #expect(scope.isPaused)
    counter.draws = 0
    try await Task.sleep(for: .seconds(1))
    let covered = counter.draws
    counter.draws = 0
    try await Task.sleep(for: .seconds(1))
    let settled = counter.draws
    print("PERF_SCOPE visible=\(visible) covered=\(covered) settled=\(settled) paused=\(scope.isPaused)")
    #expect(visible > 0)
    #expect(covered == 0)
    #expect(settled == 0)
    ancestor.isHidden = false
    #expect(!scope.isPaused)
    counter.draws = 0
    try await Task.sleep(for: .milliseconds(250))
    #expect(counter.draws > 0)
    scope.removeFromSuperview()
    #expect(scope.isPaused)
  }

  @Test @MainActor func coveredScopeEnvironmentPausesMetalDisplayLink() async throws {
    let counter = ScopeDrawCounter(try #require(DotScopeRenderer.make()))
    func content(covered: Bool, still: Bool = false) -> AnyView {
      AnyView(DotScopeMetalView(
        state: 0, isStill: still, isPaused: false, isDark: true,
        makeRenderer: { counter }, configure: { _ in true }
      ).frame(width: 390, height: 56).environment(\.dotScopeCovered, covered))
    }
    func findScope(_ view: UIView) -> DotScopeMTKView? {
      if let scope = view as? DotScopeMTKView { return scope }
      return view.subviews.lazy.compactMap(findScope).first
    }
    let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
    let host = UIHostingController(rootView: content(covered: false))
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true; window.rootViewController = nil }
    try await Task.sleep(for: .milliseconds(250))
    let scope = try #require(findScope(host.view))
    #expect(!scope.isPaused)
    host.rootView = content(covered: true)
    try await Task.sleep(for: .milliseconds(250))
    #expect(scope.isPaused)
    let coveredDraws = counter.draws
    try await Task.sleep(for: .milliseconds(250))
    #expect(counter.draws == coveredDraws)
    host.rootView = content(covered: false)
    try await Task.sleep(for: .milliseconds(250))
    #expect(!scope.isPaused)
    #expect(counter.draws > coveredDraws)
    host.rootView = content(covered: false, still: true)
    try await Task.sleep(for: .milliseconds(250))
    #expect(scope.isPaused)
  }

  /// An explicit `isActive` override lets `OpenCodeShare` follow
  /// `NSExtensionHost` notifications even if SwiftUI resets `\.scenePhase`.
  @Test @MainActor func explicitIsActiveOverridesScenePhase() async throws {
    _ = try #require(DotScopeRenderer.make())
    func content(isActive: Bool?, phase: ScenePhase) -> AnyView {
      AnyView(
        DotScopeView(mode: .dictation(leadingInset: 50, trailingInset: 96), isActive: isActive)
          .frame(width: 390, height: 56)
          .environment(\.scenePhase, phase)
      )
    }
    func findScope(_ view: UIView) -> DotScopeMTKView? {
      if let scope = view as? DotScopeMTKView { return scope }
      return view.subviews.lazy.compactMap(findScope).first
    }
    let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
    let host = UIHostingController(rootView: content(isActive: true, phase: .background))
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true; window.rootViewController = nil }
    #expect(await eventually { findScope(host.view)?.isPaused == false })
    let scope = try #require(findScope(host.view))

    host.rootView = content(isActive: false, phase: .active)
    #expect(await eventually { scope.isPaused })

    host.rootView = content(isActive: nil, phase: .background)
    #expect(await eventually { scope.isPaused })

    host.rootView = content(isActive: nil, phase: .active)
    #expect(await eventually { !scope.isPaused })
  }

  /// Mounting under an initially transparent ancestor (such as an insertion
  /// opacity transition) wakes the display link once the ancestor becomes visible.
  @Test @MainActor func scopeWakesAfterTransparentAncestorReveals() async throws {
    let renderer = try #require(DotScopeRenderer.make())
    let counter = ScopeDrawCounter(renderer)
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    window.rootViewController = controller
    let ancestor = UIView(frame: CGRect(x: 0, y: 100, width: 390, height: 56))
    ancestor.layer.opacity = 0
    let scope = MTKView.makeDotScope(device: renderer.device, delegate: counter)
    scope.frame = ancestor.bounds
    ancestor.addSubview(scope)
    controller.view.addSubview(ancestor)
    window.isHidden = false
    defer { scope.isPaused = true; scope.delegate = nil; window.isHidden = true; window.rootViewController = nil }

    scope.setRendering(isStill: false, isPaused: false, redraw: true)
    #expect(scope.isPaused)
    #expect(counter.draws == 0)

    ancestor.layer.opacity = 1
    #expect(await eventually { !scope.isPaused && counter.draws > 0 })
  }

  @Test(arguments: [false, true]) @MainActor
  func browserAndCatchUpPauseScopesAndUnhideRedraws(still: Bool) async throws {
    let counter = ScopeDrawCounter(try #require(DotScopeRenderer.make()))
    let content = DotScopeMetalView(
      state: 0, isStill: still, isPaused: false, isDark: true,
      makeRenderer: { counter }, configure: { _ in true }
    ).frame(width: 390, height: 56)
    let controller = SessionDrawerViewController(
      content: content, drawer: Color.black, chrome: Color.gray,
      preview: { _ in Color.clear }, width: 330, reducedMotion: true, isPresented: false
    )
    let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
    window.rootViewController = controller
    window.isHidden = false
    defer {
      controller.updateCatchUp(nil, animated: false)
      window.isHidden = true
      window.rootViewController = nil
    }
    controller.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    func findScope(_ view: UIView) -> DotScopeMTKView? {
      if let scope = view as? DotScopeMTKView { return scope }
      return view.subviews.lazy.compactMap(findScope).first
    }
    let scope = try #require(findScope(controller.view))
    #expect(counter.draws > 0)
    // The same page container and browser ID path HomeView uses. No manual
    // setRendering call or coverage environment injection hides the root.
    // The push lands (and hides the root) when its 250 ms Reduce Motion fade
    // completes, which a slower simulator runs late (about 480 ms on an M2 Max
    // with iOS 26.5): wait for the landing.
    controller.pageStack.update([SessionStackPage(id: BrowserPage.stackID(UUID()), view: AnyView(Color.white))])
    #expect(await eventually { !scope.isEffectivelyVisible })
    #expect(scope.isPaused)
    let beforeBrowser = counter.draws
    try await Task.sleep(for: .milliseconds(250))
    #expect(counter.draws == beforeBrowser)
    controller.pageStack.update([])
    #expect(await eventually { scope.isEffectivelyVisible })
    #expect(scope.isPaused == still)
    #expect(await eventually { counter.draws > beforeBrowser }, "Reduce Motion must redraw after the ancestor unhides")

    // Catch Up's empty stage hides the live root card with alpha, not isHidden.
    controller.updateCatchUp(.init(queue: [], undoDirection: nil, onDismiss: { _ in }, onUndo: {}, onExit: {}), animated: false)
    #expect(!scope.isEffectivelyVisible)
    #expect(scope.isPaused)
    let beforeCatchUp = counter.draws
    try await Task.sleep(for: .milliseconds(250))
    #expect(counter.draws == beforeCatchUp)
    controller.updateCatchUp(nil, animated: false)
    try await Task.sleep(for: .milliseconds(300))
    #expect(scope.isEffectivelyVisible)
    #expect(scope.isPaused == still)
    #expect(counter.draws > beforeCatchUp)
  }

  private let grid = DotScopeGrid(pixelWidth: 1248, pixelHeight: 168, scale: 3)

  /// The renderer lights the grid on the GPU from the simulation's beam
  /// samples: the picture must match the CPU's, frame for frame.
  @Test @MainActor func gpuLightsTheGridLikeTheCPU() throws {
    let shared = try #require(DotScopeMetalShared.make(fragment: "dotScopeFragment"))
    let compute = try #require(DotScopeMetalShared.makeCompute(kernel: "dotScopeBeam"))
    let field = DotScopeBeamField(shared, pipeline: compute.pipeline)
    #expect(field.prepare(grid) == grid)
    var cpu = DotScopeSimulation(), gpu = DotScopeSimulation.lightingOnGPU()
    var reference = [SIMD4<Float>](repeating: .zero, count: grid.count)
    var worst: Float = 0, total: Float = 0, beams = 0, lit: Float = 0, outliers = 0
    for n in 0..<120 {
      let syllable = Float(abs(sin(Double(n) / 60 * .pi * 4.4)))
      let you = n < 80 ? 0.3 + 0.6 * syllable : 0, agent: Float = n > 40 ? 0.5 * syllable : 0
      // Uneven frames, as a busy main thread gives.
      let frame = n % 7 == 3 ? 3.0 / 60 : 1.0 / 60
      cpu.advance(by: frame, you: you, agent: agent, connected: true)
      gpu.advance(by: frame, you: you, agent: agent, connected: true)
      reference.withUnsafeMutableBufferPointer { cpu.render(grid: grid, into: $0) }
      let batch = gpu.takeBeams(grid: grid)
      beams += batch.count
      let commands = try #require(field.encode(batch, grid: grid))
      commands.commit()
      commands.waitUntilCompleted()
      let drawn = try #require(field.lit).contents().assumingMemoryBound(to: SIMD4<Float>.self)
      for index in 0..<grid.count {
        let a = drawn[index], b = reference[index]
        let difference = max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z), abs(a.w - b.w))
        worst = max(worst, difference)
        total += difference
        if difference > 0.01 { outliers += 1 }
        lit += b.x + b.y
      }
    }
    let compared = 120 * grid.count, mean = total / Float(compared)
    print("PERF_DOTSCOPE_GPU frames=120 beams=\(beams) dots=\(grid.count) mean=\(mean) worst=\(worst) outliers=\(outliers)/\(compared)")
    #expect(beams > 120 * 2, "Sampled at 120 Hz, primed once")
    #expect(lit > 1000, "Something lit to compare")
    // The GPU's fused multiply-adds can flip a dot's nearest trace sample on
    // a near tie, lighting it from its neighbour for a while: rare and small.
    #expect(mean < 1e-4, "\(mean)")
    #expect(outliers * 1_000 < compared, "\(outliers) of \(compared) dot-frames off by over 0.01")
    #expect(worst < 0.35, "\(worst)")
  }

  @Test @MainActor func quietScopesHalveTheirRateAndCoveringSheetsPauseThem() async throws {
    let renderer = try #require(DotScopeRenderer.make())
    let counter = ScopeDrawCounter(renderer)
    let scope = MTKView.makeDotScope(device: renderer.device, fps: 60, delegate: counter)
    #expect(scope.preferredFramesPerSecond == 60)
    scope.isQuiet = true
    #expect(scope.preferredFramesPerSecond == 30)
    scope.isQuiet = false
    #expect(scope.preferredFramesPerSecond == 60)
    #expect(!DotScopeRenderer.isQuiet(lastHeard: 10, now: 11))
    #expect(DotScopeRenderer.isQuiet(lastHeard: 10, now: 10 + DotScopeRenderer.quietAfter + 0.01))

    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
    let controller = UIViewController()
    window.rootViewController = controller
    scope.frame = CGRect(x: 0, y: 800, width: 390, height: 56)
    controller.view.addSubview(scope)
    window.isHidden = false
    defer { scope.isPaused = true; scope.delegate = nil; window.isHidden = true; window.rootViewController = nil }
    #expect(await eventually(wallClock: true) { counter.draws > 0 })
    #expect(!scope.isCoveredBySheet)
    let sheet = UIViewController()
    sheet.view.backgroundColor = .white
    sheet.sheetPresentationController?.detents = [.large()]
    controller.present(sheet, animated: false)
    #expect(await eventually(wallClock: true) { scope.isUnderSheet })
    #expect(scope.preferredFramesPerSecond == DotScopeMTKView.sheetCheckRate)
    let covered = counter.draws
    try await Task.sleep(for: .milliseconds(300))
    #expect(counter.draws == covered, "No frame work under the sheet")
    sheet.dismiss(animated: false)
    #expect(await eventually(wallClock: true) { counter.draws > covered })
    #expect(!scope.isUnderSheet)
    #expect(scope.preferredFramesPerSecond == 60)
  }

  private func field(_ simulation: inout DotScopeSimulation) -> [SIMD2<Float>] {
    var field = [SIMD4<Float>](repeating: .zero, count: grid.count)
    field.withUnsafeMutableBufferPointer { simulation.render(grid: grid, into: $0) }
    return field.map { SIMD2($0.x, $0.y) }
  }

  /// Summed light per voice over the left and right thirds of the bar.
  private func light(_ field: [SIMD2<Float>]) -> (left: SIMD2<Float>, right: SIMD2<Float>) {
    var left = SIMD2<Float>.zero, right = SIMD2<Float>.zero
    for j in 0..<grid.rows {
      for i in 0..<grid.columns {
        let value = field[j * grid.columns + i]
        if i < grid.columns / 3 { left += value } else if i >= grid.columns * 2 / 3 { right += value }
      }
    }
    return (left, right)
  }

  /// Rows away from the centre line that the brightest dot of each column sits, at most.
  private func swing(_ field: [SIMD2<Float>]) -> Float {
    let mid = Float(grid.rows - 1) / 2
    var widest: Float = 0
    for i in 0..<grid.columns {
      for k in 0..<2 {
        var best: Float = -1, row = 0
        for j in 0..<grid.rows where field[j * grid.columns + i][k] > best {
          best = field[j * grid.columns + i][k]
          row = j
        }
        widest = max(widest, abs(Float(row) - mid))
      }
    }
    return widest
  }

  @Test func gridMatchesThePrototypeAtBarSize() {
    #expect(grid.pitch == 11)
    #expect(grid.columns == 113)
    #expect(grid.rows == 13, "Odd, so a flat line sits on the centre row")
    #expect(grid.width == 416)
  }

  @Test func sameInputsGiveTheSamePicture() {
    var a = DotScopeSimulation(), b = DotScopeSimulation()
    // Different frame pacing, same total time.
    for _ in 0..<120 { a.advance(by: 1.0 / 60, you: 0.6, agent: 0.2, connected: true) }
    for _ in 0..<240 { b.advance(by: 1.0 / 120, you: 0.6, agent: 0.2, connected: true) }
    #expect(field(&a) == field(&b))
  }

  @Test func quietCallIsTwoNearFlatLines() {
    var simulation = DotScopeSimulation()
    for _ in 0..<240 { simulation.advance(by: 1.0 / 60, you: 0, agent: 0, connected: true) }
    #expect(swing(field(&simulation)) <= 1.5)
    var still = DotScopeSimulation.still(connected: true)
    #expect(swing(field(&still)) <= 1.5)
  }

  @Test func eachVoiceIsStrongestOnItsOwnSide() {
    var you = DotScopeSimulation()
    for n in 0..<90 {
      let syllable = Float(abs(sin(Double(n) / 60 * .pi * 4.4)))
      you.advance(by: 1.0 / 60, you: 0.3 + 0.6 * syllable, agent: 0, connected: true)
    }
    let field = field(&you)
    let lit = light(field)
    #expect(lit.left.x > lit.right.x * 1.5)
    #expect(swing(field) >= 3)
  }

  @Test func phosphorLeavesFadingTrails() {
    var simulation = DotScopeSimulation()
    _ = field(&simulation)
    for n in 0..<60 {
      let syllable = Float(abs(sin(Double(n) / 60 * .pi * 4.4)))
      simulation.advance(by: 1.0 / 60, you: 0.3 + 0.6 * syllable, agent: 0, connected: true)
    }
    var rendered = [SIMD4<Float>](repeating: .zero, count: grid.count)
    rendered.withUnsafeMutableBufferPointer { simulation.render(grid: grid, into: $0) }
    // Some dots are lit only by afterglow: bright, but not fresh.
    #expect(rendered.contains { $0.x > 0.3 && $0.z < 0.5 })
    #expect(rendered.contains { $0.x > 0.3 && $0.z > 0.95 })
  }

  @Test func glowSwellsWithItsVoiceAndSettles() {
    var simulation = DotScopeSimulation()
    for _ in 0..<60 { simulation.advance(by: 1.0 / 60, you: 0.8, agent: 0, connected: true) }
    #expect(simulation.glow.x > 0.4)
    #expect(simulation.glow.y < 0.05)
    for _ in 0..<360 { simulation.advance(by: 1.0 / 60, you: 0, agent: 0, connected: true) }
    #expect(simulation.glow.x < 0.1)
  }

  @Test func providedBandsReplaceTheStandIn() {
    var lows = DotScopeSimulation(), highs = DotScopeSimulation()
    let low = (0..<16).map { $0 < 4 ? Float(0.9) : 0.1 }, high = (0..<16).map { $0 >= 12 ? Float(0.9) : 0.1 }
    for _ in 0..<60 {
      lows.advance(by: 1.0 / 60, you: 0.7, agent: 0, youBands: low, connected: true)
      highs.advance(by: 1.0 / 60, you: 0.7, agent: 0, youBands: high, connected: true)
    }
    #expect(lows.you.bands[0] > 0.8)
    #expect(field(&lows) != field(&highs))
  }
}

@MainActor private final class ScopeDrawCounter: NSObject, MTKViewDelegate, DotScopeMetalRenderer {
  let renderer: DotScopeRenderer
  var draws = 0
  init(_ renderer: DotScopeRenderer) { self.renderer = renderer }
  var device: MTLDevice { renderer.device }
  var isDark: Bool {
    get { renderer.isDark }
    set { renderer.isDark = newValue }
  }
  var isStill: Bool {
    get { renderer.isStill }
    set { renderer.isStill = newValue }
  }
  func resetClock() { renderer.resetClock() }
  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    renderer.mtkView(view, drawableSizeWillChange: size)
  }
  func draw(in view: MTKView) {
    draws += 1
    renderer.draw(in: view)
  }
}
