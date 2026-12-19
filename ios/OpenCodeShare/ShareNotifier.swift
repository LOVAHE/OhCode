import Foundation
import UserNotifications

/// The share sheet's local notifications. A share extension can't open its
/// app, so these take its place: tapping one opens OpenCode. They show only
/// when the person has allowed OpenCode's notifications.
enum ShareNotifier {
  static func isAllowed() async -> Bool {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    switch settings.authorizationStatus {
    case .authorized, .provisional, .ephemeral: return true
    default: return false
    }
  }

  /// When the app couldn't be opened from the sheet:
  /// tapping it opens the app, which finds the share waiting.
  static func continueInApp(title: String) async -> Bool {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = "Tap to continue in OhCode"
    return await post(content)
  }

  private static func post(_ content: UNMutableNotificationContent) async -> Bool {
    guard await isAllowed() else { return false }
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
    return true
  }
}
