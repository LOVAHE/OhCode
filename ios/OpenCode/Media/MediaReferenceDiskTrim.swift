import Foundation

extension MediaReferenceLoader {
  /// Deletes the least recently used blobs, reading only file metadata,
  /// until at most `limit` bytes remain (never `keeping`, just written).
  /// Returns the bytes left.
  nonisolated static func trim(_ directory: URL, to limit: Int, keeping: String) -> Int {
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
    let blobs = files.compactMap { url -> (url: URL, bytes: Int, used: Date)? in
      guard url.pathExtension == "blob", let values = try? url.resourceValues(forKeys: keys) else { return nil }
      return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
    }
    var total = blobs.reduce(0) { $0 + $1.bytes }
    guard total > limit else { return total }
    for blob in blobs.sorted(by: { $0.used < $1.used }) where total > limit && blob.url.lastPathComponent != "\(keeping).blob" {
      do {
        try FileManager.default.removeItem(at: blob.url)
        total -= blob.bytes
      } catch {
        AppLog.network.error("Media refs: couldn’t trim a blob (\((error as NSError).code))")
      }
    }
    AppLog.network.info("Media refs: trimmed disk cache to \(total) bytes")
    return total
  }
}
