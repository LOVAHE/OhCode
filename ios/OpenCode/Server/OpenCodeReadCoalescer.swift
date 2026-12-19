import ComposableArchitecture
import Foundation
import Synchronization

nonisolated final class OpenCodeReadCoalescer: Sendable {
  static let window: Duration = .seconds(2)
  private static let readLimit = 64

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

  func invalidate(serverID: String) {
    guard isEnabled else { return }
    state.withLock { servers in
      guard servers[serverID] != nil else { return }
      servers[serverID]?.epoch += 1
      servers[serverID]?.reads = [:]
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
