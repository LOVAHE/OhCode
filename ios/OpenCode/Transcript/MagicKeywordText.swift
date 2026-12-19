import QuartzCore
import SwiftUI

struct MagicKeywordText: View {
  let text: String
  let matches: [MagicKeywordMatch]
  @Environment(\.sessionLinks) private var sessionLinks
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.transcriptTimelineGate) private var timelineGate
  @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

  static let minimumInterval: Double = 1.0 / 20

  static func keywordMatches(in text: String) -> [MagicKeywordMatch] {
    guard text.utf16.count <= MagicKeywordScanner.maximumLength,
          MagicKeyword.all.contains(where: { text.contains($0.word) }) else { return [] }
    return MagicKeywordScanner.matches(in: MagicKeywordProse.mask(Array(text.utf16)))
  }

  static func phase(at date: Date) -> Double {
    let time = CACurrentMediaTime() + date.timeIntervalSinceNow
    let phase = (time / MagicKeyword.sweepDuration).truncatingRemainder(dividingBy: 1)
    return phase < 0 ? phase + 1 : phase
  }

  static func stopIndex(letter: Int, of count: Int, phase: Double, stops: Int) -> Int {
    let position = (Double(letter) / Double(count) + phase).truncatingRemainder(dividingBy: 1)
    return Int(position * Double(stops)) % stops
  }

  var body: some View {
    let mentions = SessionMentionText.chips(text, context: sessionLinks)
    Group {
      if reduceMotion || lowPower {
        styled(mentions, phase: 0)
      } else {
        TimelineView(.animation(minimumInterval: Self.minimumInterval, paused: timelineGate?.isPaused == true)) { context in
          let _ = PerfRecording.redraw("MagicKeywordText")
          styled(mentions, phase: Self.phase(at: context.date))
        }
      }
    }
    .reportsSessionLinks(mentions?.ids ?? [], to: sessionLinks)
    .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
      let enabled = ProcessInfo.processInfo.isLowPowerModeEnabled
      if lowPower != enabled { lowPower = enabled }
    }
  }

  private func styled(_ mentions: SessionLinkText?, phase: Double) -> some View {
    let dark = colorScheme == .dark
    let content: Text
    if let mentions, let chips = SessionChipText.text(mentions.text, rest: { segment in
      let plain = String(segment.characters)
      return glowing(plain, matches: Self.keywordMatches(in: plain), phase: phase, dark: dark)
    }) {
      content = chips
    } else {
      content = glowing(text, matches: matches, phase: phase, dark: dark)
    }
    return content
      .font(.body)
      .sessionChips(mentions?.text ?? AttributedString())
  }

  private func glowing(_ text: String, matches: [MagicKeywordMatch], phase: Double, dark: Bool) -> Text {
    guard !matches.isEmpty else { return Text(verbatim: text) }
    let units = Array(text.utf16)
    var parts: [Text] = []
    var palettes: [String: [Color]] = [:]
    var cursor = 0
    for match in matches {
      let start = match.range.location
      let end = start + match.range.length
      guard start >= cursor, end <= units.count else { continue }
      if cursor < start {
        parts.append(Text(verbatim: String(decoding: units[cursor..<start], as: UTF16.self)))
      }
      let stops: [Color]
      if let cached = palettes[match.keyword.word] {
        stops = cached
      } else {
        stops = match.keyword.stops(dark: dark).map { Color(uiColor: $0) }
        palettes[match.keyword.word] = stops
      }
      let count = match.range.length
      for offset in 0..<count {
        let letter = String(decoding: units[(start + offset)..<(start + offset + 1)], as: UTF16.self)
        let color = stops[Self.stopIndex(letter: offset, of: count, phase: phase, stops: stops.count)]
        parts.append(Text(verbatim: letter).foregroundStyle(color))
      }
      cursor = end
    }
    if cursor < units.count {
      parts.append(Text(verbatim: String(decoding: units[cursor...], as: UTF16.self)))
    }
    return Text.concatenated(parts)
  }
}
