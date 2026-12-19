import ActivityKit
import Foundation
import Synchronization

extension Activity {
  nonisolated static func endAll() async {
    for activity in activities {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }
}

/// Carries Live Activity button taps from the intents (which run in the app's
/// process) to whichever part of the app is listening. Compiled into the app
/// and the widget extension.
nonisolated final class LiveActivityCommands<Command: Sendable>: Sendable {
  private let continuations = Mutex<[UUID: AsyncStream<Command>.Continuation]>([:])
  private let endActivities: @Sendable () async -> Void

  init(endActivities: @escaping @Sendable () async -> Void = {}) {
    self.endActivities = endActivities
  }

  /// False when nothing is listening.
  @discardableResult
  func send(_ command: Command) -> Bool {
    let listeners = continuations.withLock { Array($0.values) }
    for continuation in listeners {
      continuation.yield(command)
    }
    return !listeners.isEmpty
  }

  /// A button tap: it reaches the listener, or, with nothing to reach (the app
  /// was relaunched or left Home), the activity it came from is ended.
  func perform(_ command: Command) async {
    guard !send(command) else { return }
    await endActivities()
  }

  /// Each caller gets its own stream; every live stream receives every command.
  func stream() -> AsyncStream<Command> {
    let (stream, continuation) = AsyncStream<Command>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let id = UUID()
    continuations.withLock { $0[id] = continuation }
    continuation.onTermination = { [weak self] _ in
      _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
    }
    return stream
  }
}
