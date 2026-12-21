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
    #expect(CachedTranscriptSnapshots.merged(older, gap).map(\.id) == ["m9"])
    let rewritten: [OpenCodeTranscriptItem] = [
      .userText(id: "m0", text: "Old 0"),
      .userText(id: "m1", text: "Old 1"),
      .userText(id: "m6", text: "After delete"),
    ]
    #expect(CachedTranscriptSnapshots.merged(Array(older.dropFirst()), rewritten).map(\.id) == ["m0", "m1", "m6"])
    #expect(CachedTranscriptSnapshots.merged([], tail) == tail)
    let reordered = [older[3], older[1], older[4]]
    #expect(CachedTranscriptSnapshots.merged(older, reordered) == reordered)
  }

  @Test func restorableDoesNotSplitLeadingMultiPartMessage() {
    let split = (0..<5).map {
      OpenCodeTranscriptItem.tool(
        id: "msg_001-tool-\($0)",
        call: OpenCodeToolCall(
          callID: "c\($0)", messageID: "msg_001", name: "read", status: .completed,
          input: .null, output: [], error: nil, metadata: [:]
        )
      )
    }
    let trailing = (2..<30).map {
      OpenCodeTranscriptItem.userText(id: String(format: "msg_%03d", $0), text: "Message \($0)")
    }
    let restored = CachedTranscriptSnapshots.restorable(split + trailing)
    #expect(restored.map(\.id) == trailing.map(\.id))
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

  @Test func coldHistoryReadsBoundedWindowsOnlyAtMatchingBoundaries() async throws {
    let root = try Self.temporaryDirectory("history-windows")
    defer { try? FileManager.default.removeItem(at: root) }
    let rows = (0..<200).map { OpenCodeTranscriptItem.userText(id: "m\($0)", text: "Message \($0)") }
    let directory = TranscriptCacheDirectory(root: root, legacy: nil)
    var entry = CachedTranscriptSnapshots.Entry(serverID: "s", sessionID: "a", updatedAt: Self.now, items: rows)
    #expect(directory.write(CachedTranscriptSnapshots(entries: [entry])))
    entry.items = []
    entry.awaitsItems = true
    let persistence = TranscriptCachePersistence.make(backing: .directory(directory))
    let tail = try #require(await persistence.loadWindow(entry, nil))
    #expect(tail.items == Array(rows[170...]))
    let first = try #require(await persistence.loadWindow(entry, tail.edge))
    #expect(first.items == Array(rows[90..<170]))
    let second = try #require(await persistence.loadWindow(entry, first.edge))
    #expect(second.items == Array(rows[10..<90]))
    let oldest = try #require(await persistence.loadWindow(entry, second.edge))
    #expect(oldest.items == Array(rows[..<10]))
    #expect(oldest.edge == nil)
    #expect(await persistence.loadWindow(entry, .init(index: 90, id: "m91")) == nil)
    #expect(await persistence.loadWindow(entry, .init(index: 500, id: "m90")) == nil)
  }

  @Test(arguments: [true, false])
  func openingAColdSessionLoadsItsTailOffTheMainThreadAndYieldsToAFresherNetworkPage(hasWatermark: Bool) async {
    let server = OpenCodeServer(url: "http://127.0.0.1:4096", username: "opencode", password: "")
    let session = OpenCodeSession(id: "ses_cold", title: "Cold", projectID: "p", directory: "/p", updatedAt: Self.now)
    let coldItems = (0..<40).map { OpenCodeTranscriptItem.userText(id: "c\($0)", text: "Cold \($0)") }
    let fresh = OpenCodeTranscriptItem.userText(id: "c39", text: "From server")
    let networkItems: [OpenCodeTranscriptItem] = hasWatermark
      ? Array(coldItems.suffix(30).dropLast()) + [fresh] : [.userText(id: "n0", text: "From server")]

    var entry = CachedTranscriptSnapshots.Entry(
      serverID: server.persistenceID, sessionID: session.id, updatedAt: session.updatedAt,
      items: [], watermark: hasWatermark ? 123 : nil, session: session
    )
    entry.awaitsItems = true

    let persistence = TranscriptCachePersistence.make(storage: .inMemory())
    var state = withDependencies {
      $0.transcriptCachePersistence = persistence
    } operation: {
      HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [session], activeSessionIDs: []))
    }
    state.connectionStatus = .connected
    state.sessionDetail = nil
    state.$cachedTranscriptSnapshots.withLock { $0 = CachedTranscriptSnapshots(entries: [entry]) }
    defer { state.$cachedTranscriptSnapshots.withLock { $0 = CachedTranscriptSnapshots() } }

    let key = entry.key
    let networkGate = AsyncStream<Void>.makeStream()
    let reads = LockIsolated<[String]>([])
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.homeSnapshotDate = .constant(Self.now)
      $0.transcriptCachePersistence = persistence
      $0.transcriptCachePersistence.loadWindow = { entry, edge in
        #expect(entry.key == key)
        #expect(edge == nil)
        reads.withValue { $0.append("disk") }
        return .init(coldItems)
      }
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.contextUsage = { _, _ in .empty }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        #expect(watermark == 123)
        reads.withValue { $0.append("updates") }
        for await _ in networkGate.stream { break }
        return .init(messages: [.init(id: "c39", items: [fresh])], watermark: 456, hasMore: false)
      }
      $0.openCodeClient.transcript = { _, _, limit in
        #expect(limit == 30)
        reads.withValue { $0.append("network") }
        for await _ in networkGate.stream { break }
        return networkItems
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.drawerRowPressed(session.id))
    #expect(store.state.backgroundTranscriptReads.isEmpty)
    await store.send(.sessionTapped(session.id))
    #expect(store.state.sessionDetail?.isLoading == true)
    #expect(store.state.sessionDetail?.items.isEmpty == true)

    await store.receive(\.sessionDetail.presented.refreshRequested)
    let source = store.state.sessionDetail?.cachedHistory
    await store.receive(\.sessionDetail.presented.cachedTailLoaded)
    #expect(store.state.sessionDetail?.isLoading == false)
    #expect(store.state.sessionDetail?.initialTranscriptIsFresh == false)
    #expect(store.state.sessionDetail?.items == Array(coldItems.suffix(CachedTranscriptSnapshots.restoredItemLimit)))
    #expect(store.state.transcriptCache[session.id] == Array(coldItems.suffix(CachedTranscriptSnapshots.restoredItemLimit)))

    networkGate.continuation.yield()
    networkGate.continuation.finish()
    await store.receive(\.sessionDetail.presented.refreshResponse)
    await store.receive(\.sessionDetail.presented.acceptedTranscriptUpdated)
    #expect(reads.value == ["disk", hasWatermark ? "updates" : "network"])
    #expect(store.state.sessionDetail?.items == networkItems)
    #expect(store.state.sessionDetail?.initialTranscriptIsFresh == true)
    #expect(store.state.cachedTranscriptSnapshots.entries.first?.items == networkItems)
    guard let source else {
      Issue.record("Expected a disk source")
      return
    }
    let transition = store.state.detailGeneration
    await store.send(.sessionDetail(.presented(.cachedTailLoaded(visit: transition, requestID: 1, source, .init(coldItems)))))
    #expect(store.state.sessionDetail?.items == networkItems)
    await store.finish()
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
        diagnostics: [], other: [], temporary: nil, caches: nil
      ),
      transcripts: persistence,
      composer: .inMemory(),
      clearDiagnostics: {}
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
      $0.storage.clear = { categories, _ in cleared.setValue(categories) }
      $0.storage.report = { _, _ in StorageReport() }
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
    await store.receive(.cleared) { $0.isMeasuring = true }
    await store.receive(.reportLoaded(StorageReport())) {
      $0.isClearing = false
      $0.isMeasuring = false
      $0.report = StorageReport()
    }
    #expect(cleared.value == [.conversations])
  }

  @Test func clearSelectedMeasuresAllClearableCategoriesAgainAndKeepsOther() async throws {
    let root = try Self.temporaryDirectory("clear")
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appending(component: "Caches", directoryHint: .isDirectory)
    let temporary = root.appending(component: "tmp", directoryHint: .isDirectory)
    let support = root.appending(component: "Support", directoryHint: .isDirectory)
    let diagnostics = support.appending(component: "Diagnostics", directoryHint: .isDirectory)
    let performance = diagnostics.appending(component: "Performance", directoryHint: .isDirectory)
    let journal = DiagnosticsJournal(directory: diagnostics)
    let metrics = MetricKitStore(directory: diagnostics.appending(component: "MetricKit"))
    let perf = PerfStore(directory: performance)
    let legacy = support.appending(component: "transcript-snapshots.json")
    let directory = TranscriptCacheDirectory(root: support.appending(component: "Transcripts"), legacy: legacy)
    let transcripts = TranscriptCachePersistence.make(backing: .directory(directory))
    let composer = ComposerPersistence.make(storage: .live(support), debounce: .seconds(60))
    let roots = StorageRoots(
      mediaReferences: caches.appending(component: "media-references"),
      agentFiles: caches.appending(component: "AgentFiles"),
      transcripts: [directory.root, legacy],
      linkPreviews: ["link-previews", "site-icons", "project-icons"].map { caches.appending(component: $0) },
      diagnostics: StorageRoots.diagnosticFiles(in: diagnostics),
      other: [diagnostics.appending(component: "foreground"), performance.appending(component: "active")],
      temporary: temporary,
      caches: caches
    )
    let engine = StorageEngine(roots: roots, transcripts: transcripts, composer: composer) {
      perf.clearReports()
      journal.clear()
      metrics.clear()
      journal.waitForClear()
      metrics.flush()
    }
    func write(_ file: URL) throws {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(count: 127).write(to: file)
    }
    try write(roots.mediaReferences.appending(component: "photo.blob"))
    for size in roots.imageSizes { try write(size) }
    try write(roots.agentFiles.appending(path: "key/photo.pdf"))
    try write(roots.agentFiles.appending(path: "orphan/photo.pdf.validators"))
    for folder in roots.linkPreviews { try write(folder.appending(component: "entry.json")) }
    for file in roots.diagnostics {
      try write(file.lastPathComponent == "reports" ? file.appending(component: "index.json") : file)
    }
    try write(temporary.appending(path: "ComposerFiles/live"))
    try write(caches.appending(component: "home-snapshots.json"))
    try write(caches.appending(component: "Cache.db-wal"))
    try write(diagnostics.appending(component: "foreground"))
    try write(performance.appending(path: "active/meta.json"))
    let snapshots = CachedTranscriptSnapshots(entries: [
      .init(serverID: "s", sessionID: "old", updatedAt: Self.now, items: [.userText(id: "1", text: "Old")]),
    ])
    transcripts.schedule(snapshots)
    await transcripts.flush()
    try write(directory.root.appending(component: "orphan.json"))
    try write(legacy)
    composer.scheduleDraft("s", "closed", nil, .init(text: "Draft"))
    let before = await engine.report(titles: [:])
    let categories = Set(StorageCategory.allCases.filter(\.isClearable))
    for category in categories { #expect(before.bytes(category) > 0) }
    #expect(before.bytes(.other) == 5 * 127)
    var state = StorageFeature.State()
    state.selectedCategories = categories
    state.report = before
    let store = TestStore(initialState: state) { StorageFeature() } withDependencies: {
      $0.storage.clear = { categories, keeping in
        transcripts.schedule(snapshots)
        await engine.clear(categories, openDrafts: keeping)
      }
      $0.storage.report = { titles, keeping in
        var report = await engine.report(titles: titles, openDrafts: keeping)
        report.totalDiskBytes = nil
        report.freeDiskBytes = nil
        return report
      }
    }
    await store.send(.categoryToggled(.other))
    await store.send(.clearSelectedTapped) {
      $0.confirmation = .clearSelected(categories, bytes: before.total - before.bytes(.other))
    }
    await store.send(.confirmed) {
      $0.confirmation = nil
      $0.isClearing = true
    }
    await store.receive(.cleared) { $0.isMeasuring = true }
    let expected = StorageReport(categories: Dictionary(uniqueKeysWithValues: StorageCategory.allCases.map {
      ($0, $0 == .other ? before.bytes(.other) : 0)
    }))
    await store.receive(.reportLoaded(expected)) {
      $0.isClearing = false
      $0.isMeasuring = false
      $0.report = expected
    }
    #expect(store.state.selectedBytes == 0)
    await transcripts.flush()
    await composer.flush()
    let repeated = await engine.report(titles: [:])
    for category in categories { #expect(repeated.bytes(category) == 0) }
    #expect(repeated.bytes(.other) == before.bytes(.other))
    #expect(transcripts.load() == nil)
  }

  @Test func clearingDraftsKeepsOpenDraftsAndPendingMessagesIncludingSharedAttachments() async throws {
    let root = try Self.temporaryDirectory("drafts")
    defer { try? FileManager.default.removeItem(at: root) }
    let composer = ComposerPersistence.make(storage: .live(root), debounce: .seconds(60))
    let live = OpenCodeOutgoingAttachment(id: UUID(), data: Data([1, 2]), mime: "image/jpeg")
    let shared = OpenCodeOutgoingAttachment(id: UUID(), data: Data([3, 4]), mime: "image/jpeg")
    let discarded = OpenCodeOutgoingAttachment(id: UUID(), data: Data(count: 5_000), mime: "image/jpeg")
    let open: Set<ComposerDraftKey> = [.init(serverID: "s", sessionID: nil)]
    composer.scheduleDraft("s", nil, nil, .init(text: "Writing", attachments: [live]))
    composer.scheduleDraft("s", "closed", nil, .init(text: "Parked", attachments: [shared, discarded]))
    let pending = SessionFeature.PendingPrompt(
      messageID: "pending", text: "Sending", attachments: [shared], files: [],
      wasRunning: false, delivery: .steer, requestEpoch: 1, model: nil
    )
    composer.recordOutbox("s", "closed", nil, nil, "unused", nil, pending, false, nil)
    let before = await composer.draftUsage(open)
    #expect(before.clearable > Int64(discarded.data.count))
    #expect(before.retained > 0)
    await composer.clearDrafts(open)
    await composer.flush()
    let after = await composer.draftUsage(open)
    #expect(after.clearable == 0)
    #expect(after.retained == before.retained)
    #expect(composer.loadDraft("s", "closed") == nil)
    #expect(composer.retainedAttachmentBytes() == live.data.count + shared.data.count)
    let restored = ComposerPersistence.make(storage: .live(root))
    #expect(restored.loadDraft("s", nil)?.draft.attachments.first?.data == live.data)
    #expect(restored.loadOutbox("s", "closed").first?.pending.attachments.first?.data == shared.data)
    #expect(restored.loadDraft("s", "closed") == nil)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "ComposerAttachments/\(discarded.id.uuidString)").path))
  }

  @Test func anImageFetchStartedBeforeClearingCannotRepopulateTheCache() async throws {
    let root = try Self.temporaryDirectory("pending-image")
    defer { try? FileManager.default.removeItem(at: root) }
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer {
      started.continuation.finish()
      release.continuation.finish()
    }
    let client = MediaReferenceClient.live(directory: root, fetch: { _, _ throws(OpenCodeClientError) in
      started.continuation.yield()
      for await _ in release.stream { break }
      return .init(statusCode: 200, data: Data([1, 2, 3]))
    })
    let server = OpenCodeServer(url: "http://127.0.0.1:4096", username: "opencode", password: "")
    let hash = String(repeating: "ab", count: 32)
    let load = Task { await client.load(server, hash: hash) }
    for await _ in started.stream { break }
    await client.purgeCache()
    release.continuation.yield()
    _ = await load.value
    #expect(client.cachedData(hash) == nil)
    #expect(StorageEngine.size(of: root) == 0)
  }

  @Test func anUnreadableComposerManifestKeepsItsAttachmentsOutOfClearSelected() async throws {
    let root = try Self.temporaryDirectory("unreadable-drafts")
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = ComposerPersistenceStorage.live(root)
    let attachment = UUID()
    let bytes = Data([1, 2, 3])
    #expect(storage.writeAttachment(attachment, bytes))
    #expect(storage.writeStateData(Data("invalid".utf8)))
    let composer = ComposerPersistence.make(storage: storage)
    let usage = await composer.draftUsage([])
    #expect(usage.clearable == 0)
    #expect(usage.retained == 10)
    await composer.clearDrafts([])
    #expect(storage.readAttachment(attachment) == bytes)
    #expect(try storage.readStateData() == Data("invalid".utf8))
  }

  @Test func wholeDiskUsageSeparatesAppOtherUsedAndFreeSpace() {
    var report = StorageReport(categories: [.files: 10, .other: 5], freeDiskBytes: 400, totalDiskBytes: 1_000)
    #expect(report.diskUsage == .init(app: 15, used: 600, capacity: 1_000))
    report.freeDiskBytes = 1_100
    #expect(report.diskUsage == .init(app: 15, used: 15, capacity: 1_000))
    report.freeDiskBytes = 0
    #expect(report.diskUsage == .init(app: 15, used: 1_000, capacity: 1_000))
    report.totalDiskBytes = nil
    #expect(report.diskUsage == nil)
  }

  @Test func changingALimitAppliesItAndMeasuresAgain() async {
    let enforced = LockIsolated(0)
    let store = TestStore(initialState: StorageFeature.State()) { StorageFeature() } withDependencies: {
      $0.storage.enforce = { enforced.withValue { $0 += 1 } }
      $0.storage.report = { _, _ in StorageReport() }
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
