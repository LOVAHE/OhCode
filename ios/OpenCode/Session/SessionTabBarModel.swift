import CoreGraphics
import Sharing

nonisolated enum SessionNavigationStyle: String, CaseIterable, Identifiable, Sendable {
  case tabBar = "tab-bar"
  case classic

  var id: String { rawValue }

  var title: String {
    switch self {
    case .tabBar: "Tabs"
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
    case .usage: selected ? "chart.bar.fill" : "chart.bar"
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
  static func selected(page: SessionTabBarTab, isDraft: Bool) -> SessionTabBarTab? {
    page == .newSession && !isDraft ? nil : page
  }

  static func index(at x: CGFloat, width: CGFloat, count: Int) -> Int {
    guard width > 0, count > 0 else { return 0 }
    return min(max(Int(x / (width / CGFloat(count))), 0), count - 1)
  }
}

nonisolated enum SessionSearchScope: String, CaseIterable, Identifiable, Sendable {
  case sessions
  case messages
  case projects

  var id: String { rawValue }

  var title: String {
    switch self {
    case .sessions: "Sessions"
    case .messages: "Messages"
    case .projects: "Projects"
    }
  }
}

nonisolated struct SessionTabBarCollapse: Equatable, Sendable {
  static let travel: CGFloat = 24
  static let showsWithin: CGFloat = 8
  static let hidesBeyond: CGFloat = 64

  private(set) var isHidden = false
  private var run: CGFloat = 0
  private var lastDistance: CGFloat?

  @discardableResult
  mutating func scrolled(distanceFromBottom distance: CGFloat) -> Bool {
    let delta = lastDistance.map { distance - $0 } ?? 0
    lastDistance = distance
    if distance <= Self.showsWithin {
      run = 0
      isHidden = false
      return isHidden
    }
    guard delta != 0 else { return isHidden }
    if run != 0, (delta > 0) != (run > 0) { run = 0 }
    run += delta
    if run >= Self.travel, distance > Self.hidesBeyond {
      isHidden = true
    } else if run <= -Self.travel {
      isHidden = false
    }
    return isHidden
  }
}
