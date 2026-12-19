import SwiftUI

nonisolated struct TodoProgressItem: Equatable, Sendable, Identifiable {
  enum Status: String, Equatable, Sendable {
    case pending
    case inProgress = "in_progress"
    case completed
    case abandoned
  }

  let index: Int
  let phase: String
  let content: String
  let status: Status

  var id: Int { index }
  var isSettled: Bool { status == .completed || status == .abandoned }
}

extension OpenCodeToolCall {
  nonisolated var todoProgressItems: [TodoProgressItem]? {
    guard name == "todo", case let .array(values)? = metadata["todoItems"] else { return nil }
    return values.enumerated().compactMap { index, value in
      guard let object = value.object, let content = object["content"]?.string else { return nil }
      return TodoProgressItem(
        index: index,
        phase: object["phase"]?.string ?? "",
        content: content,
        status: TodoProgressItem.Status(rawValue: object["status"]?.string ?? "") ?? .pending
      )
    }
  }
}

extension SessionFeature.State {
  nonisolated static func todoProgressItems(in items: [OpenCodeTranscriptItem]) -> [TodoProgressItem] {
    for item in items.reversed() {
      guard case let .tool(_, call) = item, let todo = call.todoProgressItems else { continue }
      return todo
    }
    return []
  }

  var showsTodoProgress: Bool {
    todoProgress.contains { !$0.isSettled }
  }
}

enum BackgroundWorkSection: Hashable {
  case work
  case todo
}

struct TodoProgressSection: View {
  let items: [TodoProgressItem]
  var isLive = true
  var expanded: Set<String> = []
  var onToggle: (String) -> Void = { _ in }
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  static func phases(_ items: [TodoProgressItem]) -> [(name: String, items: [TodoProgressItem])] {
    var result: [(name: String, items: [TodoProgressItem])] = []
    for item in items {
      if let last = result.indices.last, result[last].name == item.phase {
        result[last].items.append(item)
      } else {
        result.append((item.phase, [item]))
      }
    }
    return result
  }

  static func progress(_ items: [TodoProgressItem]) -> String {
    "\(items.filter(\.isSettled).count)/\(items.count)"
  }

  static func isDone(_ items: [TodoProgressItem]) -> Bool {
    items.allSatisfy(\.isSettled)
  }

  static func roman(_ number: Int) -> String {
    let numerals: [(Int, String)] = [
      (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
      (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
    ]
    var rest = max(1, number)
    var result = ""
    for (value, numeral) in numerals {
      while rest >= value {
        result += numeral
        rest -= value
      }
    }
    return result
  }

  static func phaseTitle(_ name: String, index: Int) -> String {
    let numeral = roman(index + 1)
    return name.isEmpty ? numeral : "\(numeral). \(name)"
  }

  static var estimatedRowHeight: CGFloat { 20 + 2 * BackgroundWorkRow<EmptyView>.wrappedInset }

  static func estimatedHeight(_ items: [TodoProgressItem]) -> CGFloat {
    let groups = phases(items)
    guard groups.count > 1 else { return CGFloat(items.count) * estimatedRowHeight }
    let rows = groups.filter { !isDone($0.items) }.reduce(0) { $0 + $1.items.count }
    return CGFloat(rows) * estimatedRowHeight + CGFloat(groups.count) * BackgroundWorkSectionHeader.height
  }

  var body: some View {
    let groups = Self.phases(items)
    let showsHeaders = groups.count > 1
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(groups.enumerated()), id: \.offset) { index, phase in
        let title = Self.phaseTitle(phase.name, index: index)
        let done = showsHeaders && Self.isDone(phase.items)
        let folded = done && !expanded.contains(phase.name)
        if done {
          TodoPhaseToggle(title: title, progress: Self.progress(phase.items), isExpanded: !folded) {
            withAnimation(Motion.layout.animation(folded ? .enter : .exit, reduceMotion: reducedMotion)) {
              onToggle(phase.name)
            }
          }
        } else if showsHeaders {
          BackgroundWorkSectionHeader(title: title)
        }
        if !folded {
          ForEach(phase.items) { item in
            TodoProgressRow(item: item, isLive: isLive)
              .transition(.opacity)
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("todo-progress-list")
  }
}

private struct TodoProgressRow: View {
  let item: TodoProgressItem
  let isLive: Bool

  var body: some View {
    BackgroundWorkRow(
      title: item.content,
      identifier: "todo-progress-\(item.id)",
      isDimmed: item.isSettled,
      isStruck: item.status == .abandoned,
      wraps: true,
      accessibilityValue: item.status.label,
      accessibilityHint: "",
      onTap: nil
    ) {
      if let orb = item.status.orb {
        AgentActivityGlyph(source: .todo(TodoActivity(status: orb, key: "\(item.index)|\(item.content)")), isPaused: !isLive)
          .opacity(orb == .dropped ? 0.5 : 1)
          .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
      } else {
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(.green)
          .contentTransition(.symbolEffect(.replace))
      }
    }
  }
}

private struct TodoPhaseToggle: View {
  let title: String
  let progress: String
  let isExpanded: Bool
  let onToggle: () -> Void

  var body: some View {
    Button(action: onToggle) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(.green)
          .accessibilityHidden(true)
        Text(title)
        Spacer(minLength: 8)
        Text(progress).monospacedDigit()
        Image(systemName: "chevron.right")
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
          .accessibilityHidden(true)
      }
      .font(.footnote.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 20)
      .padding(.top, 4)
      .openCodeTapTarget()
      .padding(.vertical, -(44 - BackgroundWorkSectionHeader.height) / 2)
    }
    .buttonStyle(.plain)
    .zIndex(1)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(title), \(progress) done")
    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    .accessibilityHint(isExpanded ? "Hides the phase's tasks" : "Shows the phase's tasks")
    .accessibilityAddTraits([.isButton, .isHeader])
  }
}

extension TodoProgressItem.Status {
  fileprivate var orb: TodoActivity.Status? {
    switch self {
    case .completed: nil
    case .inProgress: .active
    case .pending: .pending
    case .abandoned: .dropped
    }
  }

  fileprivate var label: String {
    switch self {
    case .completed: "Done"
    case .inProgress: "In progress"
    case .pending: "Pending"
    case .abandoned: "Dropped"
    }
  }
}
