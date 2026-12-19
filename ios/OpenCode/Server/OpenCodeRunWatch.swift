import ComposableArchitecture
import Foundation
import Synchronization

nonisolated final class OpenCodeRunWatch: Sendable {
  nonisolated enum Outcome: Equatable, Sendable {
    case idle, streamLost
  }

  nonisolated struct Mark: Equatable, Sendable {
    var ends: Int
    var isRunning: Bool
  }

  private struct Waiter: Sendable {
    var sessionID: String
    var after: Int
    var continuation: CheckedContinuation<Outcome, Never>
  }

  private struct Server {
    var openStreams = 0
    var running: Set<String> = []
    var ends: [String: Int] = [:]
    var waiters: [UUID: Waiter] = [:]
  }

  private let state = Mutex<[String: Server]>([:])

  func streamOpened(serverID: String) {
    state.withLock { servers in
      servers[serverID, default: Server()].openStreams += 1
      servers[serverID]?.running = []
    }
  }

  func streamEnded(serverID: String) {
    let lost = state.withLock { servers -> [CheckedContinuation<Outcome, Never>] in
      guard var server = servers[serverID], server.openStreams > 0 else { return [] }
      server.openStreams -= 1
      guard server.openStreams == 0 else {
        servers[serverID] = server
        return []
      }
      server.running = []
      let lost = server.waiters.values.map(\.continuation)
      server.waiters = [:]
      servers[serverID] = server
      return lost
    }
    for continuation in lost { continuation.resume(returning: .streamLost) }
  }

  func observe(_ event: OpenCodeServerEvent, serverID: String) {
    switch event {
    case let .executionStarted(sessionID):
      state.withLock { servers in
        guard servers[serverID] != nil else { return }
        servers[serverID]?.running.insert(sessionID)
      }
    case let .executionEnded(sessionID):
      let idle = state.withLock { servers -> [CheckedContinuation<Outcome, Never>] in
        guard var server = servers[serverID] else { return [] }
        server.running.remove(sessionID)
        let ends = server.ends[sessionID, default: 0] + 1
        server.ends[sessionID] = ends
        let done = server.waiters.filter { $0.value.sessionID == sessionID && ends > $0.value.after }
        for id in done.keys { server.waiters[id] = nil }
        servers[serverID] = server
        return done.values.map(\.continuation)
      }
      for continuation in idle { continuation.resume(returning: .idle) }
    default:
      return
    }
  }

  func mark(serverID: String, sessionID: String) -> Mark? {
    state.withLock { servers in
      guard let server = servers[serverID], server.openStreams > 0 else { return nil }
      return Mark(ends: server.ends[sessionID] ?? 0, isRunning: server.running.contains(sessionID))
    }
  }

  func waitForEnd(serverID: String, sessionID: String, after mark: Mark) async -> Outcome {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let immediate = state.withLock { servers -> Outcome? in
          guard !Task.isCancelled, let server = servers[serverID], server.openStreams > 0 else { return .streamLost }
          if (server.ends[sessionID] ?? 0) > mark.ends, !server.running.contains(sessionID) { return .idle }
          servers[serverID]?.waiters[id] = Waiter(sessionID: sessionID, after: mark.ends, continuation: continuation)
          return nil
        }
        if let immediate { continuation.resume(returning: immediate) }
      }
    } onCancel: {
      let cancelled = state.withLock { servers in servers[serverID]?.waiters.removeValue(forKey: id) }
      cancelled?.continuation.resume(returning: .streamLost)
    }
  }
}

nonisolated extension OpenCodeRunWatch: DependencyKey {
  private static let shared = OpenCodeRunWatch()
  static var liveValue: OpenCodeRunWatch { shared }
  static var testValue: OpenCodeRunWatch { OpenCodeRunWatch() }
}

nonisolated extension DependencyValues {
  var runWatch: OpenCodeRunWatch {
    get { self[OpenCodeRunWatch.self] }
    set { self[OpenCodeRunWatch.self] = newValue }
  }
}
