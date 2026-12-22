import Foundation

nonisolated struct SubagentLink: Equatable, Sendable, Identifiable {
  let sessionID: String
  let agent: String?
  let title: String?
  let status: String?
  var index: Int? = nil

  var id: String { sessionID }

  var hasFailed: Bool { status == "failed" }
  var hasFinished: Bool { status == "completed" || status == "failed" || status == "aborted" || status == "idle" || status == "dead" }
}

extension OpenCodeToolCall {
  nonisolated var isSubagentLaunch: Bool { name == "subagent" || name == "task" }

  nonisolated var subagentLinks: [SubagentLink] {
    if case let .array(items)? = metadata["subagents"] {
      var seen: Set<String> = []
      let links = items.compactMap { item -> SubagentLink? in
        guard let object = item.object,
              let sessionID = object["sessionID"]?.string,
              !sessionID.isEmpty,
              seen.insert(sessionID).inserted
        else { return nil }
        return SubagentLink(
          sessionID: sessionID,
          agent: object["agent"]?.string,
          title: object["title"]?.string,
          status: object["status"]?.string,
          index: object["index"].flatMap { value -> Int? in
            guard case let .number(number) = value else { return nil }
            return Int(exactly: number)
          }
        )
      }
      if !links.isEmpty { return links }
    }
    guard let sessionID = metadata["sessionID"]?.string, !sessionID.isEmpty else { return [] }
    return [SubagentLink(sessionID: sessionID, agent: nil, title: nil, status: nil)]
  }
}
