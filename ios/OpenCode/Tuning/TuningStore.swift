import Foundation
#if DEBUG
import Observation
import Synchronization
#endif

nonisolated final class TuningStore: Sendable {
  static let shared = TuningStore(defaults: .standard)

  init(defaults: UserDefaults?) {}

  var isEnabled: Bool { false }

  func value<Value>(of tunable: Tunable<Value>) -> Value { tunable.defaultValue }

  func register<Value>(_ tunables: Tunable<Value>...) {}

  func register(_ spring: TunableSpring) {}

#if DEBUG
  private let registrar = ObservationRegistrar()
  private let headerStyle = Mutex<SessionHeaderStyle?>(nil)

  /// Optional `/lab/header-style` override in DEBUG session-lab runs.
  var labHeaderStyle: SessionHeaderStyle? {
    registrar.access(self, keyPath: \.labHeaderStyle)
    return headerStyle.withLock { $0 }
  }

  func setLabHeaderStyle(_ style: SessionHeaderStyle?) {
    guard headerStyle.withLock({ $0 != style }) else { return }
    registrar.withMutation(of: self, keyPath: \.labHeaderStyle) {
      headerStyle.withLock { $0 = style }
    }
  }
#else
  var labHeaderStyle: SessionHeaderStyle? { nil }
#endif
}

#if DEBUG
nonisolated extension TuningStore: Observable {}
#endif
