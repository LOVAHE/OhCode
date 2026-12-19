import Foundation
import UIKit

/// One Home Screen quick action. iOS shows at most four: the static New
/// Session (Info.plist), then the most recent sessions to fill the rest.
nonisolated struct SystemQuickAction: Equatable, Sendable {
  static let limit = 4
  /// New Session is declared in Info.plist, so it shows before first launch.
  static let staticCount = 1

  enum Kind: String, Sendable {
    case newSession = "ai.opencode.mobilecode.new-session"
    case openSession = "ai.opencode.mobilecode.open-session"
  }

  var kind: Kind
  var title: String
  var subtitle: String?
  var systemImage: String
  var serverKey: String?
  var sessionID: String?

  /// The dynamic items for the server on screen.
  static func items(for server: SessionDirectory.Server?) -> [Self] {
    guard let server else { return [] }
    return server.sessions.prefix(limit - staticCount).map { session in
      Self(kind: .openSession, title: session.title, subtitle: session.projectName, systemImage: "bubble.left", serverKey: server.key, sessionID: session.id)
    }
  }

  var action: SystemAction? {
    switch kind {
    case .newSession: SystemAction(serverKey: serverKey, destination: .draft(projectID: nil))
    case .openSession: sessionID.map { SystemAction(serverKey: serverKey, destination: .session($0)) }
    }
  }

  var userInfo: [String: String] {
    var info: [String: String] = [:]
    info["server"] = serverKey
    info["session"] = sessionID
    return info
  }

  /// Reads a tapped item back, static or dynamic.
  static func action(type: String, userInfo: [String: Any]?) -> SystemAction? {
    guard let kind = Kind(rawValue: type) else { return nil }
    return Self(
      kind: kind, title: "", systemImage: "",
      serverKey: userInfo?["server"] as? String,
      sessionID: userInfo?["session"] as? String
    ).action
  }
}

extension UIApplicationShortcutItem {
  convenience init(_ item: SystemQuickAction) {
    self.init(
      type: item.kind.rawValue,
      localizedTitle: item.title,
      localizedSubtitle: item.subtitle,
      icon: UIApplicationShortcutIcon(systemImageName: item.systemImage),
      userInfo: item.userInfo as [String: NSSecureCoding]
    )
  }

  var systemAction: SystemAction? {
    SystemQuickAction.action(type: type, userInfo: userInfo)
  }
}

/// Receives quick actions while the app is running; a cold launch's arrives
/// in `AppDelegate.application(_:configurationForConnecting:options:)`.
final class SystemSceneDelegate: UIResponder, UIWindowSceneDelegate {
  func windowScene(
    _ windowScene: UIWindowScene,
    performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    guard let action = shortcutItem.systemAction else { return completionHandler(false) }
    SystemActionInbox.shared.post(action)
    completionHandler(true)
  }
}
