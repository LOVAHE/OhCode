import CoreGraphics
import Foundation
import Testing
@testable import OpenCode

struct TouchProbeTests {
  @Test func typeNamesDropGenericsAndModulesButKeepTheSessionScreen() {
    #expect(TouchProbeFormat.typeName("_UIHostingView<ModifiedContent<DebugReplaceableView, _FlexFrameLayout>>") == "_UIHostingView")
    #expect(TouchProbeFormat.typeName("_UIHostingView<SessionView>") == "_UIHostingView<SessionView>")
    #expect(TouchProbeFormat.typeName("OpenCode.TranscriptCollectionView") == "TranscriptCollectionView")
  }

  @Test func throttleAllowsABurstThenOnePerSecondAndCountsWhatItDropped() {
    var throttle = TouchProbeThrottle(capacity: 2, perSecond: 1)
    #expect(throttle.take(now: 0) == 0)
    #expect(throttle.take(now: 0) == 0)
    #expect(throttle.take(now: 0.1) == nil)
    #expect(throttle.take(now: 0.5) == nil)
    #expect(throttle.take(now: 1.2) == 2)
    #expect(throttle.take(now: 1.3) == nil)
    #expect(throttle.take(now: 10) == 1)
  }

  @Test func throttleSkipsExpensiveExclusionsUntilRefilled() {
    var throttle = TouchProbeThrottle(capacity: 1, perSecond: 0.2)
    var inspections = 0
    #expect(throttle.take(now: 0, unless: { inspections += 1; return true }) == nil)
    #expect(throttle.tokens == 1)
    #expect(throttle.take(now: 0, unless: { inspections += 1; return false }) == 0)
    for time in [0.0, 1, 2, 3, 4] {
      #expect(throttle.take(now: time, unless: { inspections += 1; return false }) == nil)
    }
    #expect(inspections == 2)
    #expect(throttle.take(now: 5, unless: { inspections += 1; return false }) == 5)
    #expect(inspections == 3)
  }
}
