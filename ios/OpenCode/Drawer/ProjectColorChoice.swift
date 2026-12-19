import Dependencies
import Foundation
import Observation
import SwiftUI
import Synchronization
import UIKit

nonisolated enum ProjectColorChoice {
  static let defaultsKey = "drawer.projectColors"
  static let palette = ["red", "orange", "yellow", "green", "cyan", "blue", "purple", "pink"]

  static func key(project: String, server: String) -> String {
    server + "|" + project
  }

  static func stored(defaults: UserDefaults = .standard) -> [String: String] {
    (defaults.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
  }

  static func choices(server: String, in stored: [String: String]) -> [String: String] {
    let prefix = server + "|"
    var choices: [String: String] = [:]
    for (key, color) in stored where key.hasPrefix(prefix) && palette.contains(color) {
      choices[String(key.dropFirst(prefix.count))] = color
    }
    return choices
  }

  static func choices(server: String, defaults: UserDefaults = .standard) -> [String: String] {
    choices(server: server, in: stored(defaults: defaults))
  }

  static func setting(_ color: String?, project: String, server: String, in stored: [String: String]) -> [String: String] {
    var all = stored
    let entry = Self.key(project: project, server: server)
    if let color, palette.contains(color) {
      all[entry] = color
    } else {
      all[entry] = nil
    }
    return all
  }

  static func set(_ color: String?, project: String, server: String, defaults: UserDefaults = .standard) {
    store(setting(color, project: project, server: server, in: Self.stored(defaults: defaults)), defaults: defaults)
  }

  static func store(_ all: [String: String], defaults: UserDefaults) {
    if all.isEmpty {
      defaults.removeObject(forKey: defaultsKey)
    } else {
      defaults.set(all, forKey: defaultsKey)
    }
  }

  static func name(_ color: String) -> String {
    switch color {
    case "red": String(localized: "Red")
    case "orange": String(localized: "Orange")
    case "yellow": String(localized: "Yellow")
    case "green": String(localized: "Green")
    case "cyan": String(localized: "Cyan")
    case "blue": String(localized: "Blue")
    case "purple": String(localized: "Purple")
    case "pink": String(localized: "Pink")
    default: color.capitalized
    }
  }
}

nonisolated extension OpenCodeProject {
  func colored(_ color: String?) -> OpenCodeProject {
    guard let color, color != icon?.color else { return self }
    var project = self
    var icon = project.icon ?? OpenCodeProjectIcon()
    icon.color = color
    project.icon = icon
    return project
  }
}

nonisolated final class ProjectColors: Observable, Sendable {
  private static let shared = ProjectColors(defaults: .standard)

  private let state: Mutex<[String: String]>
  private let registrar = ObservationRegistrar()
  private nonisolated(unsafe) let defaults: UserDefaults?

  init(defaults: UserDefaults?) {
    self.defaults = defaults
    state = Mutex(defaults.map { ProjectColorChoice.stored(defaults: $0) } ?? [:])
  }

  private var stored: [String: String] {
    registrar.access(self, keyPath: \.stored)
    return state.withLock { $0 }
  }

  func choices(server: String) -> [String: String] {
    ProjectColorChoice.choices(server: server, in: stored)
  }

  func choice(project: String, server: String) -> String? {
    stored[ProjectColorChoice.key(project: project, server: server)].flatMap {
      ProjectColorChoice.palette.contains($0) ? $0 : nil
    }
  }

  func set(_ color: String?, project: String, server: String) {
    registrar.withMutation(of: self, keyPath: \.stored) {
      let all = state.withLock { current in
        current = ProjectColorChoice.setting(color, project: project, server: server, in: current)
        return current
      }
      if let defaults { ProjectColorChoice.store(all, defaults: defaults) }
    }
  }
}

nonisolated extension ProjectColors: DependencyKey {
  static let liveValue = ProjectColors.shared
  static var testValue: ProjectColors { ProjectColors(defaults: nil) }
}

extension DependencyValues {
  nonisolated var projectColors: ProjectColors {
    get { self[ProjectColors.self] }
    set { self[ProjectColors.self] = newValue }
  }
}

extension EnvironmentValues {
  @Entry var projectColors: ProjectColors = .liveValue
}

enum ProjectColorMenu {
  static func make(choice: String?, automatic: String?, pick: @escaping (String?) -> Void) -> UIMenu {
    let auto = UIAction(
      title: String(localized: "Automatic"),
      image: swatch(automatic),
      state: choice == nil ? .on : .off
    ) { _ in pick(nil) }
    let colors = ProjectColorChoice.palette.map { color in
      UIAction(
        title: ProjectColorChoice.name(color),
        image: swatch(color),
        state: choice == color ? .on : .off
      ) { _ in pick(color) }
    }
    return UIMenu(
      title: String(localized: "Color"),
      image: UIImage(systemName: "paintpalette"),
      children: [
        UIMenu(options: .displayInline, children: [auto]),
        UIMenu(options: .displayInline, children: colors),
      ]
    )
  }

  private static func swatch(_ color: String?) -> UIImage? {
    guard let tint = DrawerProjectHeader.tint(for: color) else { return UIImage(systemName: "circle.dashed") }
    return UIImage(systemName: "circle.fill")?.withTintColor(tint, renderingMode: .alwaysOriginal)
  }
}
