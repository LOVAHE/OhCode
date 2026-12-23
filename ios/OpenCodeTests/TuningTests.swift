import Testing
import UIKit
@testable import OpenCode

@MainActor
struct TuningStoreTests {
  @Test func drawerMotionTunablesDefaultToNativeLiterals() {
    #expect(DrawerTunables.cardOpenScale.value == 0.96)
    #expect(DrawerTunables.dimDark.value == 0.7)
    #expect(DrawerTunables.dimLight.value == 0.6)
    #expect(DrawerTunables.dimPower.value == 1.3)
    #expect(abs(DrawerCardScale.scale(progress: 0, reducedMotion: false) - 1.0) < 1e-6)
    #expect(abs(DrawerCardScale.scale(progress: 0.5, reducedMotion: false) - 0.98) < 1e-6)
    #expect(abs(DrawerCardScale.scale(progress: 1, reducedMotion: false) - 0.96) < 1e-6)
    #expect(DrawerCardScale.scale(progress: 1, reducedMotion: true) == 1)
    #expect(DrawerCardScale.transform(offset: 330, scale: 0.96).tx == 330)
    #expect(DrawerCardScale.transform(offset: 0, scale: 1) == .identity)
    #expect(abs(DrawerDim.maximum(for: UITraitCollection(userInterfaceStyle: .dark)) - 0.7) < 1e-6)
    #expect(abs(DrawerDim.maximum(for: UITraitCollection(userInterfaceStyle: .light)) - 0.6) < 1e-6)
    #expect(abs(DrawerDim.alpha(progress: 0, maximum: 0.7) - 0.7) < 1e-6)
    #expect(abs(DrawerDim.alpha(progress: 1, maximum: 0.7)) < 1e-6)
  }
}
