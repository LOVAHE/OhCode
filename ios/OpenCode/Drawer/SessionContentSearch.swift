import Dependencies
import Foundation

nonisolated struct SessionContentSnippet: Hashable, Sendable {
  enum Role: Hashable, Sendable {
    case user, assistant
  }

  var itemID: String
  var role: Role
  var text: String
  var highlight: Range<Int>
}

nonisolated struct SessionContentHit: Equatable, Sendable {
  var session: OpenCodeSession
  var deletedOnServer = false
  var titleMatches = false
  var snippet: SessionContentSnippet?
  var matchCount = 0

  func stillMatches(_ query: String) -> Bool {
    let options = SessionContentMatcher.options(for: query)
    if titleMatches, session.title.range(of: query, options: options) != nil { return true }
    guard let snippet else { return false }
    return snippet.text.range(of: query, options: options) != nil
  }
}

nonisolated struct SessionContentMessage: Equatable, Sendable {
  var itemID: String
  var role: SessionContentSnippet.Role
  var text: String
}

nonisolated struct SessionContentSource: Sendable {
  var session: OpenCodeSession
  var deletedOnServer: Bool
  var token: CachedTranscriptSnapshots.EncodingToken
  var items: [OpenCodeTranscriptItem]
  var loadsFromDisk = false
}

nonisolated struct SessionContentQuery: Sendable {
  var serverID: String
  var text: String
  var sources: [SessionContentSource]
}

nonisolated enum SessionContentMatcher {
  static let snippetLead = 20
  static let snippetLength = 160
  static let matchCountCap = 99
  static let hitLimit = 100

  static func normalized(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static func options(for query: String) -> String.CompareOptions {
    var options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
    if !query.unicodeScalars.contains(where: isKana) { options.insert(.diacriticInsensitive) }
    return options
  }

  private static func isKana(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: true
    default: false
    }
  }

  static func messages(in items: [OpenCodeTranscriptItem]) -> [SessionContentMessage] {
    items.compactMap { item in
      let message: SessionContentMessage? = switch item {
      case let .userText(id, text, _, _): SessionContentMessage(itemID: id, role: .user, text: normalized(text))
      case let .assistantMarkdown(id, blocks, _, _): SessionContentMessage(itemID: id, role: .assistant, text: normalized(plainText(blocks)))
      default: nil
      }
      guard let message, !message.text.isEmpty else { return nil }
      return message
    }
  }

  static func plainText(_ blocks: [OpenCodeMarkdownBlock]) -> String {
    var parts: [String] = []
    for block in blocks {
      switch block.kind {
      case let .paragraph(text), let .blockquote(text), let .heading(_, text), let .numberedItem(_, text), let .listItem(_, _, text):
        parts.append(String(text.characters))
      case let .code(code):
        parts.append(code.source)
      case let .table(header, rows):
        parts.append((header + rows.joined()).map { String($0.characters) }.joined(separator: " "))
      case let .math(math):
        parts.append(math.source)
      case .image, .pullRequest, .divider, .files, .mermaid, .streamingMermaid:
        break
      }
    }
    return parts.joined(separator: "\n")
  }

  static func hit(
    query: String,
    options: String.CompareOptions,
    session: OpenCodeSession,
    deletedOnServer: Bool,
    messages: [SessionContentMessage]
  ) -> SessionContentHit? {
    var count = 0
    var snippet: SessionContentSnippet?
    for message in messages.reversed() {
      let text = message.text
      var start = text.startIndex
      while count < matchCountCap, start < text.endIndex,
            let range = text.range(of: query, options: options, range: start..<text.endIndex), !range.isEmpty {
        if snippet == nil { snippet = Self.snippet(message, match: range) }
        count += 1
        start = range.upperBound
      }
      if count >= matchCountCap { break }
    }
    let titleMatches = session.title.range(of: query, options: options) != nil
    guard count > 0 || (deletedOnServer && titleMatches) else { return nil }
    return SessionContentHit(
      session: session,
      deletedOnServer: deletedOnServer,
      titleMatches: titleMatches,
      snippet: snippet,
      matchCount: count
    )
  }

  static func snippet(_ message: SessionContentMessage, match: Range<String.Index>) -> SessionContentSnippet {
    let text = message.text
    var start = match.lowerBound
    var lead = 0
    while start > text.startIndex {
      let previous = text.index(before: start)
      let width = displayWidth(text[previous])
      guard lead + width <= snippetLead else { break }
      lead += width
      start = previous
    }
    if start > text.startIndex, !text[text.index(before: start)].isWhitespace,
       let space = text[start..<match.lowerBound].firstIndex(where: \.isWhitespace) {
      start = text.index(after: space)
    }
    var end = match.upperBound
    var length = text.distance(from: start, to: end)
    while length < snippetLength, end < text.endIndex {
      end = text.index(after: end)
      length += 1
    }
    let prefix = start > text.startIndex ? "…" : ""
    let lower = (prefix + text[start..<match.lowerBound]).utf16.count
    let upper = lower + text[match].utf16.count
    return SessionContentSnippet(
      itemID: message.itemID,
      role: message.role,
      text: prefix + text[start..<end],
      highlight: lower..<upper
    )
  }

  private static func displayWidth(_ character: Character) -> Int {
    guard let scalar = character.unicodeScalars.first else { return 1 }
    return scalar.value >= 0x2E80 ? 2 : 1
  }

  static func ranked(_ hits: [SessionContentHit]) -> [SessionContentHit] {
    Array(hits.sorted { $0.session.updatedAt > $1.session.updatedAt }.prefix(hitLimit))
  }

  static func search(_ query: SessionContentQuery) -> [SessionContentHit] {
    let text = normalized(query.text)
    guard !text.isEmpty else { return [] }
    let options = options(for: text)
    return ranked(query.sources.compactMap { source in
      hit(
        query: text,
        options: options,
        session: source.session,
        deletedOnServer: source.deletedOnServer,
        messages: messages(in: source.items)
      )
    })
  }
}

