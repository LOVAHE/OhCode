import Foundation
import SwiftUI

nonisolated enum ThinkingLine {
  static let maximumLength = 80
  private static let sentenceEnds: Set<Character> = [".", "!", "?", "…"]
  private static let closedSentenceEnds: Set<Character> = ["。", "！", "？"]
  private static let leadingNoise: Set<Character> = ["#", "*", "-", "+", ">", "`", "_", "•"]
  private static let trailingNoise: Set<Character> = ["*", "#", "`", "_"]

  static func current(_ sessionID: String) -> String? {
    AgentActivityLedger.shared.thinkingLine(sessionID)
  }

  static func latest(in buffer: String) -> String? {
    var complete: String?
    var current = ""
    var endsSentence = false
    for character in buffer {
      if character.isNewline || (endsSentence && character.isWhitespace) {
        if let line = clean(current) { complete = line }
        current = ""
        endsSentence = false
        continue
      }
      current.append(character)
      if closedSentenceEnds.contains(character) {
        if let line = clean(current) { complete = line }
        current = ""
        endsSentence = false
      } else {
        endsSentence = sentenceEnds.contains(character)
      }
    }
    return complete ?? clean(current)
  }

  static func clean(_ raw: String) -> String? {
    var text = raw
      .replacingOccurrences(of: "**", with: "")
      .replacingOccurrences(of: "__", with: "")
      .replacingOccurrences(of: "`", with: "")
    while let first = text.first, first.isWhitespace || leadingNoise.contains(first) { text.removeFirst() }
    while let last = text.last, last.isWhitespace || trailingNoise.contains(last) { text.removeLast() }
    text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard text.count > 3, text.contains(where: \.isLetter) else { return nil }
    guard text.count > maximumLength else { return text }
    let cut = String(text.prefix(maximumLength - 1))
    return cut.trimmingCharacters(in: .whitespaces) + "…"
  }

  static func trimmed(_ buffer: String) -> String {
    guard buffer.utf8.count > AgentActivityLedger.thinkingLimit * 2 else { return buffer }
    let tail = buffer.suffix(AgentActivityLedger.thinkingLimit)
    let boundary = tail.firstIndex { $0.isNewline || sentenceEnds.contains($0) || closedSentenceEnds.contains($0) }
    guard let boundary, tail.index(after: boundary) < tail.endIndex else { return String(tail) }
    return String(tail[tail.index(after: boundary)...])
  }
}

nonisolated struct ThinkingTypewriter: Equatable, Sendable {
  static let typingInterval = 1.0 / 40
  static let deletingInterval = 1.0 / 80
  static let hold: TimeInterval = 1.2
  static let pollInterval: TimeInterval = 0.25
  static let emptyPollInterval: TimeInterval = 0.5

  private(set) var line = ""
  private(set) var typed = 0
  private var isDeleting = false
  private var heldAt: TimeInterval?

  var text: String { String(line.prefix(typed)) }

  mutating func show(_ target: String?) {
    line = target ?? ""
    typed = line.count
    isDeleting = false
    heldAt = nil
  }

  mutating func step(toward target: String?, at now: TimeInterval) -> TimeInterval {
    guard let target else {
      show(nil)
      return Self.emptyPollInterval
    }
    if line.isEmpty {
      line = target
      typed = 1
      isDeleting = false
      heldAt = nil
      return Self.typingInterval
    }
    if isDeleting {
      if target.hasPrefix(text) {
        line = target
        isDeleting = false
        return advanceTyping(at: now)
      }
      if typed > 0 {
        typed -= 1
        return Self.deletingInterval
      }
      line = target
      typed = 0
      isDeleting = false
      return Self.typingInterval
    }
    if target != line, target.hasPrefix(line) {
      line = target
      heldAt = nil
    }
    if typed < line.count { return advanceTyping(at: now) }
    guard target != line else { return Self.pollInterval }
    let since = heldAt ?? now
    heldAt = since
    let held = now - since
    guard held >= Self.hold else { return min(Self.pollInterval, Self.hold - held) }
    isDeleting = true
    heldAt = nil
    return Self.deletingInterval
  }

  private mutating func advanceTyping(at now: TimeInterval) -> TimeInterval {
    typed = min(line.count, typed + 1)
    guard typed == line.count else { return Self.typingInterval }
    heldAt = now
    return Self.pollInterval
  }
}

@MainActor
enum ThinkingLineMemory {
  static var typed: [String: String] = [:]
}

struct ThinkingLineText: View {
  var sessionID: String
  var fallback: String
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.transcriptTimelineGate) private var timelineGate
  @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
  @State private var typewriter = ThinkingTypewriter()

  private struct Drive: Equatable {
    var sessionID: String
    var animates: Bool
    var isActive: Bool
  }

  var body: some View {
    let isActive = !(timelineGate?.isPaused ?? (scenePhase != .active))
    let animates = !reduceMotion && !lowPower
    let shown = typewriter.text
    Text(typewriter.line.isEmpty ? fallback : (shown.isEmpty ? " " : shown))
      .lineLimit(1)
      .truncationMode(.tail)
      .foregroundStyle(.secondary)
      .accessibilityLabel(fallback)
      .accessibilityValue(typewriter.line)
      .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
        let enabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        if lowPower != enabled { lowPower = enabled }
      }
      .task(id: Drive(sessionID: sessionID, animates: animates, isActive: isActive)) {
        guard isActive else { return }
        if typewriter.line.isEmpty, let target = ThinkingLine.current(sessionID),
           ThinkingLineMemory.typed[sessionID] == target {
          var seen = typewriter
          seen.show(target)
          typewriter = seen
        }
        while !Task.isCancelled {
          let target = ThinkingLine.current(sessionID)
          var next = typewriter
          let delay: TimeInterval
          if animates {
            delay = next.step(toward: target, at: Date.timeIntervalSinceReferenceDate)
          } else {
            next.show(target)
            delay = 1
          }
          if next != typewriter { typewriter = next }
          if !next.line.isEmpty, next.typed == next.line.count, ThinkingLineMemory.typed[sessionID] != next.line {
            ThinkingLineMemory.typed[sessionID] = next.line
          }
          try? await Task.sleep(for: .seconds(delay))
        }
      }
  }
}
