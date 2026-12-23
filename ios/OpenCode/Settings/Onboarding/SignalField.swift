/// A spring in duration and bounce (ω = 2π / duration, ζ = 1 − bounce),
/// stepped at a fixed 480 Hz like knobs' solver: a new target keeps the
/// position and velocity it has.
nonisolated struct FieldSpring: Equatable, Sendable {
  var value: Double
  var velocity: Double = 0
  var target: Double

  init(_ value: Double) {
    self.value = value
    self.target = value
  }

  mutating func step(_ dt: Double, _ spring: TunableSpring) {
    let omega = 2 * Double.pi / max(spring.duration.value, 0.02)
    let zeta = max(0.05, 1 - spring.bounce.value)
    var remaining = dt
    let h = 1.0 / 480
    while remaining > 1e-9 {
      let step = min(h, remaining)
      let acceleration = -omega * omega * (value - target) - 2 * zeta * omega * velocity
      velocity += acceleration * step
      value += velocity * step
      remaining -= step
    }
    if abs(value - target) < 1e-4, abs(velocity) < 1e-3 {
      value = target
      velocity = 0
    }
  }

  mutating func snap() {
    value = target
    velocity = 0
  }

  var isAtRest: Bool { value == target && velocity == 0 }
}
