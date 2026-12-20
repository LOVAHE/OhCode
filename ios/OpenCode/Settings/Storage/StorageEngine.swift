import Foundation

nonisolated struct StorageRoots: Equatable, Sendable {
  var mediaReferences: URL
  var agentFiles: URL
  var transcripts: [URL]
  var linkPreviews: [URL]
  var diagnostics: [URL]
  var other: [URL]
  var temporary: URL?
  var caches: URL?

  var imageSizes: [URL] {
    [mediaReferences.appending(component: "sizes.json")] + (caches.map { [$0.appending(component: "AgentImageSizes.json")] } ?? [])
  }

  static func diagnosticFiles(in directory: URL) -> [URL] {
    ["current.jsonl", "current.1.jsonl", "previous.jsonl", "previous.1.jsonl",
     "MetricKit/metrickit-payloads.json", "Performance/reports", "Performance/metrickit-inbox.json"]
      .map { directory.appending(path: $0) }
  }

  static var live: Self {
    let support = URL.applicationSupportDirectory.appending(component: "OpenCode", directoryHint: .isDirectory)
    let caches = URL.cachesDirectory
    let diagnostics = DiagnosticsJournal.liveDirectory
    return Self(
      mediaReferences: MediaReferenceLoader.liveDirectory,
      agentFiles: AgentFileLoader.cacheRoot,
      transcripts: [TranscriptCachePersistence.liveDirectory, TranscriptCachePersistence.legacyFile],
      linkPreviews: ["link-previews", "site-icons", "project-icons"].map {
        caches.appending(component: $0, directoryHint: .isDirectory)
      },
      diagnostics: diagnosticFiles(in: diagnostics),
      other: [
        diagnostics.appending(component: "foreground"),
        diagnostics.appending(path: "Performance/active"),
        support.appending(component: "storage-cleared-sessions.json"),
      ],
      temporary: FileManager.default.temporaryDirectory,
      caches: caches
    )
  }
}

nonisolated struct StorageCandidate: Equatable, Sendable {
  enum Target: Hashable, Sendable {
    case path(URL)
    case conversation(StorageSessionKey)
  }

  var target: Target
  var category: StorageCategory
  var bytes: Int64
  var lastUsed: Date
  var isProtected = false
}

