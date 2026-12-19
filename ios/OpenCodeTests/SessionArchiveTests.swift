import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

/// The Archived page (Android parity): the server's archived sessions
/// behind the drawer's Archived row, searched and paged on the server, with
/// Unarchive and Delete.
@MainActor
struct ArchivedSessionsTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let pageSize = SessionArchiveFeature.archivedPageSize

  private func session(_ id: String, _ title: String? = nil, updated: TimeInterval, archived: Int64? = nil) -> OpenCodeSession {
    OpenCodeSession(
      id: id, title: title ?? id, projectID: "p", directory: "/project",
      updatedAt: Date(timeIntervalSince1970: updated),
      idleMilliseconds: 2_000, viewedMilliseconds: 2_000,
      archivedMilliseconds: archived
    )
  }

  private func shelved(_ id: String, _ title: String? = nil, updated: TimeInterval) -> OpenCodeSession {
    session(id, title, updated: updated, archived: Int64(updated * 1_000))
  }

  /// Two sessions in the drawer; `archived` already read when given.
  private func state(archived: [OpenCodeSession]? = nil, next: String? = nil, shown: Bool = false) -> HomeFeature.State {
    var state = HomeFeature.State(
      server: server,
      snapshot: .init(
        projects: [OpenCodeProject(id: "p", name: "opencode", directory: "/project")],
        sessions: [session("live", updated: 500), session("older", updated: 100)],
        activeSessionIDs: []
      )
    )
    state.archiveStatus.archived.sessions = archived
    state.archiveStatus.archived.page.next = next
    state.archiveStatus.archived.isShown = shown
    return state
  }

  // MARK: The row and the list

  @Test func theRowShowsOnceTheServersArchivedSessionsAreRead() async {
    let alpha = shelved("alpha", updated: 300)
    let beta = shelved("beta", updated: 200)
    // Restored on desktop since the server listed it: it's in the drawer, not on the page.
    let restored = shelved("live", updated: 150)
    let requests = LockIsolated<[OpenCodeSessionPageRequest]>([])
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.openCodeClient.archivedSessionPage = { _, request, limit in
        requests.withValue { $0.append(request) }
        #expect(limit == 50)
        return OpenCodeSessionPage(sessions: [alpha, beta, restored], next: "c1")
      }
    }
    #expect(!store.state.hasArchivedSessions, "no row before the server says")
    await store.send(.archive(.archived(.listRequested))) {
      $0.archiveStatus.archived.page.isLoading = true
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page = SessionPageCursor(next: "c1")
      $0.archiveStatus.archived.sessions = [alpha, beta, restored]
    }
    #expect(requests.value == [.search("")])
    #expect(store.state.hasArchivedSessions)
    #expect(store.state.archivedSessionRows().map(\.id) == ["alpha", "beta"])
    #expect(store.state.archivedSessionRows().allSatisfy { $0.project == "opencode" })
    #expect(store.state.archivedFooter == .loading)
    // Archived sessions stay out of the drawer and Catch Up.
    #expect(store.state.recentSessions.map(\.id) == ["live", "older"])
  }

  @Test func aFailedFirstReadIsNeverAnEmptyListAndTheOpenPageOffersTryAgain() async {
    let alpha = shelved("alpha", updated: 300)
    let fails = LockIsolated(true)
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.haptics.play = { _ in }
      $0.openCodeClient.archivedSessionPage = { _, _, _ throws(OpenCodeClientError) in
        if fails.value { throw OpenCodeClientError(message: "Offline") }
        return OpenCodeSessionPage(sessions: [alpha], next: nil)
      }
    }
    await store.send(.archive(.archived(.listRequested))) {
      $0.archiveStatus.archived.page.isLoading = true
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page = SessionPageCursor(failed: true)
    }
    #expect(store.state.archiveStatus.archived.sessions == nil)
    #expect(!store.state.hasArchivedSessions)

    // The page opened again reads again; a second failure waits for Try Again.
    await store.send(.archive(.archived(.pageShown(true)))) {
      $0.archiveStatus.archived.isShown = true
      $0.archiveStatus.archived.page.isLoading = true
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page.isLoading = false
    }
    #expect(store.state.archivedFooter == .failed)
    fails.setValue(false)
    await store.send(.archive(.archived(.retryTapped))) {
      $0.archiveStatus.archived.page = SessionPageCursor(isLoading: true)
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page = SessionPageCursor()
      $0.archiveStatus.archived.sessions = [alpha]
    }
    #expect(store.state.archivedSessionRows().map(\.id) == ["alpha"])
    #expect(store.state.archivedFooter == nil)
  }

  @Test func aFailedRefreshKeepsWhatWasRead() async {
    let alpha = shelved("alpha", updated: 300)
    let store = TestStore(initialState: state(archived: [alpha])) { HomeFeature() } withDependencies: {
      $0.openCodeClient.archivedSessionPage = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    await store.send(.archive(.archived(.listRequested))) {
      $0.archiveStatus.archived.page.isLoading = true
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page.isLoading = false
    }
    #expect(store.state.archivedSessionRows().map(\.id) == ["alpha"])
  }

  @Test func openingPageRefreshesStaleCacheWithoutWipingRowsAndSkipsDuplicateInFlightLoads() async {
    let alpha = shelved("alpha", updated: 300)
    let newer = shelved("newer", updated: 400)
    let gate = AsyncStream<Void>.makeStream()
    let requests = LockIsolated(0)
    let store = TestStore(initialState: state(archived: [alpha])) { HomeFeature() } withDependencies: {
      $0.openCodeClient.archivedSessionPage = { _, _, _ in
        requests.withValue { $0 += 1 }
        for await _ in gate.stream { break }
        return OpenCodeSessionPage(sessions: [newer, alpha], next: nil)
      }
    }
    await store.send(.archive(.archived(.pageShown(true)))) {
      $0.archiveStatus.archived.isShown = true
      $0.archiveStatus.archived.page.isLoading = true
    }
    // Existing rows stay visible during reload.
    #expect(store.state.archivedSessionRows().map(\.id) == ["alpha"])
    // In-flight load isn't duplicated by listRequested.
    await store.send(.archive(.archived(.listRequested)))
    gate.continuation.yield()
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page.isLoading = false
      $0.archiveStatus.archived.sessions = [newer, alpha]
    }
    #expect(requests.value == 1)
    #expect(store.state.archivedSessionRows().map(\.id) == ["newer", "alpha"])
  }

  @Test func theOpenPageKeepsItsListAndReadsOlderPagesUntilTheEnd() async {
    let alpha = shelved("alpha", updated: 300)
    let beta = shelved("beta", updated: 200)
    let gamma = shelved("gamma", updated: 100)
    let fails = LockIsolated(true)
    let requests = LockIsolated<[OpenCodeSessionPageRequest]>([])
    let store = TestStore(initialState: state(archived: [alpha], next: "c1")) { HomeFeature() } withDependencies: {
      $0.haptics.play = { _ in }
      $0.openCodeClient.archivedSessionPage = { _, request, _ throws(OpenCodeClientError) in
        requests.withValue { $0.append(request) }
        if fails.value { throw OpenCodeClientError(message: "Offline") }
        return request == .after(cursor: "c1")
          ? OpenCodeSessionPage(sessions: [alpha, beta], next: "c2")
          : OpenCodeSessionPage(sessions: [gamma], next: nil)
      }
    }
    // Opening keeps what was read on screen while refreshing page 1; a failure leaves existing rows intact.
    await store.send(.archive(.archived(.pageShown(true)))) {
      $0.archiveStatus.archived.isShown = true
      $0.archiveStatus.archived.page.isLoading = true
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page.isLoading = false
    }
    // The drawer showing again doesn't reread under the open page.
    await store.send(.archive(.archived(.listRequested)))
    #expect(store.state.archivedSessionRows().map(\.id) == ["alpha"])
    #expect(store.state.archivedFooter == .loading)

    await store.send(.archive(.archived(.loadMoreRequested))) {
      $0.archiveStatus.archived.page.isLoading = true
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page = SessionPageCursor(next: "c1", failed: true)
    }
    #expect(store.state.archivedSessionRows().map(\.id) == ["alpha"], "a failed page keeps the list")
    #expect(store.state.archivedFooter == .failed)
    // The footer showing again doesn't retry on its own.
    await store.send(.archive(.archived(.loadMoreRequested)))

    fails.setValue(false)
    await store.send(.archive(.archived(.retryTapped))) {
      $0.archiveStatus.archived.page = SessionPageCursor(next: "c1", isLoading: true)
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page = SessionPageCursor(next: "c2")
      $0.archiveStatus.archived.sessions = [alpha, beta]
    }
    await store.send(.archive(.archived(.loadMoreRequested))) {
      $0.archiveStatus.archived.page.isLoading = true
    }
    await store.receive(\.archive.archived.listLoaded) {
      $0.archiveStatus.archived.page = SessionPageCursor()
      $0.archiveStatus.archived.sessions = [alpha, beta, gamma]
    }
    #expect(store.state.archivedFooter == nil)
    #expect(store.state.archivedSessionRows().map(\.id) == ["alpha", "beta", "gamma"])
    await store.send(.archive(.archived(.loadMoreRequested)))
    #expect(requests.value == [.search(""), .after(cursor: "c1"), .after(cursor: "c1"), .after(cursor: "c2")])

    // Back to the drawer: the next visit reads the first page again.
    await store.send(.archive(.archived(.pageShown(false)))) {
      $0.archiveStatus.archived.isShown = false
    }
  }

  // MARK: Search

  @Test func searchAsksTheServerAfterAPauseAndCancelsWhatTypingReplaced() async {
    let clock = TestClock()
    let listed = shelved("listed", "Retry budget", updated: 300)
    let other = shelved("other", "Widget timeline", updated: 250)
    let found = shelved("found", "Retry the pairing", updated: 20)
    let requests = LockIsolated<[OpenCodeSessionPageRequest]>([])
    let store = TestStore(initialState: state(archived: [listed, other], next: "c1", shown: true)) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.openCodeClient.archivedSessionPage = { _, request, _ in
        requests.withValue { $0.append(request) }
        return OpenCodeSessionPage(sessions: [listed, found], next: nil)
      }
    }
    await store.send(.archive(.archived(.searchChanged("Re")))) {
      $0.archiveStatus.archived.query = "Re"
      $0.archiveStatus.archived.search = SessionSearch(query: "Re", page: SessionPageCursor(isLoading: true))
    }
    await clock.advance(by: .milliseconds(100))
    await store.send(.archive(.archived(.searchChanged("Retry ")))) {
      $0.archiveStatus.archived.query = "Retry "
      $0.archiveStatus.archived.search = SessionSearch(query: "Retry", page: SessionPageCursor(isLoading: true))
    }
    // What's loaded answers at once.
    #expect(store.state.archivedSessionRows().map(\.id) == ["listed"])
    #expect(store.state.archivedFooter == .loading)
    await clock.advance(by: HomeFeature.sessionSearchDebounce)
    await store.receive(\.archive.archived.searchLoaded) {
      $0.archiveStatus.archived.search = SessionSearch(query: "Retry", results: [listed, found])
    }
    #expect(requests.value == [.search("Retry")], "the replaced query never reached the server")
    #expect(store.state.archivedSessionRows().map(\.id) == ["listed", "found"])
    #expect(store.state.archivedFooter == nil)

    await store.send(.archive(.archived(.searchChanged("")))) {
      $0.archiveStatus.archived.query = ""
      $0.archiveStatus.archived.search = nil
    }
    #expect(store.state.archivedSessionRows().map(\.id) == ["listed", "other"])
  }

  @Test func searchingTheWholeListStaysLocal() async {
    let store = TestStore(initialState: state(archived: [shelved("a", "Alpha", updated: 2), shelved("b", "Beta", updated: 1)], shown: true)) {
      HomeFeature()
    }
    await store.send(.archive(.archived(.searchChanged("alp")))) {
      $0.archiveStatus.archived.query = "alp"
    }
    #expect(store.state.archivedSessionRows().map(\.id) == ["a"])
    #expect(store.state.archivedFooter == nil)
  }

  @Test func aFailedSearchKeepsWhatItShowsAndOffersTryAgain() async {
    let clock = TestClock()
    let found = shelved("found", "Retry", updated: 20)
    let fails = LockIsolated(true)
    let store = TestStore(initialState: state(archived: [], next: "c1", shown: true)) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.haptics.play = { _ in }
      $0.openCodeClient.archivedSessionPage = { _, _, _ throws(OpenCodeClientError) in
        if fails.value { throw OpenCodeClientError(message: "Offline") }
        return OpenCodeSessionPage(sessions: [found], next: nil)
      }
    }
    await store.send(.archive(.archived(.searchChanged("Retry")))) {
      $0.archiveStatus.archived.query = "Retry"
      $0.archiveStatus.archived.search = SessionSearch(query: "Retry", page: SessionPageCursor(isLoading: true))
    }
    await clock.advance(by: HomeFeature.sessionSearchDebounce)
    await store.receive(\.archive.archived.searchLoaded) {
      $0.archiveStatus.archived.search?.page = SessionPageCursor(failed: true)
    }
    #expect(store.state.archivedSessionRows().isEmpty)
    fails.setValue(false)
    await store.send(.archive(.archived(.retryTapped))) {
      $0.archiveStatus.archived.search?.page = SessionPageCursor(isLoading: true)
    }
    await store.receive(\.archive.archived.searchLoaded) {
      $0.archiveStatus.archived.search = SessionSearch(query: "Retry", results: [found])
    }
    #expect(store.state.archivedSessionRows().map(\.id) == ["found"])
  }

  @Test func closingThePageEndsItsSearch() async {
    let clock = TestClock()
    let store = TestStore(initialState: state(archived: [], next: "c1", shown: true)) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.openCodeClient.archivedSessionPage = { _, _, _ in
        Issue.record("the closed page's search never reaches the server")
        return OpenCodeSessionPage(sessions: [], next: nil)
      }
    }
    await store.send(.archive(.archived(.searchChanged("Retry")))) {
      $0.archiveStatus.archived.query = "Retry"
      $0.archiveStatus.archived.search = SessionSearch(query: "Retry", page: SessionPageCursor(isLoading: true))
    }
    await store.send(.archive(.archived(.pageShown(false)))) {
      $0.archiveStatus.archived.isShown = false
      $0.archiveStatus.archived.query = ""
      $0.archiveStatus.archived.search = nil
    }
    await clock.advance(by: .seconds(1))
  }

  // MARK: Unarchive

  @Test func unarchiveReturnsTheSessionToTheDrawerAtOnce() async {
    let shelf = shelved("shelf", "Old pairing flow", updated: 50)
    let other = shelved("other", updated: 40)
    let unarchived = LockIsolated<[String]>([])
    let haptics = LockIsolated<[Haptic]>([])
    let gate = AsyncStream<Void>.makeStream()
    let store = TestStore(initialState: state(archived: [shelf, other], shown: true)) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.haptics.play = { haptic in haptics.withValue { $0.append(haptic) } }
      $0.openCodeClient.unarchiveSession = { _, id in
        unarchived.withValue { $0.append(id) }
        for await _ in gate.stream { break }
      }
    }
    await store.send(.archive(.archived(.unarchiveSwiped(sessionID: "shelf")))) {
      $0.archiveStatus.archived.unarchivingIDs = ["shelf"]
    }
    // Off the page while the request is in flight; a second swipe does nothing.
    #expect(store.state.archivedSessionRows().map(\.id) == ["other"])
    await store.send(.archive(.archived(.unarchiveSwiped(sessionID: "shelf"))))
    gate.continuation.yield()
    var restored = shelf
    restored.archivedMilliseconds = nil
    restored.updatedAt = Date(timeIntervalSince1970: 1_000)
    await store.receive(\.archive.archived.unarchiveResponse) {
      $0.sessions.append(restored)
      $0.sessionPages.adoptedIDs = ["shelf"]
      $0.archiveStatus.archived.unarchivingIDs = []
      $0.archiveStatus.archived.sessions = [other]
    }
    #expect(unarchived.value == ["shelf"])
    #expect(haptics.value == [.tap])
    // Back in the drawer, first, as the server's `time.updated` has it.
    #expect(store.state.recentSessions.map(\.id) == ["shelf", "live", "older"])
    #expect(store.state.hasArchivedSessions)
    #expect(store.state.catchUpSessions.isEmpty, "a read session comes back read")
  }

  @Test func unarchivingASessionHomeAlreadyListsClearsItsArchive() async {
    // Archived from this phone: still in Home's list, stamped.
    var initial = state(shown: true)
    initial.sessions[1].archivedMilliseconds = 900_000
    initial.archiveStatus.archived.sessions = [initial.sessions[1]]
    let store = TestStore(initialState: initial) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.haptics.play = { _ in }
      $0.openCodeClient.unarchiveSession = { _, _ in }
    }
    #expect(store.state.recentSessions.map(\.id) == ["live"])
    await store.send(.archive(.archived(.unarchiveSwiped(sessionID: "older")))) {
      $0.archiveStatus.archived.unarchivingIDs = ["older"]
    }
    await store.receive(\.archive.archived.unarchiveResponse) {
      $0.sessions[1].archivedMilliseconds = nil
      $0.sessions[1].updatedAt = Date(timeIntervalSince1970: 1_000)
      $0.archiveStatus.archived.unarchivingIDs = []
      $0.archiveStatus.archived.sessions = []
    }
    #expect(store.state.recentSessions.map(\.id) == ["older", "live"])
    #expect(!store.state.hasArchivedSessions, "the row leaves with the last one")
  }

  @Test func aFailedUnarchiveKeepsItArchivedWithAnError() async {
    let clock = TestClock()
    let shelf = shelved("shelf", "Old pairing flow", updated: 50)
    let haptics = LockIsolated<[Haptic]>([])
    let store = TestStore(initialState: state(archived: [shelf], shown: true)) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.haptics.play = { haptic in haptics.withValue { $0.append(haptic) } }
      $0.openCodeClient.unarchiveSession = { _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    await store.send(.archive(.archived(.unarchiveSwiped(sessionID: "shelf")))) {
      $0.archiveStatus.archived.unarchivingIDs = ["shelf"]
    }
    await store.receive(\.archive.archived.unarchiveResponse) {
      $0.archiveStatus.archived.unarchivingIDs = []
      $0.archiveStatus.archiveError = "Couldn’t unarchive “Old pairing flow”. Offline"
    }
    #expect(haptics.value == [.tap, .error])
    #expect(store.state.archivedSessionRows().map(\.id) == ["shelf"])
    #expect(store.state.recentSessions.map(\.id) == ["live", "older"])
    await clock.advance(by: .seconds(3))
    await store.receive(\.archive.archiveErrorCleared) {
      $0.archiveStatus.archiveError = nil
    }
  }

  // MARK: Open and Delete

  @Test func openingAnArchivedSessionListsItWithoutShowingItInTheDrawer() async {
    let shelf = shelved("shelf", updated: 50)
    let store = TestStore(initialState: state(archived: [shelf], shown: true)) { HomeFeature() }
    await store.send(.archive(.archived(.rowTapped(sessionID: "shelf")))) {
      $0.sessions.append(shelf)
      $0.sessionPages.adoptedIDs = ["shelf"]
    }
    // Listed for the open (`sessionTapped` finds it), still archived everywhere else.
    #expect(store.state.recentSessions.map(\.id) == ["live", "older"])
    #expect(store.state.archivedSessionRows().map(\.id) == ["shelf"])
    #expect(store.state.catchUpSessions.isEmpty)
    // Tapping it again lists nothing more.
    await store.send(.archive(.archived(.rowTapped(sessionID: "shelf"))))
  }

  @Test func deletingFromTheArchivedPageAsksFirstThenLeavesIt() async {
    let shelf = shelved("shelf", "Old pairing flow", updated: 50)
    let deleted = LockIsolated<[String]>([])
    let store = TestStore(initialState: state(archived: [shelf], shown: true)) { HomeFeature() } withDependencies: {
      $0.haptics.play = { _ in }
      $0.openCodeClient.deleteSession = { _, id in deleted.withValue { $0.append(id) } }
    }
    await store.send(.archive(.archived(.deleteSwiped(sessionID: "shelf")))) {
      $0.sessions.append(shelf)
      $0.sessionPages.adoptedIDs = ["shelf"]
      $0.pendingDeletion = shelf
    }
    await store.send(.deleteSessionConfirmed) {
      $0.pendingDeletion = nil
      $0.sessions.removeLast()
      $0.recentlyDeletedIDs = ["shelf"]
      $0.persistSnapshot(at: Date(timeIntervalSince1970: 0))
    }
    #expect(store.state.archivedSessionRows().isEmpty, "gone from the page at once")
    await store.receive(\.deleteSessionResponse) {
      $0.sessionPages.adoptedIDs = []
      $0.archiveStatus.archived.sessions = []
      $0.persistSnapshot(at: Date(timeIntervalSince1970: 0))
    }
    #expect(deleted.value == ["shelf"])
    #expect(!store.state.hasArchivedSessions)
  }

  // MARK: Events while the page is open

  @Test func eventsFromOtherClientsKeepThePageCurrent() async {
    let alpha = shelved("alpha", updated: 300)
    let beta = shelved("beta", updated: 200)
    let store = TestStore(initialState: state(archived: [alpha, beta], shown: true)) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.homeSnapshot = { _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    // Archived on desktop: first on the page.
    await store.send(.serverEvent(.sessionArchiveChanged(sessionID: "older", isArchived: true)))
    #expect(store.state.archivedSessionRows().map(\.id) == ["older", "alpha", "beta"])
    #expect(store.state.recentSessions.map(\.id) == ["live"])
    // Unarchived on desktop: off the page.
    await store.send(.serverEvent(.sessionArchiveChanged(sessionID: "alpha", isArchived: false)))
    #expect(store.state.archivedSessionRows().map(\.id) == ["older", "beta"])
    // Deleted on desktop: gone.
    await store.send(.serverEvent(.sessionDeleted(sessionID: "beta")))
    #expect(store.state.archivedSessionRows().map(\.id) == ["older"])
    #expect(store.state.archiveStatus.archived.sessions?.map(\.id) == ["older"])
    await store.skipInFlightEffects()
  }

  @Test func aPageReadInFlightDoesNotBringBackWhatLeftMeanwhile() async {
    let alpha = shelved("alpha", updated: 300)
    let beta = shelved("beta", updated: 200)
    var initial = state(archived: [alpha, beta], next: "c1", shown: true)
    initial.archiveStatus.archived.page.isLoading = true
    let store = TestStore(initialState: initial) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.homeSnapshot = { _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.serverEvent(.sessionArchiveChanged(sessionID: "alpha", isArchived: false)))
    #expect(store.state.archiveStatus.archived.goneIDs == ["alpha"])
    let stale = OpenCodeSessionPage(sessions: [alpha, beta, shelved("gamma", updated: 100)], next: nil)
    await store.send(.archive(.archived(.listLoaded(appending: true, .success(stale)))))
    #expect(store.state.archiveStatus.archived.sessions?.map(\.id) == ["beta", "gamma"])
    #expect(store.state.archiveStatus.archived.goneIDs.isEmpty)
    await store.skipInFlightEffects()
  }

  @Test func archivingFromTheDrawerListsItFirstOnTheArchivedPage() async {
    let alpha = shelved("alpha", updated: 300)
    let store = TestStore(initialState: state(archived: [alpha])) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.haptics.play = { _ in }
      $0.openCodeClient.archiveSession = { _, _ in }
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    await store.send(.archive(.archiveTapped(sessionID: "older", title: "older"))) {
      $0.archiveStatus.archivedIDs = ["older"]
    }
    var stamped = store.state.sessions[1]
    stamped.archivedMilliseconds = 1_000_000
    await store.receive(\.archive.archiveResponse) {
      $0.archiveStatus.archivedIDs = []
      $0.sessions[1] = stamped
      $0.archiveStatus.archived.sessions = [stamped, alpha]
      $0.locallyViewedMilliseconds["older"] = 2_000
      $0.$sessionReadDates.withLock { $0["\(server.persistenceID)|older"] = Date(timeIntervalSince1970: 100) }
      $0.setSeenWatermark(SessionSeenWatermark(itemID: nil, viewedMilliseconds: 2_000), for: "older")
    }
    #expect(store.state.archivedSessionRows().map(\.id) == ["older", "alpha"])
    await store.finish()
  }
}

/// Archive from a drawer row: hidden at once, patched on the server, and
/// back with an error when the server refuses.
@MainActor
struct SessionArchiveTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")

  private func session(_ id: String, updated: TimeInterval, unread: Bool = false, archived: Int64? = nil) -> OpenCodeSession {
    OpenCodeSession(
      id: id, title: id, projectID: "p", directory: "/project",
      updatedAt: Date(timeIntervalSince1970: updated),
      idleMilliseconds: 2_000, viewedMilliseconds: unread ? 1_000 : 2_000,
      archivedMilliseconds: archived
    )
  }

  private func reply(_ text: String) -> OpenCodeTranscriptItem {
    .assistantMarkdown(id: "reply", blocks: [
      OpenCodeMarkdownBlock(id: 0, kind: .code(.init(source: "x", language: nil))),
      OpenCodeMarkdownBlock(id: 1, kind: .paragraph(AttributedString(text))),
    ])
  }

  private func state() -> HomeFeature.State {
    let sessions = [
      session("read_old", updated: 100),
      session("unread_new", updated: 400, unread: true),
      session("waiting", updated: 50),
      session("working", updated: 300),
      session("newest_read", updated: 500),
      session("archived", updated: 600, unread: true, archived: 1_789_440_124_000),
      session("unread_old", updated: 200, unread: true),
    ]
    var state = HomeFeature.State(
      server: server,
      snapshot: .init(
        projects: [OpenCodeProject(id: "p", name: "opencode", directory: "/project")],
        sessions: sessions,
        activeSessionIDs: ["working"]
      )
    )
    state.attentionSessionIDs = ["waiting"]
    for session in sessions { state.transcriptCache[session.id] = [] }
    state.transcriptCache["newest_read"] = [.userText(id: "ask", text: "Fix it"), reply("Fixed the   login\nflow.")]
    return state
  }

  @Test func archiveHidesTheSessionAndPatchesTheServer() async {
    let archived = LockIsolated<[String]>([])
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.openCodeClient.archiveSession = { _, id in archived.withValue { $0.append(id) } }
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    let index = store.state.sessions.firstIndex { $0.id == "newest_read" }!
    await store.send(.archive(.archiveTapped(sessionID: "newest_read", title: "newest_read"))) {
      $0.archiveStatus.archivedIDs = ["newest_read"]
    }
    #expect(!store.state.recentSessions.map(\.id).contains("newest_read"))
    await store.receive(\.archive.archiveResponse) {
      $0.archiveStatus.archivedIDs = []
      $0.sessions[index].archivedMilliseconds = 1_000_000
      $0.locallyViewedMilliseconds["newest_read"] = 2_000
      $0.$sessionReadDates.withLock { $0["\(server.persistenceID)|newest_read"] = Date(timeIntervalSince1970: 500) }
      $0.setSeenWatermark(SessionSeenWatermark(itemID: "reply", viewedMilliseconds: 2_000), for: "newest_read")
    }
    #expect(archived.value == ["newest_read"])
    #expect(store.state.recentSessions.map(\.id) == ["unread_new", "working", "unread_old", "read_old", "waiting"])
    await store.finish()
  }

  @Test func archivingAnUnreadSessionTakesItOutOfCatchUp() async {
    let gate = AsyncStream<Void>.makeStream()
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.openCodeClient.archiveSession = { _, _ in for await _ in gate.stream { break } }
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    #expect(store.state.catchUpSessions.map(\.id) == ["waiting", "unread_new", "unread_old"])
    let index = store.state.sessions.firstIndex { $0.id == "unread_new" }!
    await store.send(.archive(.archiveTapped(sessionID: "unread_new", title: "unread_new"))) {
      $0.archiveStatus.archivedIDs = ["unread_new"]
    }
    // Gone from Catch Up while the request is in flight…
    #expect(store.state.catchUpSessions.map(\.id) == ["waiting", "unread_old"])
    gate.continuation.yield()
    await store.receive(\.archive.archiveResponse) {
      $0.archiveStatus.archivedIDs = []
      $0.sessions[index].archivedMilliseconds = 1_000_000
      $0.sessions[index].viewedMilliseconds = 2_000
      $0.locallyViewedMilliseconds["unread_new"] = 2_000
      $0.$sessionReadDates.withLock { $0["\(server.persistenceID)|unread_new"] = Date(timeIntervalSince1970: 400) }
      $0.setSeenWatermark(SessionSeenWatermark(itemID: nil, viewedMilliseconds: 2_000), for: "unread_new")
    }
    // …and after: read, so nothing counts it or reopens it.
    #expect(store.state.catchUpSessions.map(\.id) == ["waiting", "unread_old"])
    #expect(!store.state.isUnread(store.state.sessions[index]))
    await store.finish()
  }

  @Test func theServersSnapshotDecidesOnceTheArchiveLands() async {
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.openCodeClient.archiveSession = { _, _ in }
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    store.exhaustivity = .off
    await store.send(.archive(.archiveTapped(sessionID: "read_old", title: "read_old")))
    await store.receive(\.archive.archiveResponse)
    #expect(store.state.archiveStatus.archivedIDs.isEmpty)
    #expect(!store.state.recentSessions.map(\.id).contains("read_old"))

    // The server reports it archived: still hidden, with nothing kept locally.
    var snapshot = OpenCodeHomeSnapshot(projects: store.state.projects, sessions: store.state.sessions, activeSessionIDs: ["working"])
    let index = snapshot.sessions.firstIndex { $0.id == "read_old" }!
    snapshot.sessions[index].archivedMilliseconds = 1_789_440_124_000
    await store.send(.snapshotRefreshed(snapshot))
    #expect(!store.state.recentSessions.map(\.id).contains("read_old"))

    // Restored on desktop: the next snapshot brings it back.
    snapshot.sessions[index].archivedMilliseconds = nil
    await store.send(.snapshotRefreshed(snapshot))
    #expect(store.state.recentSessions.map(\.id).contains("read_old"))
    #expect(store.state.archiveStatus.archivedIDs.isEmpty)
    await store.skipInFlightEffects()
  }

  @Test func aSnapshotMidArchiveDoesNotBringItBack() async {
    let gate = AsyncStream<Void>.makeStream()
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.openCodeClient.archiveSession = { _, _ in for await _ in gate.stream { break } }
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
      $0.openCodeClient.transcript = { _, _, _ in [] }
    }
    store.exhaustivity = .off
    await store.send(.archive(.archiveTapped(sessionID: "read_old", title: "read_old")))
    let snapshot = OpenCodeHomeSnapshot(projects: store.state.projects, sessions: store.state.sessions, activeSessionIDs: ["working"])
    await store.send(.snapshotRefreshed(snapshot))
    #expect(!store.state.recentSessions.map(\.id).contains("read_old"))
    await store.skipInFlightEffects()
  }

  @Test func aFailedArchiveBringsTheSessionBackWithAnError() async {
    let clock = TestClock()
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.openCodeClient.archiveSession = { _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Offline")
      }
    }
    await store.send(.archive(.archiveTapped(sessionID: "working", title: "Working title"))) {
      $0.archiveStatus.archivedIDs = ["working"]
    }
    await store.receive(\.archive.archiveResponse) {
      $0.archiveStatus.archivedIDs = []
      $0.archiveStatus.archiveError = "Couldn’t archive “Working title”. Offline"
    }
    #expect(store.state.recentSessions.contains { $0.id == "working" })
    await clock.advance(by: .seconds(3))
    await store.receive(\.archive.archiveErrorCleared) {
      $0.archiveStatus.archiveError = nil
    }
  }

  @Test func aSecondSwipeWhileArchivingDoesNothing() async {
    let clock = TestClock()
    let requests = LockIsolated(0)
    let store = TestStore(initialState: state()) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.openCodeClient.archiveSession = { _, _ in
        requests.withValue { $0 += 1 }
        try? await clock.sleep(for: .seconds(1))
      }
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    let index = store.state.sessions.firstIndex { $0.id == "read_old" }!
    await store.send(.archive(.archiveTapped(sessionID: "read_old", title: "read_old"))) {
      $0.archiveStatus.archivedIDs = ["read_old"]
    }
    await store.send(.archive(.archiveTapped(sessionID: "read_old", title: "read_old")))
    await clock.advance(by: .seconds(1))
    await store.receive(\.archive.archiveResponse) {
      $0.archiveStatus.archivedIDs = []
      $0.sessions[index].archivedMilliseconds = 1_000_000
      $0.locallyViewedMilliseconds["read_old"] = 2_000
      $0.$sessionReadDates.withLock { $0["\(server.persistenceID)|read_old"] = Date(timeIntervalSince1970: 100) }
      $0.setSeenWatermark(SessionSeenWatermark(itemID: nil, viewedMilliseconds: 2_000), for: "read_old")
    }
    #expect(requests.value == 1)
    await store.finish()
  }

  @Test func ageIsShort() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    #expect(SessionAge.short(of: now.addingTimeInterval(-20), now: now) == "now")
    #expect(SessionAge.short(of: now.addingTimeInterval(-300), now: now) == "5m")
    #expect(SessionAge.short(of: now.addingTimeInterval(-3 * 3_600), now: now) == "3h")
    #expect(SessionAge.short(of: now.addingTimeInterval(-2 * 86_400), now: now) == "2d")
  }
}

