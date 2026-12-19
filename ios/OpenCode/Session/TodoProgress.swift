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

struct TodoPillGlass: View {
  let items: [TodoProgressItem]
  let pill: CGRect
  let trailingGap: CGFloat
  let morphs: Bool
  let namespace: Namespace.ID
  let transcript: SessionScrollEdgeBridge?
  let onTap: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  static let glassID = "todo-progress"

  var body: some View {
    let progress = TodoProgressSection.progress(items)
    let settled = items.filter(\.isSettled).count
    let height = max(0, pill.height - 2 * BackgroundWorkMotion.capsuleInset)
    let shape = RoundedRectangle(cornerRadius: GlassGeometry.radius(BackgroundWorkMotion.panelRadius, height: height), style: .continuous)
    let room = max(pill.width, pill.maxX)
    Button(action: onTap) {
      ComposerPillContent(title: progress, rolls: true) {
        Image(systemName: "checklist")
          .symbolEffect(.bounce, value: settled)
      }
      .frame(height: height)
      .clipShape(shape)
      .glassEffect(.regular.interactive(), in: shape)
      .glassEffectID(Self.glassID, in: namespace)
      .glassEffectTransition(reducedMotion || !morphs ? .materialize : .matchedGeometry)
      .padding(.vertical, BackgroundWorkMotion.capsuleInset)
      .openCodeTapTarget(accessibility: false)
    }
    .buttonStyle(.plain)
    .openCodeAccessibilityTarget()
    .modifier(CapsuleDragsTranscript(bridge: transcript))
    .accessibilityIdentifier("todo-progress")
    .accessibilityLabel("Todo")
    .accessibilityValue("\(settled) of \(items.count) done")
    .accessibilityHint("Shows every task")
    .animation(reducedMotion ? BackgroundWorkMotion.fade : BackgroundWorkMotion.resize, value: progress)
    .frame(width: room, height: pill.height, alignment: .trailing)
    .position(x: room / 2, y: pill.midY)
    .animation(Motion.layout.animation(reduceMotion: reducedMotion), value: trailingGap)
  }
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

  static func progress(_ items: [TodoProgressItem]) -> String {
    "\(items.filter(\.isSettled).count)/\(items.count)"
  }

  static var estimatedRowHeight: CGFloat { 20 + 2 * BackgroundWorkRow<EmptyView>.wrappedInset }

  static func estimatedHeight(_ items: [TodoProgressItem]) -> CGFloat {
    let groups = phases(items)
    let phaseHeaders = groups.count > 1 ? groups.filter { !$0.name.isEmpty }.count : 0
    return CGFloat(items.count) * estimatedRowHeight + CGFloat(phaseHeaders) * BackgroundWorkSectionHeader.height
  }

  var body: some View {
    let groups = Self.phases(items)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(groups.enumerated()), id: \.offset) { _, phase in
        if groups.count > 1, !phase.name.isEmpty {
          BackgroundWorkSectionHeader(title: phase.name)
        }
        ForEach(phase.items) { item in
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
