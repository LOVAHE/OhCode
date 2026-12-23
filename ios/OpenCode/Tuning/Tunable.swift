import CoreGraphics
import SwiftUI

nonisolated struct Tunable<Value: TunableValue>: Sendable {
  let defaultValue: Value
  let range: ClosedRange<Double>?

  init(_ key: String, _ label: String, default defaultValue: Value, in range: ClosedRange<Double>? = nil, step: Double? = nil) {
    self.defaultValue = defaultValue
    self.range = range
  }

  var value: Value { defaultValue }
}

nonisolated struct TunableSpring: Sendable {
  let duration: Tunable<Double>
  let bounce: Tunable<Double>

  init(_ key: String, _ label: String, duration: Double, bounce: Double) {
    self.duration = Tunable(key, label, default: duration, in: 0.05...2, step: 0.01)
    self.bounce = Tunable(key, label, default: bounce, in: -0.5...0.9, step: 0.01)
  }

  var spring: Spring { Spring(duration: duration.value, bounce: bounce.value) }
  var animation: Animation { .spring(duration: duration.value, bounce: bounce.value) }
}

/// A type a `Tunable` can hold.
nonisolated protocol TunableValue: Sendable, Equatable {}

nonisolated extension Double: TunableValue {}

nonisolated extension CGFloat: TunableValue {}

nonisolated extension Int: TunableValue {}

nonisolated extension Bool: TunableValue {}

/// A string enum as a tunable: `enum EdgeStyle: String, TunableChoice { case soft, hard }`.
nonisolated protocol TunableChoice: TunableValue, CaseIterable, RawRepresentable where RawValue == String {}
