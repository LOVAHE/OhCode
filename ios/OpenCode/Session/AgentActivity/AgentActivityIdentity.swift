import Foundation

nonisolated struct AgentActivityIdentity: Equatable, Sendable {
  typealias RGB = AgentActivityOrb.RGB

  static let hueBands: [ClosedRange<Double>] = [56...100, 172...188, 244...330]
  static let darkTone = (base: (saturation: 0.62, value: 1.0), core: (saturation: 0.28, value: 1.0))
  static let lightTone = (base: (saturation: 0.85, value: 0.88), core: (saturation: 0.95, value: 0.66))

  var hue: Double

  init(key: String) {
    hue = Self.hue(for: key)
  }

  init(hue: Double) {
    self.hue = hue
  }

  static func phase(for key: String) -> Double {
    Double(spread(hash(key) ^ 0x9E37_79B9) % 3600) / 3600 * 2 * .pi
  }

  static func phase(fusing keys: [String]) -> Double? {
    guard let first = keys.first else { return nil }
    if keys.count == 1 { return Self.phase(for: first) }
    var x = 0.0, y = 0.0
    for key in keys {
      let angle = Self.phase(for: key)
      x += cos(angle); y += sin(angle)
    }
    let fused = atan2(y, x)
    return fused < 0 ? fused + 2 * .pi : fused
  }

  struct Motion: Equatable, Sendable {
    var speed: Double
    var heading: Double?
    var clockwise: Bool
  }

  static let speeds = 0.375...0.675

  static func motion(for key: String) -> Motion {
    let bits = spread(hash(key) ^ 0x2545_F491)
    let position = Double(bits & 0xFFFF) / 65535
    let heading = Double(spread(hash(key) ^ 0x5851_F42D) % 3600) / 3600 * 2 * .pi
    return Motion(
      speed: speeds.lowerBound * pow(speeds.upperBound / speeds.lowerBound, position),
      heading: heading,
      clockwise: bits >> 31 == 1
    )
  }

  static func motion(fusing keys: [String]) -> Motion? {
    guard let first = keys.first else { return nil }
    if keys.count == 1 { return Self.motion(for: first) }
    var signed = 0.0, total = 0.0, x = 0.0, y = 0.0
    for key in keys {
      let motion = Self.motion(for: key)
      signed += motion.clockwise ? motion.speed : -motion.speed
      total += motion.speed
      if let heading = motion.heading {
        x += cos(heading) * motion.speed; y += sin(heading) * motion.speed
      }
    }
    var heading: Double?
    if (x * x + y * y).squareRoot() > 1e-9 {
      let fused = atan2(y, x)
      heading = fused < 0 ? fused + 2 * .pi : fused
    }
    return Motion(speed: total / Double(keys.count), heading: heading, clockwise: signed >= 0)
  }

  static func hash(_ key: String) -> UInt32 {
    var value: UInt32 = 5381
    for byte in key.utf8 { value = (value &* 33) ^ UInt32(byte) }
    return value
  }

  static func spread(_ hash: UInt32) -> UInt32 {
    var x = hash
    x ^= x >> 16
    x = x &* 0x85EB_CA6B
    x ^= x >> 13
    x = x &* 0xC2B2_AE35
    x ^= x >> 16
    return x
  }

  static func hue(for key: String) -> Double {
    let span = hueBands.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
    var position = Double(spread(hash(key)) % 3600) / 3600 * span
    for band in hueBands {
      let width = band.upperBound - band.lowerBound
      if position < width { return band.lowerBound + position }
      position -= width
    }
    return hueBands[hueBands.count - 1].upperBound
  }

  func pair(dark: Bool) -> (base: RGB, core: RGB) {
    let tone = dark ? Self.darkTone : Self.lightTone
    return (
      Self.color(hue, saturation: tone.base.saturation, value: tone.base.value),
      Self.color(hue, saturation: tone.core.saturation, value: tone.core.value)
    )
  }

  static func color(_ hue: Double, saturation: Double, value: Double) -> RGB {
    let full = Self.pure(hue)
    return (RGB(repeating: 1) + (full - RGB(repeating: 1)) * saturation) * value
  }

  static func pure(_ hue: Double) -> RGB {
    var sector = (hue / 60).truncatingRemainder(dividingBy: 6)
    if sector < 0 { sector += 6 }
    let x = 1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1)
    switch Int(sector) {
    case 0: return RGB(1, x, 0)
    case 1: return RGB(x, 1, 0)
    case 2: return RGB(0, 1, x)
    case 3: return RGB(0, x, 1)
    case 4: return RGB(x, 0, 1)
    default: return RGB(1, 0, x)
    }
  }
}
