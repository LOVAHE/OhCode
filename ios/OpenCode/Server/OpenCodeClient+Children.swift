import ComposableArchitecture
import Foundation
import Synchronization

nonisolated final class OpenCodeChildListings: Sendable {
  static let batchLimit = 200
  static let batchQueryBudget = 6_000
  static let coalescingWindow: Duration = .seconds(1)
  static let listingLifetime: Duration = .seconds(300)
  static let unsupportedRetryInterval: Duration = .seconds(3_600)
  private static let indexLimit = 4_096

  typealias WalkResult = Result<[OpenCodeSession], OpenCodeClientError>

  private struct Listing {
    var parentUpdatedAt: Date
    var children: [OpenCodeSession]
    var storedAt: ContinuousClock.Instant
  }

  private struct Server {
    var connected = false
    var sequence = 0
    var clearedAt = 0
    var invalidatedAt: [String: Int] = [:]
    var listings: [String: Listing] = [:]
    var parents: [String: String] = [:]
    var batchUnsupportedAt: ContinuousClock.Instant?
  }

  private struct WalkKey: Hashable {
    var server: String
    var root: String
  }

  private struct Walk {
    var key: WalkKey
    var startedAt: ContinuousClock.Instant
    var sequence: Int
    var task: Task<WalkResult, Never>
    var waiters: Int
  }

  private struct State {
    var servers: [String: Server] = [:]
    var walks: [UUID: Walk] = [:]
    var joinable: [WalkKey: UUID] = [:]
  }

  private let state = Mutex(State())

  func observe(_ event: OpenCodeServerEvent, serverID: String) {
    switch event {
    case .connected:
      update(serverID) { server in
        server.sequence += 1
        server.connected = true
        server.clearedAt = server.sequence
        server.invalidatedAt = [:]
        server.listings = [:]
      }
    case let .sessionCreated(_, parentID?):
      invalidate(serverID, listingsOf: [parentID], listingsContaining: [])
    case let .sessionDeleted(sessionID):
      invalidate(serverID, listingsOf: [sessionID], listingsContaining: [sessionID])
    case let .sessionRenamed(sessionID, _),
         let .sessionMoved(sessionID, _),
         let .sessionArchiveChanged(sessionID, _),
         let .revertChanged(sessionID, _, _),
         let .executionStarted(sessionID),
         let .executionEnded(sessionID):
      invalidate(serverID, listingsOf: [], listingsContaining: [sessionID])
    default:
      return
    }
  }

  private func update(_ serverID: String, _ body: (inout Server) -> Void) {
    state.withLock { state in body(&state.servers[serverID, default: Server()]) }
  }

  private func invalidate(_ serverID: String, listingsOf parents: [String], listingsContaining sessions: [String]) {
    update(serverID) { server in
      server.sequence += 1
      let targets = parents + sessions.compactMap { server.parents[$0] }
      for target in targets {
        server.listings[target] = nil
        server.invalidatedAt[target] = server.sequence
      }
      if server.invalidatedAt.count > Self.indexLimit {
        server.invalidatedAt = [:]
        server.clearedAt = server.sequence
        server.listings = [:]
      }
    }
  }

  func sequence(serverID: String) -> Int {
    state.withLock { $0.servers[serverID]?.sequence ?? 0 }
  }

  func children(of parentID: String, updatedAt: Date, serverID: String, streamIsLive: Bool) -> [OpenCodeSession]? {
    guard streamIsLive else { return nil }
    let now = ContinuousClock.now
    return state.withLock { state in
      guard let server = state.servers[serverID], server.connected,
            let listing = server.listings[parentID],
            listing.parentUpdatedAt == updatedAt,
            listing.storedAt.duration(to: now) < Self.listingLifetime else { return nil }
      return listing.children
    }
  }

  func store(
    _ children: [OpenCodeSession], of parentID: String, parentUpdatedAt: Date, since sequence: Int, serverID: String
  ) {
    let now = ContinuousClock.now
    update(serverID) { server in
      for child in children { server.parents[child.id] = parentID }
      if max(server.clearedAt, server.invalidatedAt[parentID] ?? 0) <= sequence {
        server.listings[parentID] = Listing(parentUpdatedAt: parentUpdatedAt, children: children, storedAt: now)
      }
      if server.parents.count > Self.indexLimit {
        server.parents = [:]
        server.listings = [:]
      }
    }
  }

  func batchIsSupported(serverID: String) -> Bool {
    let now = ContinuousClock.now
    return state.withLock { state in
      guard let since = state.servers[serverID]?.batchUnsupportedAt else { return true }
      return since.duration(to: now) >= Self.unsupportedRetryInterval
    }
  }

  func noteBatchUnsupported(serverID: String) {
    let now = ContinuousClock.now
    update(serverID) { $0.batchUnsupportedAt = now }
  }

  static func meansUnsupported(_ error: OpenCodeClientError) -> Bool {
    guard let status = error.statusCode else { return false }
    return [400, 404, 405, 501].contains(status)
  }

  static func requestChunks(_ parents: [OpenCodeSession]) -> [[OpenCodeSession]] {
    var chunks: [[OpenCodeSession]] = []
    var current: [OpenCodeSession] = []
    var bytes = 0
    for parent in parents {
      let cost = parent.id.utf8.count + 10
      if !current.isEmpty, current.count == batchLimit || bytes + cost > batchQueryBudget {
        chunks.append(current)
        current = []
        bytes = 0
      }
      current.append(parent)
      bytes += cost
    }
    if !current.isEmpty { chunks.append(current) }
    return chunks
  }

  nonisolated struct Ticket: Sendable {
    fileprivate let id: UUID
    fileprivate let task: Task<WalkResult, Never>
    fileprivate let owner: OpenCodeChildListings

    var value: WalkResult {
      get async {
        await withTaskCancellationHandler {
          await task.value
        } onCancel: {
          owner.leave(id)
        }
      }
    }
  }

  func walk(
    serverID: String, rootID: String, _ operation: @escaping @Sendable () async -> WalkResult
  ) async -> WalkResult {
    await join(serverID: serverID, rootID: rootID, operation).value
  }

  func join(
    serverID: String, rootID: String, _ operation: @escaping @Sendable () async -> WalkResult
  ) -> Ticket {
    let key = WalkKey(server: serverID, root: rootID)
    let now = ContinuousClock.now
    let (id, task) = state.withLock { state -> (UUID, Task<WalkResult, Never>) in
      let sequence = state.servers[serverID]?.sequence ?? 0
      if let id = state.joinable[key], var walk = state.walks[id],
         walk.sequence == sequence, walk.startedAt.duration(to: now) < Self.coalescingWindow {
        walk.waiters += 1
        state.walks[id] = walk
        return (id, walk.task)
      }
      let id = UUID()
      let task = Task { [self] in
        let result = await operation()
        finish(id)
        return result
      }
      state.walks[id] = Walk(key: key, startedAt: now, sequence: sequence, task: task, waiters: 1)
      state.joinable[key] = id
      return (id, task)
    }
    return Ticket(id: id, task: task, owner: self)
  }

  private func finish(_ id: UUID) {
    state.withLock { state in
      guard let walk = state.walks.removeValue(forKey: id) else { return }
      if state.joinable[walk.key] == id { state.joinable[walk.key] = nil }
    }
  }

  fileprivate func leave(_ id: UUID) {
    let abandoned = state.withLock { state -> Task<WalkResult, Never>? in
      guard var walk = state.walks[id] else { return nil }
      walk.waiters -= 1
      guard walk.waiters == 0 else {
        state.walks[id] = walk
        return nil
      }
      state.walks[id] = nil
      if state.joinable[walk.key] == id { state.joinable[walk.key] = nil }
      return walk.task
    }
    abandoned?.cancel()
  }
}

nonisolated extension OpenCodeChildListings: DependencyKey {
  private static let shared = OpenCodeChildListings()
  static var liveValue: OpenCodeChildListings { shared }
  static var testValue: OpenCodeChildListings { OpenCodeChildListings() }
}

nonisolated extension DependencyValues {
  var childListings: OpenCodeChildListings {
    get { self[OpenCodeChildListings.self] }
    set { self[OpenCodeChildListings.self] = newValue }
  }
}
