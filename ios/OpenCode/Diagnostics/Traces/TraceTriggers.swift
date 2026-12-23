import UIKit

enum WindowSnapshot {
  /// The window in use: with several iPad windows, the one last touched
  /// (`ActiveScene`); otherwise the app's key window.
  static var keyWindow: UIWindow? {
    ActiveScene.window(
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
        .first(where: \.isKeyWindow)
    )
  }
}
