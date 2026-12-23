import Foundation
import Sharing

#if APP_STORE
/// The App Store build has no Developer Mode: nothing uploads.
nonisolated enum DeveloperMode {
  static var isEnabled: Bool { false }
}
#else
nonisolated enum DeveloperMode {
  static var isEnabled: Bool {
    @Shared(.developerMode) var enabled
    return enabled
  }
}
#endif