nonisolated struct StorageEngine: Sendable {
  var roots: StorageRoots
  var transcripts: TranscriptCachePersistence
  var composer: ComposerPersistence
  var clearDiagnostics: @Sendable () -> Void


  static func plan(_ candidates: [StorageCandidate], policy: StoragePolicy, now: Date) -> [StorageCandidate] {
    var removed: [StorageCandidate] = []
    var kept: [StorageCandidate] = []
    for candidate in candidates {
      if !candidate.isProtected,
         let age = policy.maximumAge(candidate.category),
         candidate.lastUsed < now.addingTimeInterval(-age) {
        removed.append(candidate)
      } else {
        kept.append(candidate)
      }
    }
    guard let limit = policy.limit.bytes else { return removed }
    let limited = kept.filter { StorageCategory.limited.contains($0.category) }
    var total = limited.reduce(0) { $0 + $1.bytes }
    guard total > limit else { return removed }
    let target = limit / 10 * 9
    for candidate in limited.filter({ !$0.isProtected }).sorted(by: { $0.lastUsed < $1.lastUsed }) {
      guard total > target else { break }
      removed.append(candidate)
      total -= candidate.bytes
    }
    return removed
  }

  @discardableResult
  func enforce(policy: StoragePolicy, now: Date) async -> Bool {
    let usage = await transcripts.usage()
    var candidates = images().map { StorageCandidate(target: .path($0.removable), category: .images, bytes: $0.bytes, lastUsed: $0.lastUsed) }
    candidates += files().map { StorageCandidate(target: .path($0.removable), category: .files, bytes: $0.bytes, lastUsed: $0.lastUsed) }
    candidates += usage.map {
      StorageCandidate(target: .conversation($0.key), category: .conversations, bytes: $0.bytes, lastUsed: $0.lastUsed, isProtected: $0.isProtected)
    }
    candidates += roots.linkPreviews.flatMap { Self.entries(in: $0) }.map {
      StorageCandidate(target: .path($0.url), category: .linkPreviews, bytes: $0.bytes, lastUsed: $0.lastUsed)
    }
    let removed = Self.plan(candidates, policy: policy, now: now)
    var conversations: Set<StorageSessionKey> = []
    var removedImages = false
    for candidate in removed {
      switch candidate.target {
      case let .path(url):
        ProtectedFileStorage.removeIfPresent(url)
        if candidate.category == .images { removedImages = true }
      case let .conversation(key):
        conversations.insert(key)
      }
    }
    transcripts.evict(conversations)
    if !removed.isEmpty {
      AppLog.app.info("Storage limits removed \(removed.count) items (\(removed.reduce(0) { $0 + $1.bytes }) bytes)")
    }
    return removedImages
  }


  func report(titles: [StorageSessionKey: String], openDrafts: Set<ComposerDraftKey> = []) async -> StorageReport {
    await transcripts.flush()
    let usage = await transcripts.usage()
    let drafts = await composer.draftUsage(openDrafts)
    let images = images()
    let files = files()
    var report = StorageReport()
    report.images = images.sorted { $0.bytes > $1.bytes }
    report.files = files.sorted { $0.bytes > $1.bytes }
    report.categories[.images] = images.reduce(0) { $0 + $1.bytes } + roots.imageSizes.reduce(0) { $0 + Self.size(of: $1) }
    report.categories[.files] = Self.size(of: roots.agentFiles)
    report.categories[.conversations] = roots.transcripts.reduce(0) { $0 + Self.size(of: $1) }
    report.categories[.linkPreviews] = roots.linkPreviews.reduce(0) { $0 + Self.size(of: $1) }
    report.categories[.drafts] = drafts.clearable
    report.categories[.diagnostics] = roots.diagnostics.reduce(0) { $0 + Self.size(of: $1) }
    var other = roots.other.reduce(drafts.retained) { $0 + Self.size(of: $1) }
    other += roots.temporary.map(Self.size(of:)) ?? 0
    if let caches = roots.caches {
      let claimed = [roots.mediaReferences, roots.agentFiles] + roots.linkPreviews + roots.imageSizes
      let unclaimed = (try? FileManager.default.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? []
      let claimedPaths = Set(claimed.map(\.standardizedFileURL.path))
      other += unclaimed.filter { !claimedPaths.contains($0.standardizedFileURL.path) }.reduce(0) { $0 + Self.size(of: $1) }
    }
    report.categories[.other] = other
    let disk = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
      forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
    )
    report.freeDiskBytes = disk?.volumeAvailableCapacityForImportantUsage
    report.totalDiskBytes = disk?.volumeTotalCapacity.map { Int64($0) }
    report.sessions = Self.sessions(usage: usage, images: images, files: files, titles: titles)
    return report
  }

  static func sessions(
    usage: [TranscriptCacheUsage],
    images: [StorageItem],
    files: [StorageItem],
    titles: [StorageSessionKey: String]
  ) -> [StorageSessionUsage] {
    var sessions: [StorageSessionKey?: StorageSessionUsage] = [:]
    func entry(_ key: StorageSessionKey?) -> StorageSessionUsage {
      sessions[key] ?? StorageSessionUsage(
        key: key,
        title: key.map { titles[$0] ?? "Untitled Session" } ?? "Unknown Session"
      )
    }
    for transcript in usage {
      var session = entry(transcript.key)
      session.conversationBytes += transcript.bytes
      if let title = transcript.title, !title.isEmpty { session.title = title }
      session.isDeletedOnServer = transcript.deletedOnServerAt != nil
      sessions[transcript.key] = session
    }
    for image in images {
      var session = entry(image.session)
      session.imageBytes += image.bytes
      sessions[image.session] = session
    }
    for file in files {
      var session = entry(file.session)
      session.fileBytes += file.bytes
      sessions[file.session] = session
    }
    return sessions.values.filter { $0.total > 0 }.sorted {
      $0.total != $1.total ? $0.total > $1.total : $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
  }

  func images() -> [StorageItem] {
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
    let blobs = (try? FileManager.default.contentsOfDirectory(at: roots.mediaReferences, includingPropertiesForKeys: keys)) ?? []
    return blobs.compactMap { url -> StorageItem? in
      guard url.pathExtension == "blob", let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
      let hash = url.deletingPathExtension().lastPathComponent
      let recorded = StorageAttribution.read(at: url)
      let session = StorageAttribution.owner(ofHash: hash) ?? recorded
      if let session, session != recorded { StorageAttribution.record(session, at: url) }
      let modified = values.contentModificationDate
      return StorageItem(
        kind: .image, url: url, removable: url, name: "Image " + hash.prefix(8),
        bytes: Int64(values.fileSize ?? 0), lastUsed: StorageAttribution.lastUsed(url, modified: modified), session: session
      )
    }
  }

  func files() -> [StorageItem] {
    AgentFileLoader.cachedFiles(in: roots.agentFiles).map { file in
      StorageItem(
        kind: .file, url: file.file, removable: file.folder, name: file.file.lastPathComponent,
        bytes: file.bytes, lastUsed: file.lastUsed, session: StorageAttribution.read(at: file.file)
      )
    }
  }


  func clear(_ categories: Set<StorageCategory>, openDrafts: Set<ComposerDraftKey> = []) async {
    if categories.contains(.conversations) { transcripts.remove() }
    if categories.contains(.drafts) { await composer.clearDrafts(openDrafts) }
    if categories.contains(.images) {
      remove(images())
      roots.imageSizes.forEach(ProtectedFileStorage.removeIfPresent)
    }
    if categories.contains(.files) { AgentFileLoader.clearCache(in: roots.agentFiles) }
    if categories.contains(.linkPreviews) {
      for directory in roots.linkPreviews { Self.removeContents(of: directory) }
    }
    if categories.contains(.diagnostics) { clearDiagnostics() }
  }

  func remove(_ items: [StorageItem]) {
    for item in items { ProtectedFileStorage.removeIfPresent(item.removable) }
  }

  func removeMedia(_ sessions: Set<StorageSessionKey?>) {
    removeMedia(where: { sessions.contains($0) })
  }

  func removeMedia(where matches: (StorageSessionKey?) -> Bool) {
    remove(images().filter { matches($0.session) } + files().filter { matches($0.session) })
  }


  struct DiskEntry: Equatable, Sendable {
    var url: URL
    var bytes: Int64
    var lastUsed: Date
  }

  static func entries(in directory: URL) -> [DiskEntry] {
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
    let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
    return urls.compactMap { url in
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
      return DiskEntry(
        url: url, bytes: Int64(values.fileSize ?? 0),
        lastUsed: StorageAttribution.lastUsed(url, modified: values.contentModificationDate)
      )
    }
  }

  static func size(of url: URL) -> Int64 {
    var url = url
    url.removeAllCachedResourceValues()
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
    guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
    guard values.isDirectory == true else {
      return Int64(values.fileSize ?? 0)
    }
    guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
    var total: Int64 = 0
    for case let child as URL in enumerator {
      guard let childValues = try? child.resourceValues(forKeys: keys), childValues.isDirectory != true else { continue }
      total += Int64(childValues.fileSize ?? 0)
    }
    return total
  }

  static func removeContents(of directory: URL) {
    let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    urls.forEach(ProtectedFileStorage.removeIfPresent)
  }
}
