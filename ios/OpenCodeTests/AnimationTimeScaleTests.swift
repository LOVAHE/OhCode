import QuartzCore
import Testing
@testable import OpenCode

@MainActor
struct AnimationTimeScaleTests {
  @Test func defaultIsOneAndFastPathUntilScaled() {
    let clock = AnimationTimeScale()
    #expect(!clock.isActive)
    #expect(!clock.isScaled)
    #expect(clock.scale == 1.0)
    #expect(clock.scaledDelta(0.016) == 0.016)
    #expect(clock.now(at: 1_000) == 1_000)
    #expect(clock.referenceNow(at: 2_000) == 2_000)
  }

  @Test func virtualClockAndCALayerStayContinuousAndSynchronizedAcrossScaleChanges() {
    let clock = AnimationTimeScale()
    let layer = CALayer()
    layer.beginTime = 0
    layer.timeOffset = 0
    layer.speed = 1

    var mediaTime: CFTimeInterval = 100.0
    var refTime: TimeInterval = 500.0
    let transitions: [(scale: Double, realAdvance: CFTimeInterval)] = [
      (1.0, 1.0),
      (0.5, 2.0),   // +1.0 virtual s
      (0.25, 4.0),  // +1.0 virtual s
      (0.1, 5.0),   // +0.5 virtual s
      (1.0, 2.0),   // +2.0 virtual s (must not jump forward on return to 1x!)
    ]

    var expectedVirtualMedia = mediaTime
    var expectedVirtualRef = refTime

    for (targetScale, advance) in transitions {
      let beforeSwitch = clock.now(at: mediaTime)
      let applied = clock.setScale(targetScale, mediaTime: mediaTime, refTime: refTime, bypassAccessCheck: true)
      AnimationTimeScale.applyLayerSpeed(applied, to: layer, at: mediaTime)
      let afterSwitch = clock.now(at: mediaTime)
      let layerAtSwitch = layer.convertTime(mediaTime, from: nil)

      #expect(abs(afterSwitch - beforeSwitch) < 1e-6, "Virtual clock must not jump when switching to \(targetScale)x")
      #expect(abs(layerAtSwitch - afterSwitch) < 1e-4, "CALayer local time must match virtual clock at switch to \(targetScale)x")

      // Step frame by frame at 60 Hz across `advance` real seconds.
      var prevTarget: CFTimeInterval = mediaTime
      let steps = Int((advance * 60).rounded())
      for _ in 0..<steps {
        let nextMedia = mediaTime + (1.0 / 60.0)
        let sample = clock.sample(
          timestamp: mediaTime,
          targetTimestamp: nextMedia,
          previousTargetTimestamp: &prevTarget,
          maxFrames: 1
        )
        #expect(abs(sample.dt - (1.0 / 60.0) * targetScale) < 1e-6)
        mediaTime = nextMedia
        refTime += 1.0 / 60.0
      }
      expectedVirtualMedia += advance * targetScale
      expectedVirtualRef += advance * targetScale

      let vNow = clock.now(at: mediaTime)
      let rNow = clock.referenceNow(at: refTime)
      let layerNow = layer.convertTime(mediaTime, from: nil)
      #expect(abs(vNow - expectedVirtualMedia) < 1e-4)
      #expect(abs(rNow - expectedVirtualRef) < 1e-4)
      #expect(abs(layerNow - vNow) < 1e-3, "CALayer and display-link virtual clock must stay in lockstep at \(targetScale)x")
    }
  }

  @Test func labTimeScaleParsesArgumentsAndScalesVirtualWallDurations() {
    defer { AnimationTimeScale.shared.reset() }
    #expect(AnimationTimeScale.requestedLabScale(arguments: ["OpenCode", "-lab-time-scale", "0.25"], environment: [:]) == 0.25)
    #expect(AnimationTimeScale.requestedLabScale(arguments: ["OpenCode"], environment: ["OPENCODE_LAB_TIME_SCALE": "0.1"]) == 0.1)
    #expect(AnimationTimeScale.requestedLabScale(arguments: ["OpenCode", "-lab-time-scale", "0.01"], environment: [:]) == 0.05)
    #expect(AnimationTimeScale.requestedLabScale(arguments: ["OpenCode"], environment: [:]) == nil)

    let clock = AnimationTimeScale()
    #expect(clock.wallSeconds(forVirtual: 0.20) == 0.20)
    _ = clock.setScale(0.25, mediaTime: 10, refTime: 10, bypassAccessCheck: true)
    #expect(abs(clock.wallSeconds(forVirtual: 0.20) - 0.80) < 1e-6)
    _ = clock.setScale(0.1, mediaTime: 14, refTime: 14, bypassAccessCheck: true)
    #expect(abs(clock.wallSeconds(forVirtual: 0.075) - 0.75) < 1e-6)

    opencodeLabSetTimeScale(0.25)
    #expect(AnimationTimeScale.shared.scale == 0.25)
    opencodeLabSetTimeScale(1.0)
    #expect(AnimationTimeScale.shared.scale == 1.0)
  }
}
