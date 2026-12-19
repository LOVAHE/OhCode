import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct SessionTabBarTests {
  @Test func newSessionIsSelectedOnlyOnTheDraft() {
    #expect(SessionTabBarSelection.selected(isDraft: true, isUsageShown: false, isSettingsShown: false) == .newSession)
    #expect(SessionTabBarSelection.selected(isDraft: false, isUsageShown: false, isSettingsShown: false) == nil)
  }

  @Test func usageAndSettingsAreSelectedWhileShown() {
    for isDraft in [true, false] {
      #expect(SessionTabBarSelection.selected(isDraft: isDraft, isUsageShown: true, isSettingsShown: false) == .usage)
      #expect(SessionTabBarSelection.selected(isDraft: isDraft, isUsageShown: false, isSettingsShown: true) == .settings)
      #expect(SessionTabBarSelection.selected(isDraft: isDraft, isUsageShown: true, isSettingsShown: true) == .settings)
    }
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

  @Test func scrollingTowardNewerMinimizesAndTowardOlderExpands() {
    var collapse = SessionTabBarCollapse()
    #expect(!collapse.scrolled(by: 10, distanceFromBottom: 500))
    #expect(collapse.scrolled(by: 20, distanceFromBottom: 480))
    #expect(collapse.scrolled(by: -10, distanceFromBottom: 490))
    #expect(!collapse.scrolled(by: -20, distanceFromBottom: 510))
  }

  @Test func nearTheBottomTheBarStaysExpanded() {
    var collapse = SessionTabBarCollapse()
    #expect(collapse.scrolled(by: 40, distanceFromBottom: 300))
    #expect(!collapse.scrolled(by: 40, distanceFromBottom: 0))
    #expect(!collapse.scrolled(by: 40, distanceFromBottom: 30))
  }
}
