import Foundation
import Synchronization

nonisolated enum StreamHold {
  private static let deadline = Mutex(ContinuousClock.now)

  static func hold(for duration: Duration) {
    deadline.withLock { $0 = max($0, .now + duration) }
  }

  static func wait() async throws {
    let until = deadline.withLock { $0 }
    guard until > .now else { return }
    try await Task.sleep(until: until, clock: .continuous)
  }
}

extension TranscriptListViewController {
  func holdsForKeyboard(_ next: Configuration, jumpRequest: Int) -> Bool {
    guard keyboardMove != nil, hasLaidOutContent, !isShowingEmptyRow, jumpRequest == lastJumpRequest else { return false }
    var still = next
    still.entries = configuration.entries
    still.isRunning = configuration.isRunning
    still.hasPendingRequests = configuration.hasPendingRequests
    still.working = configuration.working
    still.subagents = configuration.subagents
    still.sessionLinks = configuration.sessionLinks
    still.deliveryNotes = configuration.deliveryNotes
    still.snapshotRevision = configuration.snapshotRevision
    return still == configuration
  }

  func applyKeyboardHeldConfiguration() {
    guard keyboardHeldConfiguration != nil else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, keyboardMove == nil, let held = keyboardHeldConfiguration else { return }
      update(
        configuration: held,
        composerHeight: targetComposerHeight,
        top: top,
        reduceMotion: reduceMotion,
        layoutTuning: layoutTuning,
        jumpRequest: lastJumpRequest
      )
    }
  }
}
