import CoreGraphics
import Sharing

nonisolated enum SessionNavigationStyle: String, CaseIterable, Identifiable, Sendable {
  case tabBar = "tab-bar"
  case classic

  var id: String { rawValue }

  var title: String {
    switch self {
    case .tabBar: "Tab Bar"
    case .classic: "Classic"
    }
  }

  var showsTabBar: Bool { self == .tabBar }
}

extension SharedKey where Self == AppStorageKey<SessionNavigationStyle>.Default {
  nonisolated static var sessionNavigationStyle: Self {
    Self[.appStorage("session-navigation-style"), default: .tabBar]
  }
}

nonisolated enum SessionTabBarTab: Hashable, CaseIterable, Sendable {
  case newSession
  case usage
  case settings

  var title: String {
    switch self {
    case .newSession: "New Session"
    case .usage: "Usage"
    case .settings: "Settings"
    }
  }

  func symbol(selected: Bool) -> String {
    switch self {
    case .newSession: "square.and.pencil"
    case .usage: "gauge.with.dots.needle.50percent"
    case .settings: selected ? "gearshape.fill" : "gearshape"
    }
  }

  var identifier: String {
    switch self {
    case .newSession: "session-tab-new-session"
    case .usage: "session-tab-usage"
    case .settings: "session-tab-settings"
    }
  }
}

nonisolated enum SessionTabBarSelection {
  static func selected(isDraft: Bool, isUsageShown: Bool, isSettingsShown: Bool) -> SessionTabBarTab? {
    if isSettingsShown { return .settings }
    if isUsageShown { return .usage }
    return isDraft ? .newSession : nil
  }
}

nonisolated struct SessionTabBarCollapse: Equatable, Sendable {
  static let travel: CGFloat = 24
  static let expandsWithin: CGFloat = 8
  static let minimizesBeyond: CGFloat = 64

  private(set) var isMinimized = false
  private var run: CGFloat = 0

  @discardableResult
  mutating func scrolled(by delta: CGFloat, distanceFromBottom: CGFloat) -> Bool {
    if distanceFromBottom <= Self.expandsWithin {
      run = 0
      isMinimized = false
      return isMinimized
    }
    guard delta != 0 else { return isMinimized }
    if run != 0, (delta > 0) != (run > 0) { run = 0 }
    run += delta
    if run >= Self.travel, distanceFromBottom > Self.minimizesBeyond {
      isMinimized = true
    } else if run <= -Self.travel {
      isMinimized = false
    }
    return isMinimized
  }
}
