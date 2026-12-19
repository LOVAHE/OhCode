import ComposableArchitecture
import Foundation
import Sharing
import Testing
import UIKit
@testable import OpenCode

@MainActor
struct DrawerProjectGroupTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let projects = [
    OpenCodeProject(id: "a", name: "alpha", directory: "/a"),
    OpenCodeProject(id: "b", name: "beta", directory: "/b"),
  ]

  private func session(_ id: String, project: String, updated: TimeInterval) -> OpenCodeSession {
    OpenCodeSession(id: id, title: id, projectID: project, directory: "/" + project, updatedAt: Date(timeIntervalSince1970: updated))
  }

  private func home() -> HomeFeature.State {
    let sessions = [
      session("b1", project: "b", updated: 30),
      session("a1", project: "a", updated: 20),
      session("a2", project: "a", updated: 10),
    ]
    return withDependencies {
      $0.defaultInMemoryStorage = InMemoryStorage()
      $0.defaultFileStorage = .inMemory
    } operation: {
      HomeFeature.State(server: server, snapshot: .init(projects: projects, sessions: sessions, activeSessionIDs: []))
    }
  }

  private func build(_ state: HomeFeature.State, selected: String? = nil, collapsed: Set<String>) -> DrawerListModel {
    let inputs = DrawerListInputs(
      selectedSessionID: selected, reducedMotion: false, increasedContrast: false,
      isDrawerVisible: true, customBottom: false, hardBottomEdge: false, topGap: 0, bottomGap: 0,
      style: DrawerListStyle()
    )
    return DrawerListModel.build(
      state: state, inputs: inputs, liftedID: nil, catchUpMounted: false, whatsNewMounted: false,
      collapsedProjects: collapsed
    )
  }

  private func listed(_ model: DrawerListModel) -> [DrawerListItem] {
    (model.sections[.recents] ?? []).filter { item in
      switch item {
      case .header, .session: true
      default: false
      }
    }
  }

  @Test func aCollapsedProjectKeepsItsHeaderAndHidesItsRows() {
    let expanded = build(home(), collapsed: [])
    #expect(listed(expanded) == [
      .header(.recents), .header(.project("b")), .session("b1"),
      .header(.project("a")), .session("a1"), .session("a2"),
    ])
    #expect(expanded.projectHeaders["a"]?.collapsed == false)

    let collapsed = build(home(), collapsed: ["a"])
    #expect(listed(collapsed) == [
      .header(.recents), .header(.project("b")), .session("b1"), .header(.project("a")),
    ])
    #expect(collapsed.projectHeaders["a"]?.collapsed == true)
    #expect(collapsed.projectHeaders["a"]?.hiddenCount == 2)
    #expect(collapsed.projectHeaders["b"]?.collapsed == false)
    #expect(collapsed.rows["a1"] == nil)
  }

  @Test func theCurrentSessionStaysListedInACollapsedProject() {
    let model = build(home(), selected: "a2", collapsed: ["a"])
    #expect(listed(model) == [
      .header(.recents), .header(.project("b")), .session("b1"),
      .header(.project("a")), .session("a2"),
    ])
    #expect(model.projectHeaders["a"]?.hiddenCount == 1)
  }

  @Test func searchListsMatchesInsideCollapsedProjects() {
    var state = home()
    state.search = "a"
    let model = build(state, collapsed: ["a"])
    let sessions = listed(model).filter(\.isSession)
    #expect(Set(sessions) == [.session("a1"), .session("a2")])
    #expect(model.projectHeaders.isEmpty)
  }

  @Test func collapsedProjectsPersistPerServer() throws {
    let suite = "DrawerProjectGroupTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    DrawerProjectCollapse.set("a", collapsed: true, server: "s1", defaults: defaults)
    DrawerProjectCollapse.set("b", collapsed: true, server: "s2", defaults: defaults)
    #expect(DrawerProjectCollapse.projects(server: "s1", defaults: defaults) == ["a"])
    #expect(DrawerProjectCollapse.projects(server: "s2", defaults: defaults) == ["b"])
    DrawerProjectCollapse.set("a", collapsed: false, server: "s1", defaults: defaults)
    #expect(DrawerProjectCollapse.projects(server: "s1", defaults: defaults).isEmpty)
    #expect(DrawerProjectCollapse.projects(server: "s2", defaults: defaults) == ["b"])
  }
}
