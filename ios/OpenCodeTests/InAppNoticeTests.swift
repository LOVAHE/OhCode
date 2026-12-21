import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct InAppNoticeTests {
  let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")

  func session(_ id: String, title: String, idle: Int64 = 1_000, viewed: Int64 = 1_000, parent: String? = nil) -> OpenCodeSession {
    OpenCodeSession(
      id: id, title: title, projectID: "p", directory: "/project",
      updatedAt: Date(timeIntervalSince1970: 10), idleMilliseconds: idle, viewedMilliseconds: viewed, parentID: parent
    )
  }

  /// Two read sessions and a subagent, live, with a draft on screen.
  func home() -> HomeFeature.State {
    let sessions = [
      session("upload", title: "Upload tests"),
      session("login", title: "Fix login flow"),
      session("sub", title: "UI checks", parent: "login"),
    ]
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: sessions, activeSessionIDs: []))
    state.hasConnected = true
    state.noticeReadiness = .settled
    state.sessionDetail = state.makeDraft()
    state.sessionDetail?.isVisible = true
    return state
  }

  struct Recorded {
    let haptics = LockIsolated<[String]>([])
    let announcements = LockIsolated<[String]>([])
  }

  func store(
    _ state: HomeFeature.State,
    mode: InAppNoticeMode,
    clock: TestClock<Duration> = TestClock(),
    recorded: Recorded = Recorded(),
    attention: LockIsolated<Set<String>> = .init([]),
    snapshot: LockIsolated<OpenCodeHomeSnapshot?> = .init(nil)
  ) -> TestStoreOf<HomeFeature> {
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.date = .constant(Date(timeIntervalSince1970: 100))
      $0.inAppNoticeSettings = .constant(mode)
      $0.haptics = .recording(recorded.haptics)
      $0.accessibilityAnnouncer = .init { text, urgent in
        recorded.announcements.withValue { $0.append(urgent ? "urgent: \(text)" : text) }
      }
      $0.openCodeClient.viewSession = { _, _, _ in }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.homeAttention = { _, _, _ in attention.value }
      $0.openCodeClient.homeSnapshot = { _ throws(OpenCodeClientError) in
        guard let value = snapshot.value else { throw OpenCodeClientError(message: "offline") }
        return value
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
  }

  /// The run in `id` ended unread: a newer idle watermark nobody has read.
  func finish(_ id: String, in store: TestStoreOf<HomeFeature>, idle: Int64 = 2_000) async {
    var sessions = store.state.sessions
    let index = sessions.firstIndex { $0.id == id }!
    sessions[index].idleMilliseconds = idle
    await store.send(.snapshotRefreshed(.init(projects: [], sessions: sessions, activeSessionIDs: [])))
  }

  // MARK: Modes

  @Test func offShowsNothing() async {
    let recorded = Recorded()
    let store = store(home(), mode: .off, recorded: recorded)
    await store.send(.attentionRefreshed(["upload"]))
    await finish("login", in: store)
    #expect(store.state.inAppNotice == nil)
    #expect(recorded.haptics.value.isEmpty)
    #expect(recorded.announcements.value.isEmpty)
    await store.skipInFlightEffects()
  }

  @Test func needsYourInputOnlyShowsRequestsWithOneLightHapticAndAnAnnouncement() async {
    let recorded = Recorded()
    let store = store(home(), mode: .needsInput, recorded: recorded)
    await finish("login", in: store)
    #expect(store.state.inAppNotice == nil, "Done is quiet in this mode")

    await store.send(.attentionRefreshed(["upload"]))
    let notice = store.state.inAppNotice
    #expect(notice?.title == "Upload tests")
    #expect(notice?.status == "Needs your input")
    #expect(notice?.target == .session("upload"))
    #expect(notice?.hold == .seconds(6))
    #expect(recorded.haptics.value == ["attention"])
    #expect(recorded.announcements.value == ["urgent: Upload tests, Needs your input"])
    await store.skipInFlightEffects()
  }

  @Test func allUpdatesShowsDoneQuietlyForFourSecondsThenFoldsBack() async {
    let clock = TestClock()
    let recorded = Recorded()
    let store = store(home(), mode: .all, clock: clock, recorded: recorded)
    await finish("login", in: store)
    #expect(store.state.inAppNotice?.title == "Fix login flow")
    #expect(store.state.inAppNotice?.status == "Done")
    #expect(store.state.inAppNotice?.hold == .seconds(4))
    #expect(recorded.haptics.value.isEmpty)
    #expect(recorded.announcements.value == ["Fix login flow, Done"])

    await clock.advance(by: .seconds(3.9))
    #expect(store.state.inAppNotice != nil)
    await clock.advance(by: .seconds(0.2))
    await store.receive(\.inAppNoticeExpired)
    #expect(store.state.inAppNotice == nil)
    await store.skipInFlightEffects()
  }

  // MARK: Suppression

  @Test func nothingForTheSessionOnScreen() async {
    var state = home()
    state.transcriptCache = ["upload": []]
    let store = store(state, mode: .all)
    await store.send(.sessionTapped("upload"))
    #expect(store.state.sessionDetail?.isVisible == true)
    await store.send(.attentionRefreshed(["upload"]))
    #expect(store.state.inAppNotice == nil)
    // Leaving it doesn't bring the request back late.
    await store.send(.newSessionTapped)
    await store.send(.attentionRefreshed(["upload"]))
    #expect(store.state.inAppNotice == nil)
    await store.skipInFlightEffects()
  }

  @Test func nothingForSubagentsOrMutedSessions() async {
    var state = home()
    state.$mutedSessionKeys.withLock { _ = $0.insert(state.sessionKey("upload")) }
    defer { state.$mutedSessionKeys.withLock { $0 = [] } }
    let store = store(state, mode: .all)
    await store.send(.attentionRefreshed(["upload", "sub"]))
    await finish("sub", in: store)
    #expect(store.state.inAppNotice == nil)
    await store.skipInFlightEffects()
  }

  @Test(arguments: ["drawer", "settings", "background"])
  func nothingWhileTheDrawerOrSettingsIsUpOrTheAppIsAway(_ cover: String) async {
    var state = home()
    switch cover {
    case "drawer": state.isDrawerOpen = true
    case "settings": state.isSettingsShown = true
    default: state.sessionDetail?.isVisible = false
    }
    let store = store(state, mode: .all)
    await store.send(.attentionRefreshed(["upload"]))
    await finish("login", in: store)
    #expect(store.state.inAppNotice == nil)
    await store.skipInFlightEffects()
  }

  @Test func theDrawerOpeningFoldsTheLabelAway() async {
    let store = store(home(), mode: .all)
    await store.send(.attentionRefreshed(["upload"]))
    #expect(store.state.inAppNotice != nil)
    await store.send(.sessionDrawerArrived(isOpen: true))
    #expect(store.state.inAppNotice == nil)
    await store.skipInFlightEffects()
  }

  @Test func nothingForARunAlreadyReadElsewhere() async {
    let store = store(home(), mode: .all)
    var sessions = store.state.sessions
    sessions[1].idleMilliseconds = 2_000
    sessions[1].viewedMilliseconds = 2_000
    await store.send(.snapshotRefreshed(.init(projects: [], sessions: sessions, activeSessionIDs: [])))
    #expect(store.state.inAppNotice == nil)
    await store.skipInFlightEffects()
  }

  /// Upload tests already waits and Fix login flow already finished unread,
  /// as the server tells it after a launch, a reconnect, or a return.
  func waitingAlready(_ sessions: [OpenCodeSession]) -> [OpenCodeSession] {
    var sessions = sessions
    sessions[1].idleMilliseconds = 2_000
    return sessions
  }

  @Test(arguments: ["cold launch", "reconnect"])
  func nothingFromAReconnectOrAColdList(_ how: String) async {
    let clock = TestClock()
    let recorded = Recorded()
    var state = home()
    if how == "cold launch" { state.noticeReadiness = .unsettled }
    let store = store(state, mode: .all, clock: clock, recorded: recorded, attention: .init(["upload"]))
    if how == "reconnect" {
      await store.send(.connectionLost)
      #expect(store.state.connectionStatus == .reconnecting)
    }
    // The list lands first; the attention read it starts lands 150 ms later.
    await store.send(.snapshotRefreshed(.init(projects: [], sessions: waitingAlready(store.state.sessions), activeSessionIDs: [])))
    #expect(store.state.noticeReadiness == .listed)
    await clock.advance(by: .milliseconds(200))
    await store.receive(\.attentionRefreshed)
    #expect(store.state.noticeReadiness == .settled)
    #expect(store.state.attentionSessionIDs == ["upload"])
    #expect(store.state.inAppNotice == nil)
    #expect(recorded.haptics.value.isEmpty)
    #expect(recorded.announcements.value.isEmpty)

    // From the settled baseline, a new run is news.
    await finish("login", in: store, idle: 3_000)
    #expect(store.state.inAppNotice?.events.map(\.sessionID) == ["login"])
    await store.skipInFlightEffects()
  }

  @Test func returningToTheAppReadsWhatEndedWhileAwayQuietly() async {
    let clock = TestClock()
    let recorded = Recorded()
    let snapshot = LockIsolated<OpenCodeHomeSnapshot?>(nil)
    let store = store(home(), mode: .all, clock: clock, recorded: recorded, attention: .init(["upload"]), snapshot: snapshot)
    // While away, Upload tests asked and Fix login flow finished.
    let away = OpenCodeHomeSnapshot(projects: [], sessions: waitingAlready(store.state.sessions), activeSessionIDs: [])
    snapshot.setValue(away)
    await store.send(.retryConnectionTapped)
    #expect(store.state.noticeReadiness == .unsettled)
    await clock.advance(by: .milliseconds(250))
    await store.receive(\.snapshotRefreshed)
    await clock.advance(by: .milliseconds(200))
    await store.receive(\.attentionRefreshed)
    #expect(store.state.noticeReadiness == .settled)
    #expect(store.state.inAppNotice == nil)
    #expect(recorded.haptics.value.isEmpty)
    #expect(recorded.announcements.value.isEmpty)
    await store.skipInFlightEffects()
  }

  @Test func nothingBesideAnIPadSidebar() async {
    var state = home()
    state.showsDrawerLabel = false
    let recorded = Recorded()
    let store = store(state, mode: .all, recorded: recorded)
    await store.send(.attentionRefreshed(["upload"]))
    await finish("login", in: store)
    #expect(store.state.inAppNotice == nil)
    #expect(recorded.haptics.value.isEmpty)
    #expect(recorded.announcements.value.isEmpty)
    #expect(InAppNoticeMode.all.effective(showsDrawerLabel: false) == .off)
    #expect(InAppNoticeMode.needsInput.effective(showsDrawerLabel: true) == .needsInput)
    await store.skipInFlightEffects()
  }

  // MARK: Coalescing and repeats

  @Test func aSecondEventUpdatesTheLabelInPlace() async {
    let recorded = Recorded()
    let store = store(home(), mode: .all, recorded: recorded)
    await finish("login", in: store)
    let id = store.state.inAppNotice?.id
    await store.send(.attentionRefreshed(["upload"]))
    let notice = store.state.inAppNotice
    #expect(notice?.id == id)
    #expect(notice?.title == "2 sessions")
    #expect(notice?.status == "1 needs your input")
    #expect(notice?.target == .drawer)
    #expect(notice?.hold == .seconds(6))
    #expect(recorded.haptics.value == ["attention"])

    await store.send(.inAppNoticeTapped)
    #expect(store.state.inAppNotice == nil)
    #expect(store.state.sessionDetail?.isDraft == true, "several open the drawer, which the view does")
    await store.skipInFlightEffects()
  }

  @Test func repeatsNeverShowTwice() async {
    let clock = TestClock()
    let recorded = Recorded()
    let store = store(home(), mode: .all, clock: clock, recorded: recorded, attention: .init(["upload"]))
    await store.send(.attentionRefreshed(["upload"]))
    await store.send(.serverEvent(.attentionChanged(askedSessionID: "upload")))
    await finish("login", in: store)
    await clock.advance(by: .seconds(7))
    await store.receive(\.inAppNoticeExpired)
    #expect(store.state.inAppNotice == nil)

    // The same request, re-read, and the same run, read back by a stale
    // list then the current one, are old news.
    await store.send(.attentionRefreshed(["upload"]))
    await finish("login", in: store, idle: 1_500)
    await finish("login", in: store, idle: 2_000)
    #expect(store.state.inAppNotice == nil)
    #expect(recorded.announcements.value.count == 2)

    // A new run is news again.
    await finish("login", in: store, idle: 3_000)
    #expect(store.state.inAppNotice?.events.map(\.sessionID) == ["login"])
    await store.skipInFlightEffects()
  }

  @Test func answeredOrReadElsewhereLeavesTheLabel() async {
    let store = store(home(), mode: .all)
    await store.send(.attentionRefreshed(["upload"]))
    await finish("login", in: store)
    #expect(store.state.inAppNotice?.events.count == 2)
    await store.send(.attentionRefreshed([]))
    #expect(store.state.inAppNotice?.events.map(\.sessionID) == ["login"])
    var sessions = store.state.sessions
    sessions[1].viewedMilliseconds = 2_000
    await store.send(.snapshotRefreshed(.init(projects: [], sessions: sessions, activeSessionIDs: [])))
    #expect(store.state.inAppNotice == nil)
    await store.skipInFlightEffects()
  }

  @Test(arguments: ["answered", "read", "opened"])
  func aNoticeThatGoesTakesItsTimerWithIt(_ how: String) async {
    let clock = TestClock()
    var state = home()
    state.transcriptCache = ["upload": [], "login": []]
    let store = store(state, mode: .all, clock: clock)
    if how == "read" {
      await finish("login", in: store)
      await clock.advance(by: .milliseconds(200))
      var sessions = store.state.sessions
      sessions[1].viewedMilliseconds = 2_000
      await store.send(.snapshotRefreshed(.init(projects: [], sessions: sessions, activeSessionIDs: [])))
    } else {
      await store.send(.attentionRefreshed(["upload"]))
      if how == "answered" {
        await store.send(.attentionRefreshed([]))
      } else {
        await store.send(.sessionTapped("upload"))
      }
    }
    #expect(store.state.inAppNotice == nil)
    // Only the short attention read is left; a 4 or 6 s timer would hold
    // `finish` past its timeout.
    await clock.advance(by: .milliseconds(200))
    await store.finish()
  }

  @Test func tappingOpensTheSession() async {
    var state = home()
    state.transcriptCache = ["upload": []]
    let store = store(state, mode: .needsInput)
    await store.send(.attentionRefreshed(["upload"]))
    await store.send(.inAppNoticeTapped)
    await store.receive(\.sessionTapped)
    #expect(store.state.inAppNotice == nil)
    #expect(store.state.sessionDetail?.session?.id == "upload")
    await store.skipInFlightEffects()
  }

  private func withNavigationStyle(
    _ style: SessionNavigationStyle = .tabBar,
    _ body: () async -> Void
  ) async {
    let suite = "in-app-notices-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    await withDependencies {
      $0.defaultAppStorage = defaults
    } operation: {
      @Shared(.sessionNavigationStyle) var stored
      $stored.withLock { $0 = style }
      await body()
    }
  }

  @Test(arguments: [SessionTabBarTab.usage, .settings])
  func tabRootsShowNoticesAndRespectMode(_ tab: SessionTabBarTab) async {
    await withNavigationStyle(.tabBar) {
      let offRecorded = Recorded()
      let offStore = store(home(), mode: .off, recorded: offRecorded)
      await offStore.send(.tabSelected(tab))
      await offStore.send(.tabDrawerButtonVisible(tab, true))
      await offStore.send(.attentionRefreshed(["upload"]))
      await finish("login", in: offStore)
      #expect(offStore.state.inAppNotice == nil)
      #expect(offRecorded.haptics.value.isEmpty)
      #expect(offRecorded.announcements.value.isEmpty)
      await offStore.skipInFlightEffects()

      let needsInputRecorded = Recorded()
      let needsInputStore = store(home(), mode: .needsInput, recorded: needsInputRecorded)
      await needsInputStore.send(.tabSelected(tab))
      await needsInputStore.send(.tabDrawerButtonVisible(tab, true))
      #expect(needsInputStore.state.isTabDrawerButtonVisible)
      await finish("login", in: needsInputStore)
      #expect(needsInputStore.state.inAppNotice == nil)
      await needsInputStore.send(.attentionRefreshed(["upload"]))
      #expect(needsInputStore.state.inAppNotice?.title == "Upload tests")
      #expect(needsInputStore.state.inAppNotice?.status == "Needs your input")
      #expect(needsInputRecorded.haptics.value == ["attention"])
      #expect(needsInputRecorded.announcements.value == ["urgent: Upload tests, Needs your input"])
      await needsInputStore.skipInFlightEffects()

      let allRecorded = Recorded()
      let allStore = store(home(), mode: .all, recorded: allRecorded)
      await allStore.send(.tabSelected(tab))
      await allStore.send(.tabDrawerButtonVisible(tab, true))
      await finish("login", in: allStore)
      #expect(allStore.state.inAppNotice?.title == "Fix login flow")
      #expect(allStore.state.inAppNotice?.status == "Done")
      #expect(allRecorded.haptics.value.isEmpty)
      #expect(allRecorded.announcements.value == ["Fix login flow, Done"])
      await allStore.skipInFlightEffects()
    }
  }

  @Test(arguments: [SessionTabBarTab.usage, .settings])
  func tabRootsDoNotFilterParkedChatSessionAndReturningToChatRestoresExclusion(_ tab: SessionTabBarTab) async {
    await withNavigationStyle(.tabBar) {
      var state = home()
      state.transcriptCache = ["upload": [], "login": []]
      let store = store(state, mode: .all)
      await store.send(.sessionTapped("upload"))
      await store.send(.tabSelected(tab))
      await store.send(.tabDrawerButtonVisible(tab, true))

      await finish("upload", in: store)
      #expect(store.state.inAppNotice?.title == "Upload tests")
      #expect(store.state.inAppNotice?.status == "Done")

      await store.send(.attentionRefreshed(["upload"]))
      #expect(store.state.inAppNotice?.title == "Upload tests")
      #expect(store.state.inAppNotice?.status == "Needs your input")

      await finish("login", in: store)
      #expect(store.state.inAppNotice?.events.map(\.sessionID) == ["upload", "login"])

      await store.send(.tabSelected(.chat))
      #expect(!store.state.coversSessionWithPage)
      #expect(store.state.inAppNotice?.events.map(\.sessionID) == ["login"])

      await store.send(.attentionRefreshed([]))
      await store.send(.attentionRefreshed(["upload"]))
      await finish("upload", in: store, idle: 3_000)
      #expect(store.state.inAppNotice?.events.map(\.sessionID) == ["login"])
      await store.skipInFlightEffects()
    }
  }

  @Test(arguments: [SessionTabBarTab.usage, .settings])
  func returningToChatClearsSingleParkedSessionNotice(_ tab: SessionTabBarTab) async {
    await withNavigationStyle(.tabBar) {
      let clock = TestClock()
      var state = home()
      state.transcriptCache = ["upload": []]
      let store = store(state, mode: .all, clock: clock)
      await store.send(.sessionTapped("upload"))
      await store.send(.tabSelected(tab))
      await store.send(.tabDrawerButtonVisible(tab, true))

      await store.send(.attentionRefreshed(["upload"]))
      #expect(store.state.inAppNotice?.target == .session("upload"))

      await store.send(.tabSelected(.chat))
      #expect(store.state.inAppNotice == nil)
      await clock.advance(by: .milliseconds(200))
      await store.finish()
    }
  }

  @Test(arguments: [SessionTabBarTab.usage, .settings])
  func tappingNoticeOnTabRootReturnsToChatAndOpensSession(_ tab: SessionTabBarTab) async {
    await withNavigationStyle(.tabBar) {
      var state = home()
      state.transcriptCache = ["upload": [], "login": []]
      let store = store(state, mode: .all)
      await store.send(.sessionTapped("upload"))
      await store.send(.tabSelected(tab))
      await store.send(.tabDrawerButtonVisible(tab, true))

      await store.send(.attentionRefreshed(["upload"]))
      await store.send(.inAppNoticeTapped)
      await store.receive(\.sessionTapped)
      #expect(store.state.inAppNotice == nil)
      #expect(store.state.selectedTab == .chat)
      #expect(!store.state.coversSessionWithPage)
      #expect(store.state.sessionDetail?.session?.id == "upload")

      await store.send(.tabSelected(tab))
      await store.send(.tabDrawerButtonVisible(tab, true))
      await finish("login", in: store)
      await store.send(.inAppNoticeTapped)
      await store.receive(\.sessionTapped)
      #expect(store.state.inAppNotice == nil)
      #expect(store.state.selectedTab == .chat)
      #expect(store.state.sessionDetail?.session?.id == "login")
      await store.skipInFlightEffects()
    }
  }

  @Test func switchingBetweenUsageAndSettingsHandlesOutOfOrderVisibility() async {
    await withNavigationStyle(.tabBar) {
      let store = store(home(), mode: .all)
      await store.send(.tabSelected(.usage))
      await store.send(.tabDrawerButtonVisible(.usage, true))
      #expect(store.state.isTabDrawerButtonVisible)

      await store.send(.tabSelected(.settings))
      await store.send(.tabDrawerButtonVisible(.settings, true))
      await store.send(.tabDrawerButtonVisible(.usage, false))
      #expect(store.state.isTabDrawerButtonVisible)

      await store.send(.attentionRefreshed(["upload"]))
      #expect(store.state.inAppNotice?.title == "Upload tests")

      await store.send(.tabDrawerButtonVisible(.usage, true))
      await store.send(.tabDrawerButtonVisible(.settings, false))
      #expect(!store.state.isTabDrawerButtonVisible)
      #expect(store.state.inAppNotice == nil)

      await finish("login", in: store)
      #expect(store.state.inAppNotice == nil)
      await store.skipInFlightEffects()
    }
  }

  @Test(arguments: [SessionTabBarTab.usage, .settings])
  func pushingTabSubpageClearsActiveNoticeAndCancelsTimer(_ tab: SessionTabBarTab) async {
    await withNavigationStyle(.tabBar) {
      let clock = TestClock()
      let store = store(home(), mode: .all, clock: clock)
      await store.send(.tabSelected(tab))
      await store.send(.tabDrawerButtonVisible(tab, true))
      await store.send(.attentionRefreshed(["upload"]))
      #expect(store.state.inAppNotice != nil)

      await store.send(.tabDrawerButtonVisible(tab, false))
      #expect(!store.state.isTabDrawerButtonVisible)
      #expect(store.state.inAppNotice == nil)

      await finish("login", in: store)
      #expect(store.state.inAppNotice == nil)

      await clock.advance(by: .milliseconds(200))
      await store.finish()
    }
  }

  @Test func classicNavigationKeepsSettingsAndUsageSuppressed() async {
    await withNavigationStyle(.classic) {
      let store = store(home(), mode: .all)
      await store.send(.settingsTapped)
      await store.send(.tabDrawerButtonVisible(.settings, true))
      #expect(!store.state.isTabDrawerButtonVisible)
      await store.send(.attentionRefreshed(["upload"]))
      await finish("login", in: store)
      #expect(store.state.inAppNotice == nil)
      await store.skipInFlightEffects()
    }

    await withNavigationStyle(.tabBar) {
      let store = store(home(), mode: .all)
      await store.send(.tabSelected(.settings))
      await store.send(.tabDrawerButtonVisible(.settings, true))
      await store.send(.attentionRefreshed(["upload"]))
      #expect(store.state.inAppNotice != nil)

      await store.send(.settings(.sessionNavigationStyleChanged(.classic)))
      #expect(!store.state.isTabDrawerButtonVisible)
      #expect(store.state.inAppNotice == nil)
      await store.skipInFlightEffects()
    }
  }

  @Test(arguments: ["drawer", "ipad", "inactive", "hidden", "background", "muted"])
  func tabRootsPreserveExistingSuppressions(_ reason: String) async {
    await withNavigationStyle(.tabBar) {
      var state = home()
      if reason == "muted" {
        state.$mutedSessionKeys.withLock {
          _ = $0.insert(state.sessionKey("upload"))
          _ = $0.insert(state.sessionKey("login"))
        }
      }
      defer {
        if reason == "muted" {
          state.$mutedSessionKeys.withLock { $0 = [] }
        }
      }
      let recorded = Recorded()
      let store = store(state, mode: .all, recorded: recorded)
      await store.send(.tabSelected(.usage))
      await store.send(.tabDrawerButtonVisible(.usage, true))

      switch reason {
      case "drawer":
        await store.send(.sessionDrawerArrived(isOpen: true))
      case "ipad":
        await store.send(.drawerLabelAvailabilityChanged(false))
      case "inactive":
        await store.send(.sessionDetail(.presented(.sceneActiveChanged(false))))
      case "hidden":
        await store.send(.sessionDetail(.presented(.visibilityChanged(false))))
      case "background":
        await store.send(.sceneEnteredBackground)
      case "muted":
        break
      default:
        break
      }

      await store.send(.attentionRefreshed(["upload"]))
      await finish("login", in: store)
      #expect(store.state.inAppNotice == nil)
      #expect(recorded.haptics.value.isEmpty)
      #expect(recorded.announcements.value.isEmpty)
      await store.skipInFlightEffects()
    }
  }
}
