import ComposableArchitecture
import SwiftUI

extension EnvironmentValues {
#if !APP_STORE
  @Entry var tuningOverlay: TuningOverlay = MainActor.assumeIsolated { TuningOverlay.shared }
#endif
  @Entry var tuningStore: TuningStore = MainActor.assumeIsolated { TuningStore.shared }
#if DEBUG
  @Entry var motionXRay: MotionXRay = MainActor.assumeIsolated { MotionXRay.shared }
#endif
}