/// The Archived page's routes (`GET /api/session?archived=true`, `PATCH {archived: false}`).
struct ArchivedSessionsClientTests {
  /// The Archived page asks for archived roots, newest first, searched on
  /// the server; a cursor carries the filters, and a short page ends the
  /// list. Unarchive patches `archived: false`.
  @Test func archivedPagesListSearchPageAndUnarchive() async throws {
    let archived: @Sendable (String) -> String = { id in
      #"{"id":"\#(id)","projectID":"p","title":"Old \#(id)","location":{"directory":"/project"},"time":{"updated":2000,"archived":1500}}"#
    }
    let fixture = WireFixture { request in
      switch request.route {
      case "GET /api/session" where request.queryValue("cursor") != nil:
        .json(status: 200, body: "{\"data\":[\(archived("ses_c"))],\"cursor\":{\"next\":\"c2\"}}")
      case "GET /api/session":
        // A server that ignored `archived=true` would add live and child sessions.
        .json(status: 200, body: "{\"data\":[\(archived("ses_a")),\(archived("ses_b")),{\"id\":\"ses_live\",\"projectID\":\"p\",\"title\":\"Live\",\"location\":{\"directory\":\"/project\"},\"time\":{\"updated\":1000}}],\"cursor\":{\"next\":\"c1\"}}")
      case "PATCH /api/session/ses_a": .status(204)
      default: .status(404)
      }
    }
    defer { fixture.close() }
    let client = OpenCodeClient.liveValue

    let first = try await client.archivedSessionPage(fixture.server, .search(""), 3)
    #expect(first.sessions.map(\.id) == ["ses_a", "ses_b"])
    #expect(first.sessions.allSatisfy { $0.isArchived })
    #expect(first.next == "c1", "a full page may have more")
    let list = fixture.requests[0]
    #expect(list.queryValue("archived") == "true")
    #expect(list.queryValue("parentID") == "null")
    #expect(list.queryValue("order") == "desc")
    #expect(list.queryValue("limit") == "3")
    #expect(list.queryValue("search") == nil)

    let found = try await client.archivedSessionPage(fixture.server, .search("old"), 50)
    #expect(found.next == nil, "a short page ends the list")
    #expect(fixture.requests[1].queryValue("search") == "old")
    #expect(fixture.requests[1].queryValue("archived") == "true")

    let more = try await client.archivedSessionPage(fixture.server, .after(cursor: "c1"), 50)
    #expect(more.sessions.map(\.id) == ["ses_c"])
    #expect(more.next == nil)
    #expect(fixture.requests[2].queryItems.map(\.name).sorted() == ["cursor", "limit"])

    try await client.unarchiveSession(fixture.server, "ses_a")
    #expect(fixture.requests[3].route == "PATCH /api/session/ses_a")
    #expect(try fixture.requests[3].json() == ["archived": false] as NSDictionary)
  }
}

