import Foundation
import SwiftUI

nonisolated enum ActivityLine {
  static func current(_ sessionID: String) -> String? {
    AgentActivityLedger.shared.intent(sessionID)
  }

  static func changes(_ sessionID: String) -> AsyncStream<Void> {
    AgentActivityLedger.shared.intentChanges(sessionID)
  }

  static func jobs(_ sessionID: String) -> SessionJobLines {
    AgentActivityLedger.shared.jobs(sessionID)
  }

  static func jobChanges(_ sessionID: String) -> AsyncStream<Void> {
    AgentActivityLedger.shared.jobChanges(sessionID)
  }
}

nonisolated struct ActivityTypewriter: Equatable, Sendable {
  static let typingInterval = 1.0 / 40
  static let deletingInterval = 1.0 / 80
  static let hold: TimeInterval = 1.2
  static let pollInterval: TimeInterval = 0.25
  static let emptyPollInterval: TimeInterval = 0.5
  static let frameInterval: TimeInterval = 1.0 / 20

  private(set) var line = ""
  private(set) var typed = 0
  private var isDeleting = false
  private var heldAt: TimeInterval?

  var text: String { String(line.prefix(typed)) }

  func rests(on target: String?) -> Bool {
    guard let target else { return line.isEmpty }
    return !isDeleting && line == target && typed == line.count
  }

  mutating func advance(toward target: String?, at now: TimeInterval) -> TimeInterval {
    var elapsed = 0.0
    repeat {
      elapsed += step(toward: target, at: now + elapsed)
    } while elapsed < Self.frameInterval && !rests(on: target)
    return elapsed
  }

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

struct ActivityLineText: View {
  var sessionID: String
  var fallback: String
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.appIsActive) private var appIsActive
  @Environment(\.transcriptTimelineGate) private var timelineGate
  @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
  @State private var typewriter = ActivityTypewriter()

  private struct Drive: Equatable {
    var sessionID: String
    var animates: Bool
    var isActive: Bool
  }

  var body: some View {
    let isActive = !(timelineGate?.isPaused ?? (scenePhase != .active)) && appIsActive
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
        let changes = ActivityLine.changes(sessionID)
        if typewriter.line.isEmpty, let target = ActivityLine.current(sessionID) {
          var seen = typewriter
          seen.show(target)
          typewriter = seen
        }
        await typeLine(animates: animates)
        for await _ in changes {
          try? await Task.sleep(for: .seconds(ActivityTypewriter.pollInterval))
          await typeLine(animates: animates)
        }
      }
  }

  private func typeLine(animates: Bool) async {
    while !Task.isCancelled {
      let target = ActivityLine.current(sessionID)
      var next = typewriter
      var delay = 0.0
      if animates {
        delay = next.advance(toward: target, at: Date.timeIntervalSinceReferenceDate)
      } else {
        next.show(target)
      }
      if next != typewriter { typewriter = next }
      PerfRecording.redraw("ActivityLine.typewriter", kind: "task")
      if next.rests(on: target) { return }
      try? await Task.sleep(for: .seconds(delay))
    }
  }
}

nonisolated struct SessionJobLine: Decodable, Equatable, Identifiable, Sendable {
  var id: String
  var name: String
  var tail: String
  var startedAt: Double
  var queued: Bool

  static func elapsed(since startedAt: Double, at now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince1970 - startedAt / 1000))
    if seconds < 60 { return "\(seconds)s" }
    if seconds < 3600 { return "\(seconds / 60)m" }
    return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
  }
}

nonisolated struct SessionJobLines: Equatable, Sendable {
  var jobs: [SessionJobLine] = []
  var more = 0

  var rowCount: Int { jobs.count + (more > 0 ? 1 : 0) }
}

struct JobLinesView: View {
  var sessionID: String
  var rows: Int
  @State private var revision = 0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .body) private var orbSize: CGFloat = 18
  @ScaledMetric(relativeTo: .body) private var spacing: CGFloat = 8

  var body: some View {
    let _ = revision
    let lines = ActivityLine.jobs(sessionID)
    VStack(alignment: .leading, spacing: 6) {
      ForEach(0..<rows, id: \.self) { index in
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
          Image(systemName: "arrow.turn.down.right")
            .imageScale(.small)
            .foregroundStyle(.tertiary)
            .frame(width: orbSize)
            .accessibilityHidden(true)
          if index < lines.jobs.count {
            row(lines.jobs[index])
          } else {
            Text(lines.more > 0 ? "+\(lines.more) more" : " ")
              .foregroundStyle(.tertiary)
          }
        }
        .lineLimit(1)
      }
    }
    .font(TranscriptMetrics.metaFont(dynamicTypeSize: dynamicTypeSize))
    .padding(.leading, orbSize + spacing)
    .frame(maxWidth: .infinity, alignment: .leading)
    .task(id: sessionID) {
      let changes = ActivityLine.jobChanges(sessionID)
      revision += 1
      for await _ in changes { revision += 1 }
    }
  }

  private func row(_ job: SessionJobLine) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: spacing) {
      Text(job.name)
        .foregroundStyle(.secondary)
        .truncationMode(.tail)
      if !job.tail.isEmpty {
        Text(job.tail)
          .foregroundStyle(.tertiary)
          .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      TimelineView(.periodic(from: .now, by: 1)) { context in
        Text(SessionJobLine.elapsed(since: job.startedAt, at: context.date))
          .foregroundStyle(.tertiary)
          .monospacedDigit()
      }
      .fixedSize()
    }
    .accessibilityElement(children: .combine)
  }
}
