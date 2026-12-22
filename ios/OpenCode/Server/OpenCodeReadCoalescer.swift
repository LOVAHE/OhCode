import ComposableArchitecture
import Foundation
import Synchronization

nonisolated final class OpenCodeReadCoalescer: Sendable {
  static let window: Duration = .seconds(3)
  private static let readLimit = 128

  typealias Outcome = Result<OpenCodeClient.MeasuredResponse, OpenCodeClientError>

  nonisolated struct Key: Hashable, Sendable {
    var serverID: String
    var target: String
  }

  private struct Read {
    var id: UUID
    var epoch: Int
    var task: Task<Outcome, Never>
    var waiters: Int
    var answeredAt: ContinuousClock.Instant?
    var answer: OpenCodeClient.MeasuredResponse?
  }

  private struct Server {
    var epoch = 0
    var reads: [String: Read] = [:]
  }

  let isEnabled: Bool
  private let now: @Sendable () -> ContinuousClock.Instant
  private let state = Mutex<[String: Server]>([:])

  init(isEnabled: Bool = true, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
    self.isEnabled = isEnabled
    self.now = now
  }

  static func canReuseAnswer(for path: String) -> Bool {
    path != "/api/session/active"
      && path != "/api/form"
      && path != "/api/permission/request"
      && !(path.hasPrefix("/api/session/") && path.hasSuffix("/inbox"))
  }

  private static func targetPath(_ target: String) -> Substring {
    target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? target[...]
  }

  private static func matchesPrefix(_ path: Substring, _ prefix: String) -> Bool {
    path == prefix || (path.hasPrefix(prefix) && path.dropFirst(prefix.count).first == "/")
  }

  func invalidate(serverID: String) {
    guard isEnabled else { return }
    state.withLock { servers in
      guard servers[serverID] != nil else { return }
      servers[serverID]?.epoch += 1
      servers[serverID]?.reads = [:]
    }
  }

  func invalidate(serverID: String, matching predicate: (String) -> Bool) {
    guard isEnabled else { return }
    state.withLock { servers in
      guard var server = servers[serverID], !server.reads.isEmpty else { return }
      var changed = false
      for target in Array(server.reads.keys) where predicate(target) {
        server.reads[target] = nil
        changed = true
      }
      if changed { servers[serverID] = server }
    }
  }

  func invalidateMutation(serverID: String, method: String, path: String) {
    if method == "POST", path.hasPrefix("/api/session/"), path.hasSuffix("/view") {
      let rest = path.dropFirst("/api/session/".count).dropLast("/view".count)
      if !rest.isEmpty, !rest.contains("/") {
        let sessionPath = "/api/session/\(rest)"
        invalidate(serverID: serverID) { target in
          let path = Self.targetPath(target)
          return path == "/api/session" || path == sessionPath
        }
        return
      }
    }
    invalidate(serverID: serverID)
  }

  func observe(_ event: OpenCodeServerEvent, serverID: String) {
    guard isEnabled else { return }
    switch event {
    case .connected:
      invalidate(serverID: serverID)
    case let .contentBatch(sessionID, events):
      let affectsMessages = events.contains { event in
        switch event {
        case .reasoningStarted, .reasoningDelta, .reasoningEnded: false
        default: true
        }
      }
      guard affectsMessages else { return }
      let prefix = "/api/session/\(sessionID)/message"
      invalidate(serverID: serverID) { Self.matchesPrefix(Self.targetPath($0), prefix) }
    case let .messageInvalidated(sessionID):
      let sessionPrefix = "/api/session/\(sessionID)"
      invalidate(serverID: serverID) { Self.matchesPrefix(Self.targetPath($0), sessionPrefix) }
    case let .revertChanged(sessionID, _, _):
      let sessionPrefix = "/api/session/\(sessionID)"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == "/api/session" || path == "/api/session/children" || Self.matchesPrefix(path, sessionPrefix)
      }
    case let .sessionViewChanged(sessionID, _):
      let sessionPath = "/api/session/\(sessionID)"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == "/api/session" || path == sessionPath
      }
    case let .sessionRenamed(sessionID, _), let .sessionArchiveChanged(sessionID, _):
      let sessionPath = "/api/session/\(sessionID)"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == "/api/session" || path == "/api/session/children" || path == sessionPath
      }
    case let .sessionMoved(sessionID, _):
      let sessionPrefix = "/api/session/\(sessionID)"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == "/api/session"
          || path == "/api/session/children"
          || Self.matchesPrefix(path, sessionPrefix)
          || Self.matchesPrefix(path, "/api/shell")
          || Self.matchesPrefix(path, "/api/form")
          || Self.matchesPrefix(path, "/api/permission/request")
      }
    case let .sessionCreated(sessionID, _), let .sessionDeleted(sessionID):
      let sessionPrefix = "/api/session/\(sessionID)"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == "/api/session"
          || path == "/api/session/children"
          || path == "/api/session/active"
          || Self.matchesPrefix(path, sessionPrefix)
      }
    case let .executionStarted(sessionID):
      let messagePrefix = "/api/session/\(sessionID)/message"
      let inboxPath = "/api/session/\(sessionID)/inbox"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == "/api/session"
          || path == "/api/session/active"
          || path == "/api/session/children"
          || path == inboxPath
          || Self.matchesPrefix(path, messagePrefix)
      }
    case let .executionEnded(sessionID):
      let sessionPrefix = "/api/session/\(sessionID)"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == "/api/session"
          || path == "/api/session/active"
          || path == "/api/session/children"
          || Self.matchesPrefix(path, sessionPrefix)
      }
    case let .inputQueueChanged(sessionID, _):
      let inboxPath = "/api/session/\(sessionID)/inbox"
      let messagePrefix = "/api/session/\(sessionID)/message"
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return path == inboxPath || Self.matchesPrefix(path, messagePrefix)
      }
    case let .inputEnqueued(sessionID, _), let .inputCancelled(sessionID, _):
      let inboxPath = "/api/session/\(sessionID)/inbox"
      invalidate(serverID: serverID) { Self.targetPath($0) == inboxPath }
    case .intentUpdated, .jobLinesUpdated:
      return
    case .attentionChanged:
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return Self.matchesPrefix(path, "/api/form") || Self.matchesPrefix(path, "/api/permission/request")
      }
    case .shellStarted, .shellEnded:
      invalidate(serverID: serverID) { Self.matchesPrefix(Self.targetPath($0), "/api/shell") }
    case .jobUpdated:
      invalidate(serverID: serverID) { Self.matchesPrefix(Self.targetPath($0), "/api/experimental/job") }
    case .projectUpdated:
      invalidate(serverID: serverID) { Self.matchesPrefix(Self.targetPath($0), "/api/project") }
    case .catalogChanged:
      invalidate(serverID: serverID) { target in
        let path = Self.targetPath(target)
        return Self.matchesPrefix(path, "/api/model")
          || Self.matchesPrefix(path, "/api/provider")
          || Self.matchesPrefix(path, "/api/config")
          || Self.matchesPrefix(path, "/api/agent")
      }
    }
  }

  func read(
    _ key: Key,
    reusesAnswers: Bool,
    _ operation: @escaping @Sendable () async -> Outcome
  ) async -> Outcome {
    guard isEnabled else { return await operation() }
    let asked = now()
    enum Plan: Sendable {
      case answered(OpenCodeClient.MeasuredResponse)
      case wait(UUID, Task<Outcome, Never>)
    }
    let plan = state.withLock { servers -> Plan in
      var server = servers[key.serverID] ?? Server()
      if let read = server.reads[key.target], read.epoch == server.epoch {
        if let answer = read.answer, let answeredAt = read.answeredAt {
          if reusesAnswers, answeredAt.duration(to: asked) < Self.window { return .answered(answer) }
        } else {
          server.reads[key.target]?.waiters += 1
          servers[key.serverID] = server
          return .wait(read.id, read.task)
        }
      }
      if server.reads.count >= Self.readLimit {
        server.reads = server.reads.filter { $0.value.answer == nil }
      }
      let id = UUID()
      let epoch = server.epoch
      let task = Task { [self] in
        let outcome = await operation()
        finish(key, id: id, outcome: outcome)
        return outcome
      }
      server.reads[key.target] = Read(id: id, epoch: epoch, task: task, waiters: 1)
      servers[key.serverID] = server
      return .wait(id, task)
    }
    switch plan {
    case let .answered(answer):
      return .success(answer)
    case let .wait(id, task):
      return await withTaskCancellationHandler {
        await task.value
      } onCancel: {
        leave(key, id: id)
      }
    }
  }

  private func finish(_ key: Key, id: UUID, outcome: Outcome) {
    let answeredAt = now()
    state.withLock { servers in
      guard servers[key.serverID]?.reads[key.target]?.id == id else { return }
      guard case let .success(answer) = outcome else {
        servers[key.serverID]?.reads[key.target] = nil
        return
      }
      servers[key.serverID]?.reads[key.target]?.answer = answer
      servers[key.serverID]?.reads[key.target]?.answeredAt = answeredAt
    }
  }

  private func leave(_ key: Key, id: UUID) {
    let abandoned = state.withLock { servers -> Task<Outcome, Never>? in
      guard var read = servers[key.serverID]?.reads[key.target], read.id == id, read.answer == nil else { return nil }
      read.waiters -= 1
      guard read.waiters == 0 else {
        servers[key.serverID]?.reads[key.target] = read
        return nil
      }
      servers[key.serverID]?.reads[key.target] = nil
      return read.task
    }
    abandoned?.cancel()
  }
}

nonisolated extension OpenCodeReadCoalescer: DependencyKey {
  private static let shared = OpenCodeReadCoalescer()
  static var liveValue: OpenCodeReadCoalescer { shared }
  static var testValue: OpenCodeReadCoalescer { OpenCodeReadCoalescer(isEnabled: false) }
}

nonisolated extension DependencyValues {
  var readCoalescer: OpenCodeReadCoalescer {
    get { self[OpenCodeReadCoalescer.self] }
    set { self[OpenCodeReadCoalescer.self] = newValue }
  }
}