/// The drawer's pan beside a page pushed in it.
@Suite struct ArchivedPageGestureTests {
  /// A page pushed in the drawer (the Archived page) keeps rightward drags
  /// for its back swipe, from its bar and gaps too; leftward ones still
  /// close the drawer, and its rows keep their swipes: a leftward drag on
  /// one reveals Unarchive rather than closing the drawer.
  @Test func aPagePushedInTheDrawerKeepsItsBackSwipeAndRowSwipes() {
    let decide = { (origin: DirectionalPanGestureRecognizer.TouchOrigin, dx: CGFloat) in
      DirectionalPanGestureRecognizer.decision(origin: origin, presented: true, onDrawerPage: true, dx: dx, dy: 1)
    }
    #expect(decide(.drawerChrome, 20) == .fail)
    #expect(decide(.drawerList, 20) == .fail)
    #expect(decide(.drawerRow, 20) == .fail)
    #expect(decide(.drawerRow, -20) == .fail)
    #expect(decide(.drawerChrome, -20) == .begin)
    #expect(decide(.drawerList, -20) == .begin)
    // Off the page, a drawer row's leftward drag still closes the drawer.
    #expect(DirectionalPanGestureRecognizer.decision(origin: .drawerRow, presented: true, dx: -20, dy: 1) == .begin)
  }
}
