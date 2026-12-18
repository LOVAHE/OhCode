import Foundation

nonisolated struct AgentActivityIdentity: Equatable, Sendable {
  typealias RGB = AgentActivityOrb.RGB

  static let hueBands: [ClosedRange<Double>] = [172...200, 236...325]
  static let darkChroma = (base: 0.38, core: 0.16)
  static let lightChroma = (base: 0.45, core: 0.22)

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
    let palette = dark ? AgentActivityOrb.dark : AgentActivityOrb.light
    let chroma = dark ? Self.darkChroma : Self.lightChroma
    return (
      Self.tint(hue, luma: Self.luma(palette.base), chroma: chroma.base),
      Self.tint(hue, luma: Self.luma(palette.core), chroma: chroma.core)
    )
  }

  static func luma(_ c: RGB) -> Double { c.x * 0.299 + c.y * 0.587 + c.z * 0.114 }

  static func tint(_ hue: Double, luma target: Double, chroma: Double) -> RGB {
    let full = Self.pure(hue)
    let color = RGB(repeating: target) + (full - RGB(repeating: luma(full))) * chroma
    return color.clamped(lowerBound: .zero, upperBound: RGB(1, 1, 1))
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
