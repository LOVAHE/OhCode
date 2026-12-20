import Foundation

nonisolated struct UsageMarquee: Equatable, Sendable {
  enum Tone: Equatable, Sendable {
    case more
    case less
    case onPace
    case measured
  }

  struct Segment: Equatable, Sendable {
    var report: Int
    var name: String
    var full: String
    var short: String
    var tone: Tone
    var accessibility: String
  }

  struct Line: Equatable, Sendable {
    var masks: [UInt8]
    var owners: [Int]

    var count: Int { masks.count }
  }

  enum Layout: Equatable, Sendable {
    case fixed(Line, at: Int)
    case scrolling(Line, start: Int)

    var scrolls: Bool {
      if case .scrolling = self { return true }
      return false
    }
  }

  static let inset = 3
  static let gap = 14
  static let columnsPerSecond = 15.0
  static let cycle: TimeInterval = 4

  var segments: [Segment]
  var lead: Int

  init(segments: [Segment], lead: Int = 0) {
    self.segments = segments
    self.lead = segments.indices.contains(lead) ? lead : 0
  }

  init?(usage: OMPUsage, forecast: OMPUsageForecast?) {
    let segments = usage.reports.indices.map { Self.segment(usage.reports[$0], report: $0, forecast: forecast) }
    guard !segments.isEmpty else { return nil }
    let headline = UsagePaceHeadline.pick(usage: usage, forecast: forecast)
    let lead = headline.flatMap { headline in segments.firstIndex { usage.reports[$0.report].provider == headline.provider } }
    self.init(segments: segments, lead: lead ?? 0)
  }

  static func segment(_ report: OMPUsageReport, report index: Int, forecast: OMPUsageForecast?) -> Segment {
    let name = DrawerUsageText.providerName(report.provider)
    if let headline = UsagePaceHeadline.pick(report: report, forecast: forecast) {
      let verdict = UsagePaceText.verdict(headline.pace.advice)
      let percent = Self.percent(headline.pace.projectedAtReset)
      let tone: Tone = switch headline.pace.advice {
      case .more: .more
      case .less: .less
      case .onPace: .onPace
      }
      let window = headline.sharesProvider ? " \(headline.limit.label)" : ""
      return Segment(
        report: index,
        name: name,
        full: "\(name) · \(verdict) · \(percent)".uppercased(),
        short: "\(verdict) · \(percent)".uppercased(),
        tone: tone,
        accessibility: "\(name)\(window): \(UsagePaceText.accessibilitySummary(headline.pace))"
      )
    }
    if let used = report.limits.compactMap(\.usedFraction).max() {
      let percent = Self.percent(min(max(used, 0), 1))
      return Segment(
        report: index,
        name: name,
        full: "\(name) · \(percent) used".uppercased(),
        short: "\(percent) used".uppercased(),
        tone: .measured,
        accessibility: "\(name): \(DrawerUsageText.percent(min(max(used, 0), 1))) used"
      )
    }
    return Segment(report: index, name: name, full: name.uppercased(), short: name.uppercased(), tone: .measured, accessibility: name)
  }

  static func percent(_ fraction: Double) -> String {
    let value = fraction.isFinite ? Int((max(fraction, 0) * 100).rounded()) : 0
    return "\(min(value, 9_999))%"
  }

  func line(_ index: Int, short: Bool) -> Line {
    let segment = segments[index]
    let masks = UsageLEDFont.columns(short ? segment.short : segment.full)
    return Line(masks: masks, owners: Array(repeating: index, count: masks.count))
  }

  func layout(columns: Int, still: Bool, shown: Int) -> Layout {
    let room = max(0, columns - 2 * Self.inset)
    if still || segments.count == 1 {
      let index = still && segments.indices.contains(shown) ? shown : segments.count == 1 ? 0 : lead
      let full = line(index, short: false)
      let fitting = full.count <= room ? full : line(index, short: true)
      if fitting.count <= room {
        return .fixed(fitting, at: (columns - fitting.count) / 2)
      }
      if still {
        return .fixed(fitting, at: Self.inset)
      }
      return .scrolling(Self.looped([fitting]), start: 0)
    }
    var start = 0
    var parts: [Line] = []
    for index in segments.indices {
      if index == lead { start = parts.reduce(0) { $0 + $1.count + Self.gap } }
      parts.append(line(index, short: false))
    }
    return .scrolling(Self.looped(parts), start: start)
  }

  func owner(atColumn column: Int, columns: Int, still: Bool, shown: Int, step: Int) -> Int? {
    switch layout(columns: columns, still: still, shown: shown) {
    case let .fixed(line, at):
      let index = column - at
      guard line.owners.indices.contains(index) else { return nil }
      return line.owners[index]
    case let .scrolling(line, start):
      guard line.count > 0 else { return nil }
      let owner = line.owners[Self.wrapped(start + step + column - Self.inset, line.count)]
      return owner >= 0 ? owner : nil
    }
  }

  static func step(elapsed: TimeInterval) -> Int {
    Int((max(0, elapsed) * columnsPerSecond).rounded(.down))
  }

  static func shown(elapsed: TimeInterval, lead: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    return wrapped(lead + Int(((max(0, elapsed) + 0.01) / cycle).rounded(.down)), count)
  }

  static func wrapped(_ value: Int, _ count: Int) -> Int {
    let remainder = value % count
    return remainder < 0 ? remainder + count : remainder
  }

  private static func looped(_ parts: [Line]) -> Line {
    var line = Line(masks: [], owners: [])
    for part in parts {
      line.masks += part.masks + Array(repeating: 0, count: gap)
      line.owners += part.owners + Array(repeating: -1, count: gap)
    }
    return line
  }
}

