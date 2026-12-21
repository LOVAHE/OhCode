import CryptoKit
import Foundation
import Synchronization

nonisolated final class TranscriptCacheDirectory: Sendable {
  typealias Key = StorageSessionKey
  typealias Entry = CachedTranscriptSnapshots.Entry
  typealias Token = CachedTranscriptSnapshots.EncodingToken

  struct IndexEntry: Codable, Equatable, Sendable {
    var serverID: String
    var sessionID: String
    var updatedAt: Date
    var lastAccessedAt: Date?
    var priority: CachedTranscriptSnapshots.Priority?
    var watermark: Int64?
    var session: OpenCodeSession?
    var deletedOnServerAt: Date?
    var bytes: Int

    init(_ entry: Entry, bytes: Int) {
      serverID = entry.serverID
      sessionID = entry.sessionID
      updatedAt = entry.updatedAt
      lastAccessedAt = entry.lastAccessedAt
      priority = entry.priority
      watermark = entry.watermark
      session = entry.session
      deletedOnServerAt = entry.deletedOnServerAt
      self.bytes = bytes
    }

    var key: Key { Key(serverID: serverID, sessionID: sessionID) }

    var entry: Entry {
      Entry(
        serverID: serverID, sessionID: sessionID, updatedAt: updatedAt, items: [],
        lastAccessedAt: lastAccessedAt, priority: priority, watermark: watermark,
        session: session, deletedOnServerAt: deletedOnServerAt
      )
    }
  }

  struct Index: Codable, Equatable, Sendable {
    static let currentVersion = 2
    var version = Self.currentVersion
    var entries: [IndexEntry] = []
  }

  private struct Written {
    var token: Token?
    var bytes: Int
  }

  private struct State {
    var written: [Key: Written] = [:]
    var diskOnly: [IndexEntry] = []
    var indexUnreadable = false
    var migratesLegacy = false
    var needsWrite = false
    var onLateEntries: (@Sendable ([Entry]) -> Void)?
  }

  let root: URL
  let legacy: URL?
  private let state = Mutex(State())
  private let writing = Mutex(())

  init(root: URL, legacy: URL?) {
    self.root = root
    self.legacy = legacy
  }

  var indexURL: URL { root.appending(component: "index.json") }

  static func fileName(_ key: Key) -> String {
    let digest = SHA256.hash(data: Data("\(key.serverID)|\(key.sessionID)".utf8))
    return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".json"
  }

  func fileURL(_ key: Key) -> URL { root.appending(component: Self.fileName(key)) }

  private enum IndexRead {
    case missing
    case unreadable
    case read(Index)
  }

  private func readIndex() -> IndexRead {
    guard FileManager.default.fileExists(atPath: indexURL.path) else { return .missing }
    guard let data = try? Data(contentsOf: indexURL) else { return .unreadable }
    guard let index = try? JSONDecoder().decode(Index.self, from: data), index.version == Index.currentVersion else {
      return .missing
    }
    return .read(index)
  }

  func readItems(_ key: Key) -> [OpenCodeTranscriptItem]? {
    guard let data = try? Data(contentsOf: fileURL(key)),
          let items = try? JSONDecoder().decode([OpenCodeTranscriptItem].self, from: data) else { return nil }
    StorageAttribution.noteReferences(in: data, for: key)
    return items
  }

  private struct WindowRead: Decodable {
    private struct Skip: Decodable {
      init(from decoder: Decoder) {}
    }

    static let boundary = CodingUserInfoKey(rawValue: "before")!
    var rows: [OpenCodeTranscriptItem] = []
    var offset: Int

    init(from decoder: Decoder) throws {
      let edge = decoder.userInfo[Self.boundary] as? CachedTranscriptSnapshots.Edge
      var list = try decoder.unkeyedContainer()
      let end = edge?.index ?? list.count ?? 0
      guard end > 0, end <= (list.count ?? 0) else {
        throw DecodingError.dataCorruptedError(in: list, debugDescription: "Invalid transcript boundary")
      }
      let lookahead = edge?.index == nil ? CachedTranscriptSnapshots.restoredItemLimit : 0
      let limit = edge == nil ? 0 : OpenCodeClient.historyPageLimit
      offset = max(0, end - limit - lookahead - 1)
      while list.currentIndex < offset {
        if list.currentIndex.isMultiple(of: 128) { try Task.checkCancellation() }
        _ = try list.decode(Skip.self)
      }
      while list.currentIndex < end {
        try Task.checkCancellation()
        rows.append(try list.decode(OpenCodeTranscriptItem.self))
      }
      if let edge, edge.index != nil {
        guard !list.isAtEnd, try list.decode(OpenCodeTranscriptItem.self).id == edge.id else {
          throw DecodingError.dataCorruptedError(in: list, debugDescription: "Transcript boundary changed")
        }
      }
    }
  }

  func readWindow(_ entry: Entry, before edge: CachedTranscriptSnapshots.Edge?) -> CachedTranscriptSnapshots.Window? {
    let decoder = JSONDecoder()
    decoder.userInfo[WindowRead.boundary] = edge
    guard let data = try? Data(contentsOf: fileURL(entry.key), options: .mappedIfSafe),
          let result = try? decoder.decode(WindowRead.self, from: data) else {
      return CachedTranscriptSnapshots.Window.read(entry.items, before: edge)
    }
    guard !Task.isCancelled else { return nil }
    if edge == nil { StorageAttribution.noteReferences(in: data, for: entry.key) }
    if let edge, edge.index != nil {
      return CachedTranscriptSnapshots.Window(result.rows, offset: result.offset, before: edge)
    }
    var rows = result.rows
    var offset = result.offset
    if !entry.items.isEmpty, state.withLock({ $0.written[entry.key]?.token !== entry.itemsToken }) {
      let merged = CachedTranscriptSnapshots.merged(rows, entry.items)
      if merged.count == entry.items.count, rows.first?.id != entry.items.first?.id { offset = 0 }
      rows = merged
    }
    if let edge {
      guard let index = rows.lastIndex(where: { $0.id == edge.id }), index > 0 else { return nil }
      rows.removeSubrange(index...)
    }
    return CachedTranscriptSnapshots.Window(rows, offset: offset, before: edge)
  }

  func read() -> CachedTranscriptSnapshots? {
    switch readIndex() {
    case let .read(index):
      let ordered = index.entries.sorted { CachedTranscriptSnapshots.precedes($0.entry, $1.entry) }
      var entries: [Entry] = []
      var written: [Key: Written] = [:]
      var loadedCount = 0
      var loadedBytes = 0
      for meta in ordered where written[meta.key] == nil {
        var entry = meta.entry
        if loadedCount < CachedTranscriptSnapshots.launchEntries,
           loadedBytes + meta.bytes <= CachedTranscriptSnapshots.maximumBytes,
           let items = readItems(meta.key) {
          entry.items = items
          loadedCount += 1
          loadedBytes += meta.bytes
          written[meta.key] = Written(token: entry.itemsToken, bytes: meta.bytes)
        } else {
          entry.awaitsItems = true
          written[meta.key] = Written(token: nil, bytes: meta.bytes)
        }
        entries.append(entry)
      }
      state.withLock { state in
        state.written = written
        state.indexUnreadable = false
      }
      return CachedTranscriptSnapshots(entries: entries)
    case .unreadable:
      state.withLock { $0.indexUnreadable = true }
      return nil
    case .missing:
      guard let legacy, let data = try? Data(contentsOf: legacy),
            let decoded = try? JSONDecoder().decode(CachedTranscriptSnapshots.self, from: data),
            decoded.version == CachedTranscriptSnapshots.currentVersion
      else { return nil }
      state.withLock { state in
        state.migratesLegacy = true
        state.needsWrite = true
      }
      return decoded
    }
  }

  func takeNeedsWrite() -> Bool {
    state.withLock { state in
      defer { state.needsWrite = false }
      return state.needsWrite
    }
  }

  func onLateEntries(_ handler: @escaping @Sendable ([Entry]) -> Void) {
    state.withLock { $0.onLateEntries = handler }
  }

  func bytes(_ snapshot: CachedTranscriptSnapshots) -> [Key: Int] {
    state.withLock { state in
      var bytes = state.written.mapValues(\.bytes)
      for entry in state.diskOnly { bytes[entry.key] = entry.bytes }
      return bytes
    }
  }

  func write(_ snapshot: CachedTranscriptSnapshots) -> Bool {
    writing.withLock { _ in writeLocked(snapshot) }
  }

  private func writeLocked(_ snapshot: CachedTranscriptSnapshots) -> Bool {
    var late: [Entry] = []
    if state.withLock({ $0.indexUnreadable }) {
      switch readIndex() {
      case .unreadable:
        return false
      case .missing:
        state.withLock { $0.indexUnreadable = false }
      case let .read(index):
        let known = Set(snapshot.entries.map(\.key))
        let diskOnly = index.entries.filter { !known.contains($0.key) }
        state.withLock { state in
          state.indexUnreadable = false
          state.diskOnly = diskOnly
          for meta in diskOnly { state.written[meta.key] = Written(token: nil, bytes: meta.bytes) }
        }
        late = diskOnly.map { meta in
          var entry = meta.entry
          entry.awaitsItems = true
          return entry
        }
      }
    }
    var (written, diskOnly) = state.withLock { ($0.written, $0.diskOnly) }
    let keys = Set(snapshot.entries.map(\.key))
    diskOnly.removeAll { keys.contains($0.key) }
    var index = Index()
    index.entries.reserveCapacity(snapshot.entries.count + diskOnly.count)
    let encoder = JSONEncoder()
    var failed = false
    for entry in snapshot.entries {
      let key = entry.key
      let bytes: Int
      if entry.awaitsItems && entry.items.isEmpty {
        bytes = written[key]?.bytes ?? 0
      } else if let existing = written[key], existing.token === entry.itemsToken {
        bytes = existing.bytes
      } else {
        let items = entry.awaitsItems ? CachedTranscriptSnapshots.merged(readItems(key) ?? [], entry.items) : entry.items
        guard let data = try? encoder.encode(items) else { continue }
        guard ProtectedFileStorage.writeProtected(data, to: fileURL(key)) else {
          failed = true
          break
        }
        written[key] = Written(token: entry.itemsToken, bytes: data.count)
        StorageAttribution.noteReferences(in: data, for: key)
        bytes = data.count
      }
      index.entries.append(IndexEntry(entry, bytes: bytes))
    }
    guard !failed else {
      state.withLock { $0.written = written }
      return false
    }
    index.entries += diskOnly
    let kept = keys.union(diskOnly.map(\.key))
    for key in written.keys where !kept.contains(key) {
      ProtectedFileStorage.removeIfPresent(fileURL(key))
      written[key] = nil
    }
    if index.entries.isEmpty, legacy.map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true {
      ProtectedFileStorage.removeIfPresent(indexURL)
    } else {
      guard let data = try? encoder.encode(index), ProtectedFileStorage.writeProtected(data, to: indexURL) else {
        state.withLock { $0.written = written }
        return false
      }
    }
    let (migrates, onLate) = state.withLock { state in
      state.written = written
      state.diskOnly = diskOnly
      defer { state.migratesLegacy = false }
      return (state.migratesLegacy, state.onLateEntries)
    }
    if migrates, let legacy { ProtectedFileStorage.removeIfPresent(legacy) }
    if let recent = snapshot.entries.filter({ $0.lastAccessedAt != nil }).max(by: { $0.recencyDate < $1.recencyDate }) {
      StorageAttribution.noteRecent(recent.key)
    }
    if !late.isEmpty { onLate?(late) }
    return true
  }

  func remove() {
    writing.withLock { _ in
      state.withLock { state in
        state.written = [:]
        state.diskOnly = []
        state.indexUnreadable = false
        state.migratesLegacy = false
        state.needsWrite = false
      }
      ProtectedFileStorage.removeIfPresent(root)
      if let legacy { ProtectedFileStorage.removeIfPresent(legacy) }
    }
  }
}
