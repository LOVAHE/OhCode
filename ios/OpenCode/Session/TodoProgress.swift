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

enum BackgroundWorkSection: Equatable {
  case work
  case todo
}

struct TodoProgressSection: View {
  let items: [TodoProgressItem]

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

  static func title(_ items: [TodoProgressItem]) -> String {
    "Todo \(items.filter(\.isSettled).count)/\(items.count)"
  }

  static func estimatedHeight(_ items: [TodoProgressItem]) -> CGFloat {
    let phaseHeaders = phases(items).filter { !$0.name.isEmpty }.count
    return CGFloat(items.count) * 48 + CGFloat(phaseHeaders) * 26
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(Self.phases(items).enumerated()), id: \.offset) { _, phase in
        if !phase.name.isEmpty {
          Text(phase.name)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
        }
        ForEach(phase.items) { item in
          BackgroundWorkRow(
            title: item.content,
            identifier: "todo-progress-\(item.id)",
            isDimmed: item.isSettled,
            isStruck: item.status == .abandoned,
            accessibilityValue: item.status.label,
            accessibilityHint: "",
            onTap: nil
          ) {
            Image(systemName: item.status.symbol)
              .foregroundStyle(item.status.tint)
              .contentTransition(.symbolEffect(.replace))
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("todo-progress-list")
  }
}

extension TodoProgressItem.Status {
  fileprivate var symbol: String {
    switch self {
    case .completed: "checkmark.circle.fill"
    case .inProgress: "circle.lefthalf.filled"
    case .pending: "circle"
    case .abandoned: "xmark.circle"
    }
  }

  fileprivate var tint: Color {
    switch self {
    case .completed: .green
    case .inProgress: .orange
    case .pending, .abandoned: .secondary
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
