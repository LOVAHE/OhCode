import Foundation
import Synchronization

nonisolated enum StorageAttribution {
  private struct Registry {
    var owners: [String: StorageSessionKey] = [:]
    var recent: StorageSessionKey?
  }

  private static let registry = Mutex(Registry())
  private static let attribute = "ai.opencode.session"

  static func noteReferences(in data: Data, for key: StorageSessionKey) {
    let hashes = mediaHashes(in: data)
    guard !hashes.isEmpty else { return }
    registry.withLock { registry in
      for hash in hashes { registry.owners[hash] = key }
    }
  }

  static func noteRecent(_ key: StorageSessionKey) {
    registry.withLock { $0.recent = key }
  }

  static func owner(ofHash hash: String) -> StorageSessionKey? {
    registry.withLock { $0.owners[hash.lowercased()] }
  }

  static func current(hash: String? = nil) -> StorageSessionKey? {
    registry.withLock { registry in
      hash.flatMap { registry.owners[$0.lowercased()] } ?? registry.recent
    }
  }

  static func forgetServer(_ serverID: String) {
    registry.withLock { registry in
      registry.owners = registry.owners.filter { $0.value.serverID != serverID }
      if registry.recent?.serverID == serverID { registry.recent = nil }
    }
  }

  static func mediaHashes(in data: Data) -> Set<String> {
    let marker = Data(#""mediaHash":""#.utf8)
    let quote = UInt8(ascii: "\"")
    var hashes: Set<String> = []
    var searchStart = data.startIndex
    while let found = data.range(of: marker, in: searchStart..<data.endIndex) {
      let valueStart = found.upperBound
      guard let valueEnd = data[valueStart...].firstIndex(of: quote) else { break }
      if valueEnd - valueStart <= 128, let hash = String(data: data[valueStart..<valueEnd], encoding: .utf8), !hash.isEmpty {
        hashes.insert(hash.lowercased())
      }
      searchStart = valueEnd
    }
    return hashes
  }

  static func record(_ key: StorageSessionKey?, at url: URL) {
    guard let key, let value = "\(key.serverID)\n\(key.sessionID)".data(using: .utf8) else { return }
    _ = url.withUnsafeFileSystemRepresentation { path in
      value.withUnsafeBytes { bytes in
        path.map { setxattr($0, attribute, bytes.baseAddress, bytes.count, 0, 0) }
      }
    }
  }

  static func read(at url: URL) -> StorageSessionKey? {
    url.withUnsafeFileSystemRepresentation { path -> StorageSessionKey? in
      guard let path else { return nil }
      let length = getxattr(path, attribute, nil, 0, 0, 0)
      guard length > 0, length < 4096 else { return nil }
      var buffer = [UInt8](repeating: 0, count: length)
      let read = getxattr(path, attribute, &buffer, length, 0, 0)
      guard read == length, let text = String(bytes: buffer, encoding: .utf8) else { return nil }
      let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2 else { return nil }
      return StorageSessionKey(serverID: String(parts[0]), sessionID: String(parts[1]))
    }
  }

  private static let usedAttribute = "ai.opencode.used"

  static func markUsed(_ url: URL, at now: Date = Date()) {
    var seconds = now.timeIntervalSinceReferenceDate
    _ = url.withUnsafeFileSystemRepresentation { path in
      path.map { setxattr($0, usedAttribute, &seconds, MemoryLayout<Double>.size, 0, 0) }
    }
  }

  static func lastUsed(_ url: URL, modified: Date?) -> Date {
    var seconds = 0.0
    let read = url.withUnsafeFileSystemRepresentation { path in
      path.map { getxattr($0, usedAttribute, &seconds, MemoryLayout<Double>.size, 0, 0) } ?? -1
    }
    let used = read == MemoryLayout<Double>.size ? Date(timeIntervalSinceReferenceDate: seconds) : nil
    return [used, modified].compactMap { $0 }.max() ?? .distantPast
  }
}
