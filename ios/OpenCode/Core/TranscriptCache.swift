import Foundation

nonisolated struct StorageSessionKey: Codable, Hashable, Sendable {
  var serverID: String
  var sessionID: String
}

nonisolated struct CachedTranscriptSnapshots: Codable, Equatable, Sendable {
  typealias Key = StorageSessionKey

  static let currentVersion = 1
  static let maximumBytes = 4_000_000
  static let launchEntries = 16

  struct Priority: Codable, Equatable, Comparable, Sendable {
    var needsInput = false
    var isWorking = false
    var isPinned = false
    var isUnread = false

    var rank: Int {
      (needsInput ? 8 : 0) | (isWorking ? 4 : 0) | (isPinned ? 2 : 0) | (isUnread ? 1 : 0)
    }

    var nonEmpty: Self? { rank == 0 ? nil : self }

    var isProtected: Bool { needsInput || isWorking }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
  }

  struct Entry: Codable, Equatable, Sendable {
    var serverID: String { didSet { encodingToken = EncodingToken() } }
    var sessionID: String { didSet { encodingToken = EncodingToken() } }
    var updatedAt: Date { didSet { encodingToken = EncodingToken() } }
    var items: [OpenCodeTranscriptItem] {
      didSet {
        encodingToken = EncodingToken()
        itemsToken = EncodingToken()
      }
    }
    var lastAccessedAt: Date? = nil { didSet { encodingToken = EncodingToken() } }
    var priority: Priority? = nil { didSet { encodingToken = EncodingToken() } }
    var watermark: Int64? = nil { didSet { encodingToken = EncodingToken() } }
    var session: OpenCodeSession? = nil { didSet { encodingToken = EncodingToken() } }
    var deletedOnServerAt: Date? = nil { didSet { encodingToken = EncodingToken() } }
    var awaitsItems = false { didSet { encodingToken = EncodingToken() } }
    var encodingToken = EncodingToken()
    var itemsToken = EncodingToken()

    init(
      serverID: String,
      sessionID: String,
      updatedAt: Date,
      items: [OpenCodeTranscriptItem],
      lastAccessedAt: Date? = nil,
      priority: Priority? = nil,
      watermark: Int64? = nil,
      session: OpenCodeSession? = nil,
      deletedOnServerAt: Date? = nil
    ) {
      self.serverID = serverID
      self.sessionID = sessionID
      self.updatedAt = updatedAt
      self.items = items
      self.lastAccessedAt = lastAccessedAt
      self.priority = priority
      self.watermark = watermark
      self.session = session
      self.deletedOnServerAt = deletedOnServerAt
    }

    private enum CodingKeys: String, CodingKey {
      case serverID, sessionID, updatedAt, items, lastAccessedAt, priority, watermark, session, deletedOnServerAt
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      if lhs.encodingToken === rhs.encodingToken { return true }
      return lhs.serverID == rhs.serverID
        && lhs.sessionID == rhs.sessionID
        && lhs.updatedAt == rhs.updatedAt
        && lhs.lastAccessedAt == rhs.lastAccessedAt
        && lhs.priority == rhs.priority
        && lhs.watermark == rhs.watermark
        && lhs.session == rhs.session
        && lhs.deletedOnServerAt == rhs.deletedOnServerAt
        && lhs.awaitsItems == rhs.awaitsItems
        && lhs.items.count == rhs.items.count
        && lhs.items == rhs.items
    }

    var key: Key { Key(serverID: serverID, sessionID: sessionID) }
    var isLoaded: Bool { !awaitsItems }
    var recencyDate: Date { lastAccessedAt ?? updatedAt }
    var effectivePriority: Priority { priority ?? Priority() }
  }

  struct Edge: Equatable, Sendable {
    var index: Int?
    var id: String
  }

  struct Window: Equatable, Sendable {
    var items: [OpenCodeTranscriptItem]
    var edge: Edge?

    init(_ rows: [OpenCodeTranscriptItem], offset: Int = 0, before end: Edge? = nil) {
      let limit = end == nil ? CachedTranscriptSnapshots.restoredItemLimit : OpenCodeClient.historyPageLimit
      let tail = CachedTranscriptSnapshots.restorable(rows, limit: limit)
      let index = offset + rows.count - tail.count
      items = tail
      edge = index > 0 ? tail.first.map { Edge(index: index, id: $0.id) } : nil
    }

    func canPrepend(to visible: [OpenCodeTranscriptItem], at boundary: Edge) -> Bool {
      guard !items.isEmpty, visible.first?.id == boundary.id else { return false }
      if let end = boundary.index, end != (edge?.index ?? 0) + items.count { return false }
      let ids = Set(items.map(\.id))
      return ids.count == items.count && !visible.contains { ids.contains($0.id) }
    }

    static func read(_ rows: [OpenCodeTranscriptItem], before edge: Edge?) -> Self? {
      guard let edge else { return Self(rows) }
      guard let index = edge.index ?? rows.lastIndex(where: { $0.id == edge.id }),
            index > 0, rows.indices.contains(index), rows[index].id == edge.id else { return nil }
      let start = max(0, index - OpenCodeClient.historyPageLimit - 1)
      return Self(Array(rows[start..<index]), offset: start, before: edge)
    }
  }

  struct History: Equatable, Sendable {
    var key: Key
    var token: EncodingToken
    var edge: Edge?
    var needsTail: Bool
    var exhaustedFirstID: String?
    var joinedAtID: String?
    var diskTail: [OpenCodeTranscriptItem]?

    init?(_ entry: Entry, showing items: [OpenCodeTranscriptItem]?) {
      key = entry.key
      token = entry.itemsToken
      needsTail = items == nil
      if let items {
        guard let first = items.first else { return nil }
        if entry.isLoaded {
          guard entry.items.count > items.count, entry.items.suffix(items.count).elementsEqual(items) else { return nil }
          edge = Edge(index: entry.items.count - items.count, id: first.id)
        } else {
          edge = Edge(index: nil, id: first.id)
        }
      } else if entry.isLoaded {
        return nil
      }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.key == rhs.key && lhs.token === rhs.token && lhs.edge == rhs.edge
        && lhs.needsTail == rhs.needsTail && lhs.exhaustedFirstID == rhs.exhaustedFirstID
        && lhs.joinedAtID == rhs.joinedAtID && lhs.diskTail == rhs.diskTail
    }
  }

  var version = Self.currentVersion
  var entries: [Entry] = []

  @discardableResult
  mutating func upsertEntries(
    for serverID: String,
    with updates: [Entry],
    replacingHistory: Bool = false,
    listed: [String: OpenCodeSession]? = nil,
    priorities: [String: Priority] = [:],
    now: Date? = nil,
    maximumAge: TimeInterval? = nil
  ) -> Bool {
    guard version == Self.currentVersion else {
      self = Self()
      _ = upsertEntries(for: serverID, with: updates, replacingHistory: replacingHistory, listed: listed, priorities: priorities, now: now, maximumAge: maximumAge)
      return true
    }
    var didChange = false
    for var entry in updates where entry.serverID == serverID {
      entry.priority = (priorities[entry.sessionID] ?? entry.priority)?.nonEmpty
      if let index = entries.firstIndex(where: { $0.serverID == serverID && $0.sessionID == entry.sessionID }) {
        let existing = entries[index]
        entry.lastAccessedAt = entry.lastAccessedAt ?? existing.lastAccessedAt
        entry.session = entry.session ?? existing.session
        entry.deletedOnServerAt = entry.session == nil ? existing.deletedOnServerAt : nil
        let merged = replacingHistory ? entry.items : Self.merged(existing.items, entry.items)
        if !(replacingHistory && existing.awaitsItems), merged == existing.items {
          entry.items = existing.items
          entry.itemsToken = existing.itemsToken
        } else {
          entry.items = merged
        }
        entry.awaitsItems = existing.awaitsItems && !replacingHistory
        if existing != entry {
          entries[index] = entry
          didChange = true
        }
      } else {
        entries.append(entry)
        didChange = true
      }
    }
    if let listed {
      for index in entries.indices where entries[index].serverID == serverID {
        guard let session = listed[entries[index].sessionID] else { continue }
        if !Self.sameRow(entries[index].session, session) { entries[index].session = session; didChange = true }
        if entries[index].deletedOnServerAt != nil { entries[index].deletedOnServerAt = nil; didChange = true }
      }
    }
    for index in entries.indices where entries[index].serverID == serverID {
      if let priority = priorities[entries[index].sessionID] {
        let next = priority.nonEmpty
        if entries[index].priority != next {
          entries[index].priority = next
          didChange = true
        }
      }
    }
    let previousCount = entries.count
    let previousOrder = didChange ? [] : entries.map { ($0.serverID, $0.sessionID) }
    evict(now: now, maximumAge: maximumAge)
    if didChange || entries.count != previousCount { return true }
    return !entries.elementsEqual(previousOrder) { $0.serverID == $1.0 && $0.sessionID == $1.1 }
  }

  private static func sameRow(_ kept: OpenCodeSession?, _ listed: OpenCodeSession) -> Bool {
    guard let kept else { return false }
    return kept.title == listed.title && kept.directory == listed.directory
      && kept.projectID == listed.projectID && kept.parentID == listed.parentID
  }

  mutating func replaceEntries(for serverID: String, with replacements: [Entry], now: Date? = nil) {
    guard version == Self.currentVersion else {
      self = Self()
      return replaceEntries(for: serverID, with: replacements, now: now)
    }
    entries.removeAll { $0.serverID == serverID }
    upsertEntries(for: serverID, with: replacements, now: now)
  }

  @discardableResult
  mutating func touch(
    serverID: String,
    sessionID: String,
    priority: Priority? = nil,
    at now: Date,
    maximumAge: TimeInterval? = nil
  ) -> Bool {
    guard version == Self.currentVersion,
          let index = entries.firstIndex(where: { $0.serverID == serverID && $0.sessionID == sessionID })
    else { return false }
    let nextPriority = priority.map(\.nonEmpty) ?? entries[index].priority
    let metadataChanged = entries[index].lastAccessedAt != now || entries[index].priority != nextPriority
    entries[index].lastAccessedAt = now
    entries[index].priority = nextPriority
    let previousCount = entries.count
    let previousOrder = metadataChanged ? [] : entries.map { ($0.serverID, $0.sessionID) }
    evict(now: now, maximumAge: maximumAge)
    if metadataChanged || entries.count != previousCount { return true }
    return !entries.elementsEqual(previousOrder) { $0.serverID == $1.0 && $0.sessionID == $1.1 }
  }

  mutating func evict(now: Date? = nil, maximumAge: TimeInterval? = nil) {
    if let cutoff = Self.cutoffDate(now: now, maximumAge: maximumAge) {
      entries.removeAll { $0.recencyDate < cutoff && !$0.effectivePriority.isProtected }
    }
    entries.sort(by: Self.precedes)
  }

  private static func cutoffDate(now: Date?, maximumAge: TimeInterval?) -> Date? {
    guard let now, let maximumAge, now > Date(timeIntervalSince1970: 0) else { return nil }
    return now.addingTimeInterval(-maximumAge)
  }

  static func precedes(_ lhs: Entry, _ rhs: Entry) -> Bool {
    if lhs.effectivePriority != rhs.effectivePriority {
      return lhs.effectivePriority > rhs.effectivePriority
    }
    if lhs.recencyDate != rhs.recencyDate { return lhs.recencyDate > rhs.recencyDate }
    return lhs.updatedAt > rhs.updatedAt
  }

  static func merged(_ stored: [OpenCodeTranscriptItem], _ incoming: [OpenCodeTranscriptItem]) -> [OpenCodeTranscriptItem] {
    guard let first = incoming.first, !stored.isEmpty else { return incoming }
    if stored.first?.id == first.id { return incoming }
    if stored.suffix(incoming.count).elementsEqual(incoming) { return stored }
    let incomingIDs = Set(incoming.map(\.id))
    let incomingMessageIDs = SessionFeature.windowMessageIDs(in: incoming)
    if let overlap = stored.firstIndex(where: {
      incomingIDs.contains($0.id) || incomingMessageIDs.contains(SessionFeature.messageID(for: $0))
    }), stored[overlap].id == first.id || SessionFeature.messageID(for: stored[overlap]) == SessionFeature.messageID(for: first) {
      return Array(stored[..<overlap]) + incoming
    }
    return incoming
  }

  /// Encodes each entry once and splices the retained ones into the empty
  /// envelope's `entries` array, so a multi-megabyte snapshot is never
  /// re-encoded while enforcing the single-file store's cap.
  func encodedForPersistence() -> Data? {
    let encoder = JSONEncoder()
    guard let empty = try? encoder.encode(Self(version: version, entries: [])),
          let emptyEntries = empty.range(of: Data(#""entries":[]"#.utf8))
    else { return nil }
    var bytes = empty.count
    var retained: [Data] = []
    for entry in entries {
      guard case let .encoded(encodedEntry)? = Self.encodingCache.encoded(entry) else { continue }
      let separator = retained.isEmpty ? 0 : 1
      // Skip oversized entries instead of stopping so 1–2 giant sessions never
      // evict all remaining smaller sessions from the on-disk cache.
      guard bytes + encodedEntry.count + separator <= Self.maximumBytes else { continue }
      retained.append(encodedEntry)
      bytes += encodedEntry.count + separator
    }
    // Entries go just before the closing bracket of `"entries":[]`.
    let insertion = emptyEntries.upperBound - 1
    var envelope = Data(capacity: bytes)
    envelope.append(empty[..<insertion])
    for (index, entry) in retained.enumerated() {
      if index > 0 { envelope.append(UInt8(ascii: ",")) }
      envelope.append(entry)
    }
    envelope.append(empty[insertion...])
    return envelope
  }

  mutating func removeEntry(serverID: String, sessionID: String) {
    entries.removeAll { $0.serverID == serverID && $0.sessionID == sessionID }
  }

  mutating func removeEntries(forServer serverID: String) {
    entries.removeAll { $0.serverID == serverID }
  }

  @discardableResult
  mutating func removeEntries(_ keys: Set<Key>) -> Bool {
    guard !keys.isEmpty else { return false }
    let before = entries.count
    entries.removeAll { keys.contains($0.key) }
    return entries.count != before
  }

  @discardableResult
  mutating func markDeletedOnServer(serverID: String, sessionID: String, at now: Date) -> Bool {
    guard let index = entries.firstIndex(where: { $0.serverID == serverID && $0.sessionID == sessionID }),
          entries[index].deletedOnServerAt == nil else { return false }
    entries[index].deletedOnServerAt = now
    return true
  }

  static let restoredItemLimit = 30

  static func restorable(_ items: [OpenCodeTranscriptItem], limit: Int = restoredItemLimit) -> [OpenCodeTranscriptItem] {
    guard items.count > limit else { return items }
    var start = items.count - limit
    let boundaryMessageID = SessionFeature.messageID(for: items[start])
    if SessionFeature.messageID(for: items[start - 1]) == boundaryMessageID {
      var next = start + 1
      while next < items.count, SessionFeature.messageID(for: items[next]) == boundaryMessageID {
        next += 1
      }
      if next < items.count { start = next }
    }
    return Array(items[start...])
  }

  func validItems(
    serverID: String,
    sessions: [OpenCodeSession],
    now: Date? = nil,
    maximumAge: TimeInterval? = nil
  ) -> [String: [OpenCodeTranscriptItem]] {
    guard version == Self.currentVersion else { return [:] }
    let cutoff = Self.cutoffDate(now: now, maximumAge: maximumAge)
    let updated = Dictionary(sessions.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: { first, _ in first })
    return Dictionary(
      entries.compactMap { entry in
        guard entry.serverID == serverID,
              entry.isLoaded, entry.deletedOnServerAt == nil,
              let sessionUpdatedAt = updated[entry.sessionID],
              !(sessionUpdatedAt < entry.updatedAt),
              cutoff.map({ !(entry.recencyDate < $0) || entry.effectivePriority.isProtected }) ?? true
        else { return nil }
        return (entry.sessionID, Self.restorable(entry.items))
      },
      uniquingKeysWith: { first, _ in first }
    )
  }

  func validItems(
    serverID: String,
    session: OpenCodeSession,
    now: Date? = nil,
    maximumAge: TimeInterval? = nil
  ) -> [OpenCodeTranscriptItem]? {
    validItems(serverID: serverID, sessions: [session], now: now, maximumAge: maximumAge)[session.id]
  }
}
