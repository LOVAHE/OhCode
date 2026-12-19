import ComposableArchitecture
import Foundation
import Sharing
import Testing
import UIKit
@testable import OpenCode

@MainActor
struct ProjectColorChoiceTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let projects = [
    OpenCodeProject(id: "a", name: "alpha", directory: "/a", icon: OpenCodeProjectIcon(color: "orange")),
    OpenCodeProject(id: "b", name: "beta", directory: "/b"),
  ]

  private func makeDefaults() throws -> (UserDefaults, String) {
    let suite = "ProjectColorChoiceTests.\(UUID().uuidString)"
    return (try #require(UserDefaults(suiteName: suite)), suite)
  }

  private func session(_ id: String, project: String, directory: String, updated: TimeInterval) -> OpenCodeSession {
    OpenCodeSession(id: id, title: id, projectID: project, directory: directory, updatedAt: Date(timeIntervalSince1970: updated))
  }

  private func build(colors: [String: String]) -> DrawerListModel {
    let sessions = [
      session("a1", project: "a", directory: "/a", updated: 30),
      session("b1", project: "b", directory: "/b", updated: 20),
      session("c1", project: "global", directory: "/c", updated: 10),
    ]
    let state = withDependencies {
      $0.defaultInMemoryStorage = InMemoryStorage()
      $0.defaultFileStorage = .inMemory
    } operation: {
      HomeFeature.State(server: server, snapshot: .init(projects: projects, sessions: sessions, activeSessionIDs: []))
    }
    let inputs = DrawerListInputs(
      selectedSessionID: nil, reducedMotion: false, increasedContrast: false,
      isDrawerVisible: true, customBottom: false, hardBottomEdge: false, topGap: 0, bottomGap: 0,
      style: DrawerListStyle()
    )
    return DrawerListModel.build(
      state: state, inputs: inputs, liftedID: nil, catchUpMounted: false,
      projectColors: colors
    )
  }

  @Test func choicesPersistPerServerAndResetToAutomatic() throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    ProjectColorChoice.set("blue", project: "a", server: "s1", defaults: defaults)
    ProjectColorChoice.set("red", project: "a", server: "s2", defaults: defaults)
    #expect(ProjectColorChoice.choices(server: "s1", defaults: defaults) == ["a": "blue"])
    #expect(ProjectColorChoice.choices(server: "s2", defaults: defaults) == ["a": "red"])
    #expect(ProjectColorChoice.choices(server: "s3", defaults: defaults).isEmpty)

    ProjectColorChoice.set(nil, project: "a", server: "s1", defaults: defaults)
    #expect(ProjectColorChoice.choices(server: "s1", defaults: defaults).isEmpty)
    #expect(ProjectColorChoice.choices(server: "s2", defaults: defaults) == ["a": "red"])

    ProjectColorChoice.set(nil, project: "a", server: "s2", defaults: defaults)
    #expect(defaults.object(forKey: ProjectColorChoice.defaultsKey) == nil)
  }

  @Test func aColorOutsideThePaletteIsAutomatic() throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    ProjectColorChoice.set("green", project: "a", server: "s1", defaults: defaults)
    ProjectColorChoice.set("chartreuse", project: "a", server: "s1", defaults: defaults)
    #expect(ProjectColorChoice.choices(server: "s1", defaults: defaults).isEmpty)

    defaults.set(["s1|b": "chartreuse", "s1|c": "pink"], forKey: ProjectColorChoice.defaultsKey)
    #expect(ProjectColorChoice.choices(server: "s1", defaults: defaults) == ["c": "pink"])
  }

  @Test func coloringKeepsTheServersColorWithoutAChoice() {
    let alpha = projects[0]
    #expect(alpha.colored(nil) == alpha)
    #expect(alpha.colored("blue").icon?.color == "blue")
    #expect(projects[1].colored("pink").icon?.color == "pink")
    #expect(projects[1].colored(nil).icon == nil)
  }

  @Test func theDrawerShowsChosenColorsOnHeadersAndRows() {
    let automatic = build(colors: [:])
    #expect(automatic.projectHeaders["a"]?.colorKey == "orange")
    #expect(automatic.projectHeaders["b"]?.colorKey == nil)

    let chosen = build(colors: ["a": "blue", "b": "pink", "folder:/c": "green", "unknown": "red"])
    #expect(chosen.projectHeaders["a"]?.colorKey == "blue")
    #expect(chosen.projectHeaders["b"]?.colorKey == "pink")
    #expect(chosen.projectHeaders["folder:/c"]?.colorKey == "green")
    #expect(chosen.rows["a1"]?.project?.icon?.color == "blue")
    #expect(chosen.rows["b1"]?.project?.icon?.color == "pink")
    #expect(chosen.projectHeaders["unknown"] == nil)
  }

  @Test func theStoreFollowsChoicesPerServer() throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let colors = ProjectColors(defaults: defaults)
    colors.set("purple", project: "a", server: "s1")
    #expect(colors.choice(project: "a", server: "s1") == "purple")
    #expect(colors.choice(project: "a", server: "s2") == nil)
    #expect(colors.choices(server: "s1") == ["a": "purple"])
    #expect(ProjectColors(defaults: defaults).choice(project: "a", server: "s1") == "purple")
    colors.set(nil, project: "a", server: "s1")
    #expect(colors.choice(project: "a", server: "s1") == nil)
    #expect(defaults.object(forKey: ProjectColorChoice.defaultsKey) == nil)

    let memory = ProjectColors(defaults: nil)
    memory.set("red", project: "a", server: "s1")
    #expect(memory.choices(server: "s1") == ["a": "red"])
  }
}
