import Foundation
import Synchronization

nonisolated struct TaskCard: Equatable, Sendable {
  struct Agent: Equatable, Sendable, Identifiable {
    var id: Int
    var name: String?
    var agent: String?
    var link: SubagentLink?
  }

  static let foldedAgents = 4

  var context: String
  var agents: [Agent]

  var foldsContext: Bool { TranscriptCommandOutput.folds(context) }
  var folds: Bool { foldsContext || agents.count > Self.foldedAgents }
  var countLabel: String { agents.count == 1 ? "1 agent" : "\(agents.count) agents" }

  func shownAgents(isExpanded: Bool) -> [Agent] {
    isExpanded ? agents : Array(agents.prefix(Self.foldedAgents))
  }

  func moreLabel(isExpanded: Bool) -> String {
    if isExpanded { return "Show Less" }
    let hidden = agents.count - Self.foldedAgents
    return hidden > 0 ? "\(hidden) more \(hidden == 1 ? "agent" : "agents")" : "Show More"
  }

  static func detail(name: String, title: String?) -> String? {
    guard let title, !title.isEmpty, title != name else { return nil }
    return title
  }

  private static let parsed = Mutex<[String: [OpenCodeMarkdownBlock]]>([:])

  static func blocks(for context: String) -> [OpenCodeMarkdownBlock] {
    if let blocks = parsed.withLock({ $0[context] }) { return blocks }
    let blocks = OpenCodeMarkdownBlock.blocks(from: smallHeadings(context))
    parsed.withLock { parsed in
      if parsed.count >= 32 { parsed.removeAll() }
      parsed[context] = blocks
    }
    return blocks
  }

  static func smallHeadings(_ markdown: String) -> String {
    var isInFence = false
    return markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
      if line.hasPrefix("```") { isInFence.toggle() }
      let level = line.prefix { $0 == "#" }.count
      guard !isInFence, (1...3).contains(level), line.dropFirst(level).first == " " else { return String(line) }
      return "####" + line.dropFirst(level)
    }
    .joined(separator: "\n")
  }
}

nonisolated extension OpenCodeToolCall {
  var taskCard: TaskCard? {
    guard name == "task", let input = input.object, case let .array(tasks)? = input["tasks"], !tasks.isEmpty else { return nil }
    let links = subagentLinks
    let agents = tasks.enumerated().map { index, task in
      TaskCard.Agent(
        id: index,
        name: task.object?["name"]?.string,
        agent: task.object?["agent"]?.string,
        link: links.first { $0.index == index } ?? (links.contains { $0.index != nil } || !links.indices.contains(index) ? nil : links[index])
      )
    }
    return TaskCard(context: (input["context"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines), agents: agents)
  }
}
