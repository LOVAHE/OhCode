import UIKit
import UserNotifications

/// The notification center calls these on the main thread and its completion
/// handlers must be called there too: a `nonisolated async` variant finishes
/// on a background executor and UIKit aborts the launch (TestFlight 169).
final class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  /// A quick action that launched the app arrives here; one tapped while it
  /// runs reaches `SystemSceneDelegate`.
  func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    if let action = options.shortcutItem?.systemAction {
      SystemActionInbox.shared.post(action)
    }
    // A window opened on a session (Multiple Windows on iPad).
    SceneWindows.noteConnecting(options.userActivities)
    let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    configuration.delegateClass = SystemSceneDelegate.self
    return configuration
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    defer { completionHandler() }
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
    // An earlier share sheet's "sent" notification opens the session it sent
    // to, through the same router as links and quick actions.
    guard let share = ShareConversation.destination(in: response.notification.request.content.userInfo) else { return }
    SystemActionInbox.shared.post(SystemAction(serverKey: share.serverKey, destination: .session(share.sessionID)))
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .sound, .list])
  }
}