nonisolated enum UsageLEDFont {
  static let rows = 7

  static func columns(_ text: String) -> [UInt8] {
    var columns: [UInt8] = []
    for character in text.uppercased() {
      let glyph = glyphs[character] ?? glyphs["?"] ?? []
      if !columns.isEmpty { columns.append(0) }
      columns += glyph
    }
    return columns
  }

  static func isLit(_ mask: UInt8, row: Int) -> Bool {
    mask & (1 << UInt8(row)) != 0
  }

  private static let glyphs: [Character: [UInt8]] = bitmaps.mapValues(columnMasks)

  private static func columnMasks(_ rows: [String]) -> [UInt8] {
    let width = rows.map(\.count).max() ?? 0
    return (0..<width).map { column in
      var mask: UInt8 = 0
      for (row, line) in rows.enumerated() {
        let bits = Array(line)
        if column < bits.count, bits[column] == "1" { mask |= 1 << UInt8(row) }
      }
      return mask
    }
  }

  private static let bitmaps: [Character: [String]] = [
    "A": ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
    "B": ["11110", "10001", "10001", "11110", "10001", "10001", "11110"],
    "C": ["01110", "10001", "10000", "10000", "10000", "10001", "01110"],
    "D": ["11100", "10010", "10001", "10001", "10001", "10010", "11100"],
    "E": ["11111", "10000", "10000", "11110", "10000", "10000", "11111"],
    "F": ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
    "G": ["01110", "10001", "10000", "10111", "10001", "10001", "01111"],
    "H": ["10001", "10001", "10001", "11111", "10001", "10001", "10001"],
    "I": ["111", "010", "010", "010", "010", "010", "111"],
    "J": ["00111", "00010", "00010", "00010", "00010", "10010", "01100"],
    "K": ["10001", "10010", "10100", "11000", "10100", "10010", "10001"],
    "L": ["10000", "10000", "10000", "10000", "10000", "10000", "11111"],
    "M": ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
    "N": ["10001", "10001", "11001", "10101", "10011", "10001", "10001"],
    "O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
    "P": ["11110", "10001", "10001", "11110", "10000", "10000", "10000"],
    "Q": ["01110", "10001", "10001", "10001", "10101", "10010", "01101"],
    "R": ["11110", "10001", "10001", "11110", "10100", "10010", "10001"],
    "S": ["01111", "10000", "10000", "01110", "00001", "00001", "11110"],
    "T": ["11111", "00100", "00100", "00100", "00100", "00100", "00100"],
    "U": ["10001", "10001", "10001", "10001", "10001", "10001", "01110"],
    "V": ["10001", "10001", "10001", "10001", "10001", "01010", "00100"],
    "W": ["10001", "10001", "10001", "10101", "10101", "10101", "01010"],
    "X": ["10001", "10001", "01010", "00100", "01010", "10001", "10001"],
    "Y": ["10001", "10001", "01010", "00100", "00100", "00100", "00100"],
    "Z": ["11111", "00001", "00010", "00100", "01000", "10000", "11111"],
    "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
    "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
    "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
    "3": ["11111", "00010", "00100", "00010", "00001", "10001", "01110"],
    "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
    "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
    "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
    "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
    "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
    "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
    "%": ["11000", "11001", "00010", "00100", "01000", "10011", "00011"],
    "·": ["0", "0", "0", "1", "0", "0", "0"],
    "-": ["000", "000", "000", "111", "000", "000", "000"],
    "+": ["00000", "00100", "00100", "11111", "00100", "00100", "00000"],
    ".": ["0", "0", "0", "0", "0", "0", "1"],
    ":": ["0", "0", "1", "0", "1", "0", "0"],
    "/": ["00001", "00010", "00010", "00100", "01000", "01000", "10000"],
    "?": ["01110", "10001", "00001", "00010", "00100", "00000", "00100"],
    " ": ["00", "00", "00", "00", "00", "00", "00"],
  ]
}
