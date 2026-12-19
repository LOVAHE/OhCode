import Foundation

nonisolated enum PerfScheduleSources {
  struct Rule: Sendable {
    var source: String
    var tokens: [String]
  }

  static let rules: [Rule] = [
    Rule(source: "session.watchdog", tokens: ["watchdogElapsed"]),
    Rule(source: "session.pendingRequestsPoll", tokens: ["pendingRequestsResponse"]),
    Rule(source: "session.inboxPoll", tokens: ["pendingInputsResponse"]),
    Rule(source: "session.billingPoll", tokens: ["billingResponse"]),
    Rule(source: "session.selectedTranscriptRead", tokens: ["selectedTranscriptResponse"]),
    Rule(source: "shell.outputPoll", tokens: ["shellOutput", "outputReceived"]),
    Rule(source: "shell.statusPoll", tokens: ["shellOutput", "statusReceived"]),
    Rule(source: "shell.pollFailed", tokens: ["shellOutput", "pollFailed"]),
    Rule(source: "drawer.usagePoll", tokens: ["usage", "loaded"]),
    Rule(source: "home.snapshotRefresh", tokens: ["snapshotRefreshed"]),
    Rule(source: "home.snapshotRefresh", tokens: ["homeResponse"]),
    Rule(source: "home.snapshotRetryBackoff", tokens: ["snapshotRetryRequested"]),
    Rule(source: "home.snapshotFailed", tokens: ["snapshotFailed"]),
    Rule(source: "home.transcriptPrefetch", tokens: ["transcriptPrefetched"]),
    Rule(source: "home.cachedTranscriptRefresh", tokens: ["cachedTranscriptRefreshed"]),
    Rule(source: "home.attentionRefresh", tokens: ["attentionRefreshed"]),
    Rule(source: "home.activeAncestry", tokens: ["activeAncestryResolved"]),
    Rule(source: "home.sessionActivityWait", tokens: ["sessionActivitySettled"]),
    Rule(source: "home.lastKnownActivityExpiry", tokens: ["lastKnownActivityExpired"]),
    Rule(source: "home.backgroundHoldEnded", tokens: ["backgroundHoldEnded"]),
    Rule(source: "reconnect.graceTimer", tokens: ["reconnectingGraceElapsed"]),
    Rule(source: "reconnect.offlineTimer", tokens: ["offlineGraceElapsed"]),
    Rule(source: "reconnect.streamFailed", tokens: ["eventStreamFailed"]),
    Rule(source: "reconnect.connectionLost", tokens: ["connectionLost"]),
    Rule(source: "reconnect.networkRerouted", tokens: ["networkRerouted"]),
    Rule(source: "reconnect.serverConnected", tokens: ["serverConnected"]),
    Rule(source: "app.serverSwitchTimeout", tokens: ["serverSwitchTimedOut"]),
    Rule(source: "notice.expiry", tokens: ["inAppNoticeExpired"]),
    Rule(source: "app.foregroundChange", tokens: ["foregroundChanged"]),
    Rule(source: "app.sceneBecameActive", tokens: ["sceneBecameActive"]),
    Rule(source: "app.sceneEnteredBackground", tokens: ["sceneEnteredBackground"]),
  ]

  private static let cache = PerfNameCache()

  static func source(forAction name: String) -> String? {
    cache.value(for: name) { name in
      let segments = name.split(separator: ".").map { $0.lowercased() }
      return rules.first { matches($0.tokens, segments) }?.source
    }
  }

  static func matches(_ tokens: [String], _ segments: [String]) -> Bool {
    var index = segments.startIndex
    for token in tokens {
      let token = token.lowercased()
      guard let found = segments[index...].firstIndex(where: { $0.contains(token) }) else { return false }
      index = segments.index(after: found)
    }
    return true
  }
}

nonisolated final class PerfNameCache: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String: String?] = [:]

  func value(for key: String, compute: (String) -> String?) -> String? {
    lock.lock()
    if let cached = values[key] {
      lock.unlock()
      return cached
    }
    lock.unlock()
    let value = compute(key)
    lock.lock()
    if values.count < 4_096 { values[key] = .some(value) }
    lock.unlock()
    return value
  }
}