private actor SessionContentIndex {
  private nonisolated struct Indexed {
    let token: CachedTranscriptSnapshots.EncodingToken
    let messages: [SessionContentMessage]
  }

  private var serverID: String?
  private var indexed: [String: Indexed] = [:]
  private let memoryWarning = MemoryWarningObserver()

  init() {
    memoryWarning.start { [weak self] in
      guard let self else { return }
      Task { await self.purge() }
    }
  }

  func search(
    _ query: SessionContentQuery,
    loadItems: @Sendable (StorageSessionKey) async -> [OpenCodeTranscriptItem]?
  ) async -> [SessionContentHit] {
    if serverID != query.serverID {
      serverID = query.serverID
      indexed = [:]
    }
    let text = SessionContentMatcher.normalized(query.text)
    guard !text.isEmpty else { return [] }
    let options = SessionContentMatcher.options(for: text)
    var live: Set<String> = []
    var hits: [SessionContentHit] = []
    for source in query.sources {
      if Task.isCancelled { return [] }
      let id = source.session.id
      let messages: [SessionContentMessage]
      if source.loadsFromDisk {
        let key = StorageSessionKey(serverID: query.serverID, sessionID: id)
        let items = await loadItems(key) ?? source.items
        if Task.isCancelled { return [] }
        messages = SessionContentMatcher.messages(in: items)
      } else {
        live.insert(id)
        if let current = indexed[id], current.token === source.token {
          messages = current.messages
        } else {
          messages = SessionContentMatcher.messages(in: source.items)
          indexed[id] = Indexed(token: source.token, messages: messages)
        }
      }
      if let hit = SessionContentMatcher.hit(
        query: text, options: options, session: source.session,
        deletedOnServer: source.deletedOnServer, messages: messages
      ) {
        hits.append(hit)
      }
    }
    if indexed.count != live.count { indexed = indexed.filter { live.contains($0.key) } }
    return SessionContentMatcher.ranked(hits)
  }

  func purge() {
    indexed = [:]
    serverID = nil
  }
}

nonisolated struct SessionContentSearchClient: Sendable {
  var search: @Sendable (SessionContentQuery) async -> [SessionContentHit]

  static func live(
    loadItems: @escaping @Sendable (StorageSessionKey) async -> [OpenCodeTranscriptItem]? = { _ in nil }
  ) -> Self {
    let index = SessionContentIndex()
    return Self { await index.search($0, loadItems: loadItems) }
  }
}

nonisolated extension SessionContentSearchClient: DependencyKey {
  static var liveValue: Self {
    @Dependency(\.transcriptCachePersistence) var persistence
    return Self.live(loadItems: persistence.loadItems)
  }
  static var testValue: Self {
    @Dependency(\.transcriptCachePersistence) var persistence
    return Self.live(loadItems: persistence.loadItems)
  }
}

nonisolated extension DependencyValues {
  var sessionContentSearch: SessionContentSearchClient {
    get { self[SessionContentSearchClient.self] }
    set { self[SessionContentSearchClient.self] = newValue }
  }
}
