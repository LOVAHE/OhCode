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
  case chat
  case usage
  case settings

  var title: String {
    switch self {
    case .chat: "Chat"
    case .usage: "Usage"
    case .settings: "Settings"
    }
  }

  var searchPlaceholder: String {
    switch self {
    case .chat: "Message"
    case .usage: "Search Models"
    case .settings: "Search Settings"
    }
  }

  var symbol: String {
    switch self {
    case .chat: "bubble.left"
    case .usage: "chart.bar"
    case .settings: "gearshape"
    }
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
