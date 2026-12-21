import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct SessionTabBarTests {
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

    await store.send(.tabSelected(.chat))
    #expect(store.state.selectedTab == .chat)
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

  @Test func reservesHomeIndicatorAndDoesNotMoveKeyboardOrTabletLayout() {
    #expect(SessionTabsMetrics.bottomAdjustment(windowInset: 34, isPhone: true, keyboardVisible: false) == -11)
    #expect(SessionTabsMetrics.bottomAdjustment(windowInset: 34, isPhone: true, keyboardVisible: true) == 0)
    #expect(SessionTabsMetrics.bottomAdjustment(windowInset: 34, isPhone: false, keyboardVisible: false) == 0)
    #expect(SessionTabsMetrics.bottomAdjustment(windowInset: 0, isPhone: true, keyboardVisible: false) == 0)
    #expect(SessionTabsMetrics.bottomAdjustment(windowInset: 21, isPhone: true, keyboardVisible: false) == 0)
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
}
