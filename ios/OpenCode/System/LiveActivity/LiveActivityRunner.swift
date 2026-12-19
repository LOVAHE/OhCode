import ActivityKit
import Foundation

enum LiveActivities {
  /// An activity's `ActivityState`.
  nonisolated enum State: String, Sendable {
    case pending, active, stale, ended, dismissed

    /// False once it ended or the user dismissed it.
    var isShowing: Bool { self == .pending || self == .active || self == .stale }
  }

  /// The activity reads as ended if the app stops refreshing it this long.
  nonisolated static let staleInterval: TimeInterval = 15 * 60
  nonisolated static let heartbeatInterval: Duration = .seconds(5 * 60)

  nonisolated static func describe(_ error: any Error) -> String {
    if let error = error as? ActivityAuthorizationError { return "ActivityAuthorizationError.\(error)" }
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }

  nonisolated static func staleDate() -> Date {
    Date().addingTimeInterval(staleInterval)
  }
}

/// Serializes Live Activity requests and runs the 5-minute stale-date
/// heartbeat while an activity is showing.
@MainActor
final class LiveActivityRunner {
  private let clock: any Clock<Duration>
  private var heartbeat: Task<Void, Never>?
  private var tail: Task<Void, Never>?

  var isHeartbeating: Bool { heartbeat != nil }

  init(clock: any Clock<Duration> = ContinuousClock()) {
    self.clock = clock
  }

  func enqueue(_ step: @escaping @MainActor () async -> Void) async {
    let previous = tail
    let task = Task {
      await previous?.value
      await step()
    }
    tail = task
    await task.value
  }

  func startHeartbeat(refresh: @escaping @MainActor () async -> Void) {
    guard heartbeat == nil else { return }
    let clock = clock
    heartbeat = Task { [weak self] in
      while !Task.isCancelled {
        try? await clock.sleep(for: LiveActivities.heartbeatInterval)
        guard !Task.isCancelled, let self else { return }
        PerfRecording.fire("liveActivity.heartbeat")
        await self.enqueue(refresh)
      }
    }
  }

  func stopHeartbeat() {
    heartbeat?.cancel()
    heartbeat = nil
  }
}

nonisolated extension LiveActivities.State {
  init(_ state: ActivityState) {
    switch state {
    case .active: self = .active
    case .stale: self = .stale
    case .ended: self = .ended
    case .dismissed: self = .dismissed
    default: self = .pending
    }
  }
}

extension Activity where Attributes.ContentState: Sendable {
  nonisolated static func find(id: String) -> Activity<Attributes>? {
    activities.first { $0.id == id }
  }

  nonisolated static func state(id: String) -> LiveActivities.State? {
    find(id: id).map { LiveActivities.State($0.activityState) }
  }

  nonisolated static func isShowing(id: String) -> Bool {
    state(id: id)?.isShowing == true
  }

  nonisolated static func request(
    _ attributes: Attributes,
    _ content: Attributes.ContentState,
    staleDate: Date = LiveActivities.staleDate()
  ) throws -> String {
    try request(attributes: attributes, content: ActivityContent(state: content, staleDate: staleDate), pushType: nil).id
  }

  nonisolated static func update(
    id: String,
    _ content: Attributes.ContentState,
    staleDate: Date = LiveActivities.staleDate()
  ) async {
    await find(id: id)?.update(ActivityContent(state: content, staleDate: staleDate))
  }

  /// Updates the activity if it still shows, with one look-up; false when
  /// it's gone or ending.
  nonisolated static func updateIfShowing(
    id: String,
    _ content: Attributes.ContentState,
    staleDate: Date = LiveActivities.staleDate()
  ) async -> Bool {
    guard let activity = find(id: id), LiveActivities.State(activity.activityState).isShowing else { return false }
    await activity.update(ActivityContent(state: content, staleDate: staleDate))
    return true
  }

  nonisolated static func end(id: String, _ content: Attributes.ContentState) async {
    await find(id: id)?.end(ActivityContent(state: content, staleDate: nil), dismissalPolicy: .immediate)
  }
}
