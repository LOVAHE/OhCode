import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct SessionTabBarTests {
  @Test func newSessionIsSelectedOnlyOnTheDraft() {
    #expect(SessionTabBarSelection.selected(page: .newSession, isDraft: true) == .newSession)
    #expect(SessionTabBarSelection.selected(page: .newSession, isDraft: false) == nil)
  }

  @Test func usageAndSettingsAreSelectedWhileShown() {
    for isDraft in [true, false] {
      #expect(SessionTabBarSelection.selected(page: .usage, isDraft: isDraft) == .usage)
      #expect(SessionTabBarSelection.selected(page: .settings, isDraft: isDraft) == .settings)
    }
  }

  @Test func selectingATabShowsOnlyItsPage() async {
    let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
    let store = TestStore(
      initialState: HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [], activeSessionIDs: []))
    ) {
      HomeFeature()
    }
    store.exhaustivity = .off

    await store.send(.tabSelected(.usage))
    #expect(store.state.selectedTab == .usage)
    #expect(store.state.isUsageShown && !store.state.isSettingsShown)
    #expect(store.state.coversSessionWithPage)

    await store.send(.settingsTapped)
    #expect(store.state.selectedTab == .settings)
    #expect(!store.state.isUsageShown)

    await store.send(.tabSelected(.newSession))
    #expect(store.state.selectedTab == .newSession)
    #expect(!store.state.coversSessionWithPage)
  }

  @Test func aTabPageIsNeverLeftUnderAPushedSubagent() async {
    func session(_ id: String, parentID: String? = nil) -> OpenCodeSession {
      OpenCodeSession(
        id: id, title: id, projectID: "proj", directory: "/project",
        updatedAt: Date(timeIntervalSince1970: 100), idleMilliseconds: 2_000, viewedMilliseconds: 2_000,
        parentID: parentID, archivedMilliseconds: nil
      )
    }
    let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
    let root = session("root")
    let child = session("child", parentID: "root")
    var state = withDependencies {
      $0.defaultInMemoryStorage = InMemoryStorage()
      $0.defaultFileStorage = .inMemory
    } operation: {
      HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [root, child], activeSessionIDs: []))
    }
    state.sessionDetail = state.makeDetail(for: root, cachedItems: [])
    state.pushSubagent(child)
    let store = TestStore(initialState: state) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.tabSelected(.settings))
    #expect(store.state.selectedTab == .settings)
    #expect(store.state.subagentStack.isEmpty)
    #expect(store.state.topDetail?.session?.id == "root")
  }

  @Test func navigationDefaultsToTabBar() {
    @Shared(.sessionNavigationStyle) var style
    #expect(style == .tabBar)
    #expect(style.showsTabBar)
    #expect(!SessionNavigationStyle.classic.showsTabBar)
  }

  @Test func navigationSettingPersists() async {
    let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
    let store = TestStore(
      initialState: HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [], activeSessionIDs: []))
    ) {
      HomeFeature()
    }
    @Shared(.sessionNavigationStyle) var style
    defer { $style.withLock { $0 = .tabBar } }

    await store.send(.settings(.sessionNavigationStyleChanged(.classic)))
    #expect(style == .classic)
    await store.send(.settings(.sessionNavigationStyleChanged(.tabBar)))
    #expect(style == .tabBar)
  }

  @Test func readingOlderHistoryHidesTheBar() {
    var collapse = SessionTabBarCollapse()
    #expect(!collapse.scrolled(distanceFromBottom: 500))
    #expect(!collapse.scrolled(distanceFromBottom: 510))
    #expect(collapse.scrolled(distanceFromBottom: 530))
    #expect(collapse.scrolled(distanceFromBottom: 600))
  }

  @Test func movingTowardNewestShowsTheBar() {
    var collapse = SessionTabBarCollapse()
    collapse.scrolled(distanceFromBottom: 500)
    #expect(collapse.scrolled(distanceFromBottom: 560))
    #expect(collapse.scrolled(distanceFromBottom: 550))
    #expect(!collapse.scrolled(distanceFromBottom: 530))
  }

  @Test func nearTheBottomTheBarStaysShown() {
    var collapse = SessionTabBarCollapse()
    collapse.scrolled(distanceFromBottom: 10)
    #expect(!collapse.scrolled(distanceFromBottom: 50))
    #expect(collapse.scrolled(distanceFromBottom: 300))
    #expect(!collapse.scrolled(distanceFromBottom: 0))
  }
}
