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
