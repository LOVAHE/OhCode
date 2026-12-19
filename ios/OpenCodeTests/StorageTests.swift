import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct StorageTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)
  private static let day: TimeInterval = 86_400

  private static func policy(
    images: StorageAutoRemove = .month,
    files: StorageAutoRemove = .month,
    conversations: StorageAutoRemove = .never,
    linkPreviews: StorageAutoRemove = .month,
    limit: StorageCacheLimit = .gb1
  ) -> StoragePolicy {
    StoragePolicy(
      autoRemove: [.images: images, .files: files, .conversations: conversations, .linkPreviews: linkPreviews],
      limit: limit
    )
  }

  private static func candidate(
    _ name: String,
    _ category: StorageCategory,
    megabytes: Int64,
    daysAgo: Double,
    isProtected: Bool = false
  ) -> StorageCandidate {
    StorageCandidate(
      target: .path(URL(fileURLWithPath: "/tmp/\(name)")),
      category: category,
      bytes: megabytes * 1_024 * 1_024,
      lastUsed: now.addingTimeInterval(-daysAgo * day),
      isProtected: isProtected
    )
  }

  private static func names(_ removed: [StorageCandidate]) -> [String] {
    removed.map { candidate in
      switch candidate.target {
      case let .path(url): url.lastPathComponent
      case let .conversation(key): key.sessionID
      }
    }
  }

  private static func temporaryDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(component: "storage-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  // MARK: Limits

  @Test func theCapRemovesTheLeastRecentlyUsedImagesFilesAndConversationsUntilUnderNinetyPercent() {
    let candidates = [
      Self.candidate("old-image", .images, megabytes: 100, daysAgo: 5),
      Self.candidate("new-image", .images, megabytes: 100, daysAgo: 0.1),
      Self.candidate("old-file", .files, megabytes: 100, daysAgo: 4),
      Self.candidate("mid-file", .files, megabytes: 50, daysAgo: 2),
      StorageCandidate(
        target: .conversation(StorageSessionKey(serverID: "s", sessionID: "old-conversation")),
        category: .conversations, bytes: 30 * 1_024 * 1_024, lastUsed: Self.now.addingTimeInterval(-3 * Self.day)
      ),
    ]
    let removed = StorageEngine.plan(candidates, policy: Self.policy(limit: .mb256), now: Self.now)
    #expect(Self.names(removed) == ["old-image", "old-file"])
    let left = candidates.reduce(0) { $0 + $1.bytes } - removed.reduce(0) { $0 + $1.bytes }
    #expect(left <= (StorageCacheLimit.mb256.bytes ?? 0) / 10 * 9)
  }

  @Test func underTheCapNothingGoesAndNoLimitNeverRemovesForSize() {
    let candidates = [
      Self.candidate("a", .images, megabytes: 100, daysAgo: 1),
      Self.candidate("b", .files, megabytes: 100, daysAgo: 2),
    ]
    #expect(StorageEngine.plan(candidates, policy: Self.policy(limit: .mb256), now: Self.now).isEmpty)
    let huge = [Self.candidate("huge", .images, megabytes: 8_000, daysAgo: 1)]
    #expect(StorageEngine.plan(huge, policy: Self.policy(limit: .unlimited), now: Self.now).isEmpty)
    #expect(Self.names(StorageEngine.plan(huge, policy: Self.policy(limit: .gb5), now: Self.now)) == ["huge"])
  }

  @Test func autoRemoveTakesWhatWasNotOpenedWithinEachCategorysAge() {
    let candidates = [
      Self.candidate("image-2d", .images, megabytes: 1, daysAgo: 2),
      Self.candidate("image-10h", .images, megabytes: 1, daysAgo: 10.0 / 24),
      Self.candidate("file-8d", .files, megabytes: 1, daysAgo: 8),
      Self.candidate("file-6d", .files, megabytes: 1, daysAgo: 6),
      Self.candidate("link-31d", .linkPreviews, megabytes: 1, daysAgo: 31),
      Self.candidate("link-29d", .linkPreviews, megabytes: 1, daysAgo: 29),
      StorageCandidate(
        target: .conversation(StorageSessionKey(serverID: "s", sessionID: "conversation-400d")),
        category: .conversations, bytes: 1, lastUsed: Self.now.addingTimeInterval(-400 * Self.day)
      ),
    ]
    let removed = StorageEngine.plan(candidates, policy: Self.policy(images: .day, files: .week), now: Self.now)
    #expect(Set(Self.names(removed)) == ["image-2d", "file-8d", "link-31d"])
    let never = StorageEngine.plan(
      candidates,
      policy: Self.policy(images: .never, files: .never, conversations: .never, linkPreviews: .never),
      now: Self.now
    )
    #expect(never.isEmpty)
  }

  @Test func protectedConversationsAndUnlimitedCategoriesAreNeverRemovedForSize() {
    let candidates = [
      Self.candidate("working", .conversations, megabytes: 300, daysAgo: 60, isProtected: true),
      Self.candidate("previews", .linkPreviews, megabytes: 400, daysAgo: 0.5),
      Self.candidate("image", .images, megabytes: 10, daysAgo: 1),
    ]
    let removed = StorageEngine.plan(candidates, policy: Self.policy(conversations: .day, limit: .mb256), now: Self.now)
    #expect(Self.names(removed) == ["image"])
    #expect(!StorageCategory.limited.contains(.drafts))
    #expect(!StorageCategory.limited.contains(.diagnostics))
  }

  @Test func defaultsAreAMonthForMediaAndPreviewsNeverForConversationsAndOneGigabyte() {
    #expect(StorageCategory.images.defaultAutoRemove == .month)
    #expect(StorageCategory.files.defaultAutoRemove == .month)
    #expect(StorageCategory.linkPreviews.defaultAutoRemove == .month)
    #expect(StorageCategory.conversations.defaultAutoRemove == .never)
    #expect(StorageCacheLimit.defaultValue == .gb1)
    #expect(StorageCacheLimit.gb1.bytes == 1_073_741_824)
  }

  @Test func conversationsAutoRemoveSparesSessionsThatNeedYouOrAreRunning() {
    var cache = CachedTranscriptSnapshots(entries: [
      .init(serverID: "s", sessionID: "old", updatedAt: Self.now.addingTimeInterval(-10 * Self.day), items: []),
      .init(serverID: "s", sessionID: "working", updatedAt: Self.now.addingTimeInterval(-10 * Self.day), items: [],
            priority: .init(isWorking: true)),
      .init(serverID: "s", sessionID: "fresh", updatedAt: Self.now.addingTimeInterval(-Self.day), items: []),
    ])
    cache.evict(now: Self.now, maximumAge: StorageAutoRemove.week.interval)
    #expect(cache.entries.map(\.sessionID) == ["working", "fresh"])
    cache.evict(now: Self.now, maximumAge: nil)
    #expect(cache.entries.count == 2)
  }

  // MARK: Transcripts

  @Test func mergingKeepsOlderPagesAndLetsTheLoadedTailWin() {
    let older = (0..<5).map { OpenCodeTranscriptItem.userText(id: "m\($0)", text: "Old \($0)") }
    let tail: [OpenCodeTranscriptItem] = [
      .userText(id: "m3", text: "Edited 3"),
      .userText(id: "m5", text: "New 5"),
    ]
    let merged = CachedTranscriptSnapshots.merged(older, tail)
    #expect(merged.map(\.id) == ["m0", "m1", "m2", "m3", "m5"])
    #expect(merged[3] == .userText(id: "m3", text: "Edited 3"))
    let gap: [OpenCodeTranscriptItem] = [.userText(id: "m9", text: "Far ahead")]
    #expect(CachedTranscriptSnapshots.merged(older, gap).map(\.id) == ["m0", "m1", "m2", "m3", "m4", "m9"])
    #expect(CachedTranscriptSnapshots.merged([], tail) == tail)
  }

  @Test func upsertKeepsEveryLoadedMessageButRestoresOnlyTheTail() {
    let session = OpenCodeSession(id: "ses_long", title: "Long", projectID: "p", directory: "/p", updatedAt: Self.now)
    let pages = (0..<80).map { OpenCodeTranscriptItem.userText(id: String(format: "m%03d", $0), text: "\($0)") }
    var cache = CachedTranscriptSnapshots()
    cache.upsertEntries(for: "s", with: [.init(serverID: "s", sessionID: session.id, updatedAt: Self.now, items: pages)])
    let tail = Array(pages.suffix(SessionFeature.initialFetchLimit)) + [.userText(id: "m080", text: "80")]
    cache.upsertEntries(for: "s", with: [.init(serverID: "s", sessionID: session.id, updatedAt: Self.now, items: tail)])
    #expect(cache.entries.first?.items.count == 81)
    #expect(cache.validItems(serverID: "s", session: session)?.count == SessionFeature.initialFetchLimit)
    #expect(cache.validItems(serverID: "s", session: session)?.last?.id == "m080")
  }

  @Test func sessionsDeletedOnTheServerOrMissingFromTheListKeepTheirTranscripts() {
    let listed = OpenCodeSession(id: "listed", title: "Listed", projectID: "p", directory: "/p", updatedAt: Self.now)
    var cache = CachedTranscriptSnapshots(entries: [
      .init(serverID: "s", sessionID: "older-page", updatedAt: Self.now, items: [.userText(id: "a", text: "A")]),
      .init(serverID: "s", sessionID: "deleted", updatedAt: Self.now, items: [.userText(id: "b", text: "B")]),
    ])
    #expect(cache.markDeletedOnServer(serverID: "s", sessionID: "deleted", at: Self.now))
    #expect(!cache.markDeletedOnServer(serverID: "s", sessionID: "deleted", at: Self.now))
    cache.upsertEntries(
      for: "s",
      with: [.init(serverID: "s", sessionID: listed.id, updatedAt: Self.now, items: [.userText(id: "c", text: "C")], session: listed)],
      listed: [listed.id: listed],
      now: Self.now
    )
    #expect(Set(cache.entries.map(\.sessionID)) == ["listed", "older-page", "deleted"])
    #expect(cache.entries.first { $0.sessionID == "deleted" }?.deletedOnServerAt == Self.now)
    #expect(cache.entries.first { $0.sessionID == "deleted" }?.items == [.userText(id: "b", text: "B")])
    #expect(cache.entries.first { $0.sessionID == "listed" }?.session?.title == "Listed")
  }

  @Test func aLargeCacheKeepsOnlyHotSessionsInMemoryAtLaunchAndReadsColdSessionsOnDemand() async throws {
    let root = try Self.temporaryDirectory("transcripts")
    defer { try? FileManager.default.removeItem(at: root) }
    let big = String(repeating: "x", count: 600_000)
    let entries = (0..<30).map { index in
      let session = OpenCodeSession(
        id: "ses_\(index)", title: "Session \(index)", projectID: "p", directory: "/p",
        updatedAt: Self.now.addingTimeInterval(Double(index))
      )
      return CachedTranscriptSnapshots.Entry(
        serverID: "s", sessionID: session.id, updatedAt: session.updatedAt,
        items: [.userText(id: "m\(index)", text: index == 0 ? "needle in cold session" : (index.isMultiple(of: 2) ? big : "small \(index)"))],
        session: session
      )
    }
    let writer = TranscriptCacheDirectory(root: root, legacy: nil)
    #expect(writer.write(CachedTranscriptSnapshots(entries: entries)))
    let files = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != "index.json" }
    #expect(files.count == 30)

    let reader = TranscriptCacheDirectory(root: root, legacy: nil)
    let persistence = TranscriptCachePersistence.make(backing: .directory(reader))
    let restored = try #require(persistence.load())
    #expect(restored.entries.count == 30)
    let loaded = restored.entries.filter(\.isLoaded)
    let cold = restored.entries.filter { !$0.isLoaded }
    #expect(loaded.count <= CachedTranscriptSnapshots.launchEntries)
    #expect(!cold.isEmpty)
    #expect(cold.allSatisfy(\.items.isEmpty))

    let coldEntry = try #require(cold.first { $0.sessionID == "ses_0" })
    let onDemand = try #require(await persistence.loadItems(coldEntry.key))
    #expect(onDemand == [.userText(id: "m0", text: "needle in cold session")])
    #expect(restored.entries.first { $0.sessionID == "ses_0" }?.items.isEmpty == true)

    let search = SessionContentSearchClient.live(loadItems: persistence.loadItems)
    let sources = restored.entries.compactMap { entry -> SessionContentSource? in
      guard let session = entry.session else { return nil }
      return SessionContentSource(
        session: session, deletedOnServer: false, token: entry.encodingToken,
        items: entry.items, loadsFromDisk: !entry.isLoaded
      )
    }
    let hits = await search.search(SessionContentQuery(serverID: "s", text: "needle", sources: sources))
    #expect(hits.map(\.session.id) == ["ses_0"])
    #expect(reader.bytes(restored).values.reduce(0, +) > 0)
  }

  @Test func openingAColdSessionLoadsItsTailOffTheMainThreadAndYieldsToAFresherNetworkPage() async {
    let server = OpenCodeServer(url: "http://127.0.0.1:4096", username: "opencode", password: "")
    let session = OpenCodeSession(id: "ses_cold", title: "Cold", projectID: "p", directory: "/p", updatedAt: Self.now)
    let coldItems = (0..<40).map { OpenCodeTranscriptItem.userText(id: "c\($0)", text: "Cold \($0)") }
    let networkItems: [OpenCodeTranscriptItem] = [.userText(id: "n0", text: "From server")]

    var entry = CachedTranscriptSnapshots.Entry(
      serverID: server.persistenceID, sessionID: session.id, updatedAt: session.updatedAt, items: [], session: session
    )
    entry.awaitsItems = true

    var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [session], activeSessionIDs: []))
    state.connectionStatus = .connected
    state.sessionDetail = nil
    state.$cachedTranscriptSnapshots.withLock { $0 = CachedTranscriptSnapshots(entries: [entry]) }
    defer { state.$cachedTranscriptSnapshots.withLock { $0 = CachedTranscriptSnapshots() } }

    let networkGate = AsyncStream<Void>.makeStream()
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.homeSnapshotDate = .constant(Self.now)
      $0.transcriptCachePersistence.loadItems = { key in
        key == entry.key ? coldItems : nil
      }
      $0.openCodeClient.transcript = { _, _, _ in
        for await _ in networkGate.stream { break }
        return networkItems
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sessionTapped(session.id))
    #expect(store.state.sessionDetail?.isLoading == true)
    #expect(store.state.sessionDetail?.items.isEmpty == true)

    await store.receive(\.coldCachedTranscriptLoaded)
    #expect(store.state.sessionDetail?.isLoading == false)
    #expect(store.state.sessionDetail?.items == Array(coldItems.suffix(CachedTranscriptSnapshots.restoredItemLimit)))
    #expect(store.state.transcriptCache[session.id] == Array(coldItems.suffix(CachedTranscriptSnapshots.restoredItemLimit)))

    networkGate.continuation.yield()
    networkGate.continuation.finish()
    await store.receive(\.selectedTranscriptResponse)
    await store.finish()
    #expect(store.state.sessionDetail?.items == networkItems)
    #expect(store.state.sessionDetail?.initialTranscriptIsFresh == true)

    let transition = store.state.detailGeneration
    await store.send(.coldCachedTranscriptLoaded(sessionID: session.id, transition: transition, coldItems))
    #expect(store.state.sessionDetail?.items == networkItems)
  }

  @Test func theOldSingleFileMovesIntoTheDirectoryStore() throws {
    let root = try Self.temporaryDirectory("migrate")
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appending(component: "transcript-snapshots.json")
    let old = CachedTranscriptSnapshots(entries: [
      .init(serverID: "s", sessionID: "kept", updatedAt: Self.now, items: [.userText(id: "m", text: "Kept")]),
    ])
    try JSONEncoder().encode(old).write(to: legacy)
    let directory = TranscriptCacheDirectory(root: root.appending(component: "Transcripts", directoryHint: .isDirectory), legacy: legacy)
    let migrated = try #require(directory.read())
    #expect(migrated.entries.map(\.items) == old.entries.map(\.items))
    #expect(directory.takeNeedsWrite())
    #expect(directory.write(migrated))
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
    let reread = try #require(TranscriptCacheDirectory(root: directory.root, legacy: legacy).read())
    #expect(reread.entries.first?.items == [.userText(id: "m", text: "Kept")])
  }

  // MARK: Attribution and sizes

  @Test func cachedFilesRecordTheirSessionAndTranscriptsClaimTheMediaTheyMention() throws {
    let root = try Self.temporaryDirectory("attribution")
    defer { try? FileManager.default.removeItem(at: root) }
    let key = StorageSessionKey(serverID: "server-\(UUID().uuidString)", sessionID: "ses_media")
    let file = root.appending(component: "a.bin")
    try Data([1, 2, 3]).write(to: file)
    #expect(StorageAttribution.read(at: file) == nil)
    StorageAttribution.record(key, at: file)
    #expect(StorageAttribution.read(at: file) == key)

    let hash = String(repeating: "c7", count: 32)
    let transcript = try JSONEncoder().encode([
      OpenCodeTranscriptItem.userImages(id: "img", images: [OpenCodeImageAttachment(id: "i", mediaHash: hash)]),
    ])
    #expect(StorageAttribution.mediaHashes(in: transcript) == [hash])
    StorageAttribution.noteReferences(in: transcript, for: key)
    #expect(StorageAttribution.owner(ofHash: hash) == key)
    #expect(StorageAttribution.current(hash: hash) == key)
    StorageAttribution.forgetServer(key.serverID)
    #expect(StorageAttribution.owner(ofHash: hash) == nil)
  }

  @Test func theReportCountsEachCategoryAndGroupsImagesFilesAndConversationsBySession() async throws {
    let root = try Self.temporaryDirectory("report")
    defer { try? FileManager.default.removeItem(at: root) }
    let media = root.appending(component: "media", directoryHint: .isDirectory)
    let agentFiles = root.appending(component: "AgentFiles", directoryHint: .isDirectory)
    let previews = root.appending(component: "previews", directoryHint: .isDirectory)
    for folder in [media, agentFiles.appending(component: "abc", directoryHint: .isDirectory), previews] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let session = StorageSessionKey(serverID: "server-\(UUID().uuidString)", sessionID: "ses_one")
    let image = media.appending(component: String(repeating: "d8", count: 32) + ".blob")
    try Data(count: 10_000).write(to: image)
    StorageAttribution.record(session, at: image)
    let stray = media.appending(component: String(repeating: "e9", count: 32) + ".blob")
    try Data(count: 4_000).write(to: stray)
    let file = agentFiles.appending(component: "abc/report.pdf")
    try Data(count: 20_000).write(to: file)
    StorageAttribution.record(session, at: file)
    try Data(count: 1_000).write(to: previews.appending(component: "p.json"))

    let persistence = TranscriptCachePersistence.make(storage: .inMemory())
    persistence.schedule(CachedTranscriptSnapshots(entries: [
      .init(serverID: session.serverID, sessionID: session.sessionID, updatedAt: Self.now, items: [.userText(id: "m", text: "Hi")],
            session: OpenCodeSession(id: session.sessionID, title: "First Session", projectID: "p", directory: "/p", updatedAt: Self.now),
            deletedOnServerAt: Self.now),
    ]))
    let engine = StorageEngine(
      roots: StorageRoots(
        mediaReferences: media, agentFiles: agentFiles, transcripts: [], linkPreviews: [previews],
        drafts: [], diagnostics: [], other: [], temporary: nil, caches: nil
      ),
      transcripts: persistence
    )
    let report = await engine.report(titles: [:])
    #expect(report.images.count == 2)
    #expect(report.files.map(\.name) == ["report.pdf"])
    #expect(report.bytes(.images) == 14_000)
    #expect(report.bytes(.files) == 20_000)
    #expect(report.bytes(.linkPreviews) > 0)
    let first = try #require(report.sessions.first { $0.key == session })
    #expect(first.title == "First Session")
    #expect(first.imageBytes == 10_000)
    #expect(first.fileBytes == 20_000)
    #expect(first.conversationBytes > 0)
    #expect(first.isDeletedOnServer)
    let unknown = try #require(report.sessions.first { $0.key == nil })
    #expect(unknown.title == "Unknown Session")
    #expect(unknown.imageBytes == 4_000)

    engine.removeMedia([session])
    let after = await engine.report(titles: [:])
    #expect(after.files.isEmpty)
    #expect(after.images.map(\.url) == [stray])
  }

  // MARK: Storage page

  @Test func clearingConversationsRemovesThePhonesCopyAndKeepsBackgroundReadsFromStoringItAgain() async {
    let key = StorageSessionKey(serverID: "s", sessionID: "ses_clear")
    var state = StorageFeature.State()
    state.$transcripts.withLock {
      $0.entries = [.init(serverID: key.serverID, sessionID: key.sessionID, updatedAt: Self.now, items: [.userText(id: "m", text: "Hi")])]
    }
    defer {
      state.$transcripts.withLock { $0.entries = [] }
      state.$clearedSessions.withLock { $0 = [] }
    }
    state.report = StorageReport(categories: [.conversations: 2_000, .images: 1_000])
    state.selectedCategories = [.conversations]
    let cleared = LockIsolated<Set<StorageCategory>>([])
    let store = TestStore(initialState: state) { StorageFeature() } withDependencies: {
      $0.storage.clear = { categories in cleared.setValue(categories) }
      $0.storage.report = { _ in StorageReport() }
    }
    await store.send(.clearSelectedTapped) {
      $0.confirmation = .clearSelected([.conversations], bytes: 2_000)
    }
    await store.send(.confirmed) {
      $0.confirmation = nil
      $0.isClearing = true
      $0.$transcripts.withLock { $0.entries = [] }
      $0.$clearedSessions.withLock { $0 = [key] }
    }
    await store.receive(.cleared) {
      $0.isClearing = false
      $0.isMeasuring = true
    }
    await store.receive(.reportLoaded(StorageReport())) {
      $0.isMeasuring = false
      $0.report = StorageReport()
    }
    #expect(cleared.value == [.conversations])
  }

  @Test func changingALimitAppliesItAndMeasuresAgain() async {
    let enforced = LockIsolated(0)
    let store = TestStore(initialState: StorageFeature.State()) { StorageFeature() } withDependencies: {
      $0.storage.enforce = { enforced.withValue { $0 += 1 } }
      $0.storage.report = { _ in StorageReport() }
    }
    defer {
      store.state.$cacheLimit.withLock { $0 = StorageCacheLimit.defaultValue }
      store.state.$imagesAutoRemove.withLock { $0 = StorageCategory.images.defaultAutoRemove }
    }
    await store.send(.cacheLimitChanged(.mb256)) {
      $0.$cacheLimit.withLock { $0 = .mb256 }
    }
    await store.receive(.refresh) { $0.isMeasuring = true }
    await store.receive(.reportLoaded(StorageReport())) {
      $0.isMeasuring = false
      $0.report = StorageReport()
    }
    await store.send(.autoRemoveChanged(.images, .day)) {
      $0.$imagesAutoRemove.withLock { $0 = .day }
    }
    await store.receive(.refresh) { $0.isMeasuring = true }
    await store.receive(.reportLoaded(StorageReport())) { $0.isMeasuring = false }
    #expect(enforced.value == 2)
  }
}
