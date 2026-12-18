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

struct TodoProgressSheet: View {
  let items: [TodoProgressItem]
  let onClose: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reducedMotion
  @State private var rowHeights: [Int: CGFloat] = [:]
  @State private var headerHeights: [Int: CGFloat] = [:]
  @State private var chrome = EdgeInsets()

  static let listTop: CGFloat = 4
  static let listBottom: CGFloat = 12
  static let estimatedRowHeight: CGFloat = 36
  static let estimatedHeaderHeight: CGFloat = 32

  private var phases: [(name: String, items: [TodoProgressItem])] {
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

  private var settledCount: Int { items.filter(\.isSettled).count }

  var body: some View {
    NavigationStack {
      List {
        ForEach(Array(phases.enumerated()), id: \.offset) { index, phase in
          Section {
            ForEach(phase.items) { item in
              TodoProgressRow(item: item)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeights[item.id] = $0 }
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
          } header: {
            if !phase.name.isEmpty {
              Text(phase.name)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeights[index] = $0 }
            }
          }
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .environment(\.defaultMinListRowHeight, 0)
      .contentMargins(.top, Self.listTop, for: .scrollContent)
      .contentMargins(.bottom, Self.listBottom, for: .scrollContent)
      .scrollBounceBehavior(.basedOnSize)
      .animation(Motion.layout.animation(reduceMotion: reducedMotion), value: items)
      .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { chrome = $0 }
      .accessibilityIdentifier("todo-progress-list")
      .navigationTitle("Todo \(settledCount)/\(items.count)")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button(role: .close, action: onClose)
            .accessibilityIdentifier("todo-progress-close")
        }
      }
    }
    .presentationDetents([.height(fittedHeight)])
    .presentationDragIndicator(.visible)
  }

  private var fittedHeight: CGFloat {
    let rows = items.reduce(CGFloat(0)) { $0 + (rowHeights[$1.id] ?? Self.estimatedRowHeight) + 12 }
    let headers = phases.enumerated().reduce(CGFloat(0)) { total, entry in
      entry.element.name.isEmpty ? total : total + (headerHeights[entry.offset] ?? Self.estimatedHeaderHeight)
    }
    let content = chrome.top + Self.listTop + rows + headers + Self.listBottom + chrome.bottom
    return min(content.rounded(.up), QueuedMessagesSheet.maximumHeight)
  }
}

private struct TodoProgressRow: View {
  let item: TodoProgressItem

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: symbol)
        .font(.subheadline)
        .foregroundStyle(tint)
        .contentTransition(.symbolEffect(.replace))
        .frame(width: 18)
        .accessibilityHidden(true)
      Text(item.content)
        .font(.subheadline)
        .foregroundStyle(item.isSettled ? .secondary : .primary)
        .strikethrough(item.status == .abandoned)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(label)
  }

  private var symbol: String {
    switch item.status {
    case .completed: "checkmark.circle.fill"
    case .inProgress: "circle.lefthalf.filled"
    case .pending: "circle"
    case .abandoned: "xmark.circle"
    }
  }

  private var tint: Color {
    switch item.status {
    case .completed: .green
    case .inProgress: .orange
    case .pending, .abandoned: .secondary
    }
  }

  private var label: String {
    switch item.status {
    case .completed: "Done"
    case .inProgress: "In progress"
    case .pending: "Pending"
    case .abandoned: "Dropped"
    }
  }
}
