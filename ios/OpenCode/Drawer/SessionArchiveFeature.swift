import ComposableArchitecture
import Foundation

/// Session archiving: Archive from a drawer row's menu or swipe, and the
/// Archived page (`SessionArchiveFeature+Archived.swift`: the server's
/// archived sessions, searched and paged, and Unarchive), which Home doesn't
/// already have.
@Reducer
struct SessionArchiveFeature {
  @ObservableState
  struct Status: Equatable {
    /// Archives in flight: hidden at once. Once the server confirms, Home
    /// stamps the session's `time.archived` and the ID goes, so snapshots
    /// decide from then on (a session restored on desktop comes back).
    var archivedIDs: Set<String> = []
    /// A failed Archive or Unarchive, for a few seconds.
    var archiveError: String?
    /// The Archived page and the list behind its row.
    var archived = ArchivedSessions()
  }

  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    var status = Status()
  }

  enum Action: Equatable {
    case archiveTapped(sessionID: String, title: String)
    case archiveResponse(sessionID: String, title: String, error: OpenCodeClientError?)
    case archiveErrorCleared
    case archived(ArchivedAction)
  }

  @Dependency(\.continuousClock) var clock
  @Dependency(\.haptics) var haptics
  @Dependency(\.openCodeClient) var openCodeClient

  nonisolated enum CancelID: Hashable {
    case archive(String)
    case archiveError
    case archivedList
    case archivedSearch
    case unarchive(String)
  }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case let .archiveTapped(sessionID, title):
        guard state.status.archivedIDs.insert(sessionID).inserted else { return .none }
        state.status.archiveError = nil
        haptics.play(.tap)
        let server = state.server
        return .merge(
          .cancel(id: CancelID.archiveError),
          .run { send in
            do throws(OpenCodeClientError) {
              try await openCodeClient.archiveSession(server, sessionID)
              await send(.archiveResponse(sessionID: sessionID, title: title, error: nil))
            } catch {
              await send(.archiveResponse(sessionID: sessionID, title: title, error: error))
            }
          }
          .cancellable(id: CancelID.archive(sessionID), cancelInFlight: true)
        )

      case let .archiveResponse(sessionID, title, error):
        state.status.archivedIDs.remove(sessionID)
        guard let error else { return .none }
        AppLog.network.notice("Archive failed: \(error.logSummary)")
        return failed(&state, "Couldn’t archive “\(title)”. \(error.message)")

      case .archiveErrorCleared:
        state.status.archiveError = nil
        return .none

      case let .archived(action):
        return reduceArchived(into: &state, action: action)
      }
    }
  }

  /// Shows `message` over the list for a few seconds.
  func failed(_ state: inout State, _ message: String) -> Effect<Action> {
    state.status.archiveError = message
    haptics.play(.error)
    return .run { send in
      try await clock.sleep(for: .seconds(3))
      await send(.archiveErrorCleared)
    }
    .cancellable(id: CancelID.archiveError, cancelInFlight: true)
  }
}

/// One session as the Archived page shows it.
nonisolated struct ArchivedSessionRow: Equatable, Identifiable, Sendable {
  var id: String
  var title: String
  var project: String? { resolvedProject?.name }
  var resolvedProject: OpenCodeProject? = nil
  var updatedAt: Date
}

extension HomeFeature {
  /// The server archived it: mirror `time.archived` until the next snapshot
  /// replaces it, read it, so it leaves Catch Up and the unread count, and
  /// list it first on the Archived page. Open at Launch lets it go, as for
  /// a deleted session.
  func archiveConfirmed(_ state: inout State, sessionID: String) -> Effect<Action> {
    state.sessionPages.search?.results.removeAll { $0.id == sessionID }
    state.markGone(sessionID)
    if state.isOpenAtLaunch(sessionID) { state.setOpenAtLaunch(state.openAtLaunch.base.choice) }
    guard let index = state.sessions.firstIndex(where: { $0.id == sessionID }) else { return .none }
    state.sessions[index].archivedMilliseconds = Int64(now.timeIntervalSince1970 * 1_000)
    let session = state.sessions[index]
    state.archiveStatus.archived.insert(session)
    state.markReadLocally(session)
    state.clearUnseenBaseline(for: sessionID)
    return acknowledgeView(session, server: state.server)
  }
}

extension HomeFeature.State {
  var archive: SessionArchiveFeature.State {
    get { SessionArchiveFeature.State(server: server, status: archiveStatus) }
    set { archiveStatus = newValue.status }
  }
}
