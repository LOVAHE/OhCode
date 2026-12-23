#if DEBUG
import SwiftUI
import UIKit

@MainActor
enum ComposerKeyboardTrace {
  static let enabled = ProcessInfo.processInfo.arguments.contains("-lab-keyboard-morph")
  static func install() {
    guard enabled else { return }
    _ = observers
  }

  static func expanded(_ expanded: Bool) {
    ComposerExpandTrace.shared.begin(expanded ? "expand" : "collapse")
  }

  private static let observers: Void = {
    LabDarwinNotifications.observe(["ai.opencode.lab.keyboard-morph.reverse"]) { raw in
      switch raw.components(separatedBy: ".").last {
      case "reverse":
        Task { @MainActor in
          guard let input = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).compactMap({ findInput(in: $0) }).first else { return }
          for index in 0..<8 {
            if index.isMultiple(of: 2) { input.becomeFirstResponder() } else { input.resignFirstResponder() }
            try? await Task.sleep(for: .milliseconds(120))
          }
        }
      default: break
      }
    }
  }()

  private static func findInput(in view: UIView) -> ImagePasteTextView? {
    if let input = view as? ImagePasteTextView, input.isReachable(ignoringFade: false) { return input }
    for child in view.subviews {
      if let input = findInput(in: child) { return input }
    }
    return nil
  }
}
#endif
