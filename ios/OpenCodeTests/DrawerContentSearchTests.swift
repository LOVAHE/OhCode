import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct DrawerContentSearchTests {
  let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")

  func session(_ id: String, _ title: String? = nil, updated: TimeInterval) -> OpenCodeSession {
    OpenCodeSession(
      id: id, title: title ?? id, projectID: "p", directory: "/project",
      updatedAt: Date(timeIntervalSince1970: updated), idleMilliseconds: 1_000, viewedMilliseconds: 1_000
    )
  }

  func reply(_ id: String, _ text: String) -> OpenCodeTranscriptItem {
    .assistantMarkdown(id: id, blocks: [OpenCodeMarkdownBlock(id: 0, kind: .paragraph(AttributedString(text)))])
  }

  func source(_ session: OpenCodeSession, _ items: [OpenCodeTranscriptItem], deleted: Bool = false) -> SessionContentSource {
    SessionContentSource(session: session, deletedOnServer: deleted, token: .init(), items: items)
  }

  func search(_ text: String, _ sources: [SessionContentSource]) -> [SessionContentHit] {
    SessionContentMatcher.search(SessionContentQuery(serverID: server.persistenceID, text: text, sources: sources))
  }

  func highlighted(_ snippet: SessionContentSnippet?) -> String? {
    guard let snippet else { return nil }
    let utf16 = Array(snippet.text.utf16)
    return String(decoding: utf16[snippet.highlight], as: UTF16.self)
  }

  // MARK: Matching

  @Test func chineseAndJapaneseMatchAsSubstringsWithoutWordBreaks() {
    let chat = session("a", "Plans", updated: 1)
    let hits = search("数据库", [source(chat, [.userText(id: "u1", text: "我们需要迁移数据库的表结构")])])
    #expect(hits.map(\.session.id) == ["a"])
    #expect(highlighted(hits.first?.snippet) == "数据库")
    #expect(hits.first?.snippet?.role == .user)

    let japanese = source(chat, [reply("r1", "がっこうの設定を変更しました")])
    #expect(search("設定", [japanese]).count == 1)
    #expect(search("かっこう", [japanese]).isEmpty, "kana keep their voicing marks")
  }

  @Test func matchingIgnoresCaseDiacriticsWidthAndLineBreaks() {
    let chat = session("a", updated: 1)
    let sources = [source(chat, [reply("r1", "The Café menu\nlists ＡＢＣ items")])]
    #expect(highlighted(search("cafe", sources).first?.snippet) == "Café")
    #expect(highlighted(search("CAFÉ MENU", sources).first?.snippet) == "Café menu")
    #expect(highlighted(search("menu lists", sources).first?.snippet) == "menu lists")
    #expect(highlighted(search("abc", sources).first?.snippet) == "ＡＢＣ")
    #expect(search("tea", sources).isEmpty)
  }

  @Test func onlyWhatThePersonAndTheAgentWroteIsSearched() {
    let chat = session("a", "Untitled", updated: 1)
    let call = OpenCodeToolCall(
      callID: "c1", name: "bash", status: .completed,
      input: .object(["command": .string("echo secret-token")]), output: ["secret-token in output"], error: nil,
      metadata: [:]
    )
    let items: [OpenCodeTranscriptItem] = [
      .tool(id: "t1", call: call),
      .info(id: "info-1", text: "secret-token"),
      .notice(id: "n1", text: "secret-token"),
    ]
    #expect(search("secret-token", [source(chat, items)]).isEmpty)
  }

  @Test func manyHitsCountAndTheNewestMessageGivesTheSnippet() throws {
    let chat = session("a", updated: 1)
    let items: [OpenCodeTranscriptItem] = [
      .userText(id: "u1", text: "deploy deploy"),
      reply("r1", "Done. The deploy finished."),
      .userText(id: "u2", text: "thanks"),
    ]
    let hit = try #require(search("Deploy", [source(chat, items)]).first)
    #expect(hit.matchCount == 3)
    #expect(hit.snippet?.itemID == "r1")
    #expect(hit.snippet?.role == .assistant)
    #expect(highlighted(hit.snippet) == "deploy")
  }

  @Test func aLongMessageSnippetStartsNearTheMatch() throws {
    let chat = session("a", updated: 1)
    let text = String(repeating: "lorem ipsum ", count: 40) + "needle" + String(repeating: " dolor", count: 40)
    let snippet = try #require(search("needle", [source(chat, [reply("r1", text)])]).first?.snippet)
    #expect(snippet.text.hasPrefix("…"))
    #expect(snippet.highlight.lowerBound <= SessionContentMatcher.snippetLead + 1)
    #expect(highlighted(snippet) == "needle")
    #expect(snippet.text.count <= SessionContentMatcher.snippetLength + 1)
  }

  @Test func hitsAreNewestFirst() {
    let old = session("old", updated: 1)
    let new = session("new", updated: 9)
    let hits = search("hello", [source(old, [.userText(id: "u1", text: "hello")]), source(new, [.userText(id: "u2", text: "Hello")])])
    #expect(hits.map(\.session.id) == ["new", "old"])
  }

  @Test func aDeletedSessionMatchesByItsTitleToo() {
    let gone = session("gone", "Release checklist", updated: 1)
    let listed = session("here", "Release notes", updated: 2)
    let hits = search("release", [
      source(gone, [.userText(id: "u1", text: "unrelated")], deleted: true),
      source(listed, [.userText(id: "u2", text: "unrelated")]),
    ])
    #expect(hits.map(\.session.id) == ["gone"])
    #expect(hits.first?.titleMatches == true)
    #expect(hits.first?.deletedOnServer == true)
    #expect(hits.first?.snippet == nil)
  }

  @Test func theIndexReadsAgainOnlyWhatChanged() async {
    let client = SessionContentSearchClient.live()
    let chat = session("a", updated: 1)
    let token = CachedTranscriptSnapshots.EncodingToken()
    let first = SessionContentSource(session: chat, deletedOnServer: false, token: token, items: [.userText(id: "u1", text: "alpha")])
    let query = { (text: String, sources: [SessionContentSource]) in
      SessionContentQuery(serverID: "s", text: text, sources: sources)
    }
    #expect(await client.search(query("alpha", [first])).count == 1)
    var stale = first
    stale.items = [.userText(id: "u1", text: "beta")]
    #expect(await client.search(query("alpha", [stale])).count == 1, "the same token reuses its index")
    let changed = SessionContentSource(session: chat, deletedOnServer: false, token: .init(), items: [.userText(id: "u1", text: "beta")])
    #expect(await client.search(query("alpha", [changed])).isEmpty)
    #expect(await client.search(query("beta", [changed])).count == 1)
  }

  // MARK: Drawer

  @Test func titleMatchesListBeforeMessageMatches() {
    let titled = session("t", "Alpha plan", updated: 1)
    let content = session("c", "Groceries", updated: 9)
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [titled, content], activeSessionIDs: []))
    state.search = "alpha"
    let snippet = SessionContentSnippet(itemID: "u1", role: .user, text: "buy alpha milk", highlight: 4..<9)
    state.sessionPages.content = SessionContentResults(query: "alpha", hits: [
      SessionContentHit(session: content, snippet: snippet, matchCount: 1),
      SessionContentHit(session: titled, titleMatches: true, snippet: snippet, matchCount: 2),
    ])
    let results = state.drawerResults
    #expect(results.recents.map(\.id) == ["t", "c"])
    #expect(Array(results.contentHits.keys) == ["c"], "a title match shows once, as a title match")
  }

  @Test func earlierHitsShowOnlyWhileTheyStillMatch() {
    let one = session("one", "One", updated: 1)
    let two = session("two", "Two", updated: 2)
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [one, two], activeSessionIDs: []))
    state.sessionPages.content = SessionContentResults(query: "al", hits: [
      SessionContentHit(session: one, snippet: .init(itemID: "u1", role: .user, text: "alpha", highlight: 0..<2), matchCount: 1),
      SessionContentHit(session: two, snippet: .init(itemID: "u2", role: .user, text: "also", highlight: 0..<2), matchCount: 1),
    ])
    state.search = "alp"
    #expect(state.contentSearchResults.map(\.session.id) == ["one"])
  }

  @Test func searchFindsCachedMessagesIncludingSessionsDeletedOnTheServer() async {
    let listed = session("listed", "Groceries", updated: 5)
    let gone = session("gone", "Schema talk", updated: 3)
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [listed], activeSessionIDs: []))
    var listedEntry = CachedTranscriptSnapshots.Entry(
      serverID: server.persistenceID, sessionID: listed.id, updatedAt: listed.updatedAt,
      items: [.userText(id: "u1", text: "数据库 backups too")]
    )
    listedEntry.session = listed
    var goneEntry = CachedTranscriptSnapshots.Entry(
      serverID: server.persistenceID, sessionID: gone.id, updatedAt: gone.updatedAt,
      items: [reply("r1", "We picked the 数据库 schema")]
    )
    goneEntry.session = gone
    goneEntry.deletedOnServerAt = Date(timeIntervalSince1970: 4)
    state.$cachedTranscriptSnapshots.withLock { $0.entries = [listedEntry, goneEntry] }
    defer { state.$cachedTranscriptSnapshots.withLock { $0.entries = [] } }
    let clock = TestClock()
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
    }

    await store.send(.binding(BindingAction<HomeFeature.State>.allCasePaths.search.embed("数据库"))) {
      $0.search = "数据库"
      $0.sessionPages.content = SessionContentResults(query: "数据库", stamp: $0.contentSearchStamp())
    }
    await clock.advance(by: HomeFeature.sessionSearchDebounce)
    await store.receive(\.sessionPages.contentSearchLoaded) {
      $0.sessionPages.content?.hits = [
        SessionContentHit(
          session: listed, snippet: .init(itemID: "u1", role: .user, text: "数据库 backups too", highlight: 0..<3), matchCount: 1
        ),
        SessionContentHit(
          session: gone, deletedOnServer: true,
          snippet: .init(itemID: "r1", role: .assistant, text: "We picked the 数据库 schema", highlight: 14..<17), matchCount: 1
        ),
      ]
    }
    let results = store.state.drawerResults
    #expect(results.recents.map(\.id) == ["listed", "gone"])
    #expect(results.contentHits["gone"]?.deletedOnServer == true)
    #expect(results.contentHits["listed"]?.deletedOnServer == false)

    // A session the server deleted never joins the list or opens.
    await store.send(.sessionTapped(gone.id))
    #expect(!store.state.sessions.contains { $0.id == gone.id })

    await store.send(.binding(BindingAction<HomeFeature.State>.allCasePaths.search.embed(""))) {
      $0.search = ""
      $0.sessionPages.content = nil
    }
  }

  @Test func withoutACachedTranscriptSearchStaysOnTitles() async {
    let store = TestStore(initialState: HomeFeature.State(
      server: server, snapshot: .init(projects: [], sessions: [session("a", "Alpha", updated: 1)], activeSessionIDs: [])
    )) { HomeFeature() }
    await store.send(.binding(BindingAction<HomeFeature.State>.allCasePaths.search.embed("Alpha"))) { $0.search = "Alpha" }
    #expect(store.state.recentSessions.map(\.id) == ["a"])
    #expect(store.state.sessionPages.content == nil)
  }
}
