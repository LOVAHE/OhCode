import ComposableArchitecture
import Foundation

extension HomeFeature {
  func reduceSystemAndShares(into state: inout State, action: Action) -> Effect<Action> {
    switch action {
    case let .dictationCommand(command):
      if let child = state.subagentStack.last(where: \.hasLiveDictation) {
        switch command {
        case .stop: return .send(.subagentStack(.element(id: child.id, action: .dictationStopRequested)))
        }
      }
      guard state.sessionDetail?.hasLiveDictation == true else {
        // No recording owns the activity the tap came from.
        state.dictationActivity = nil
        let dictationLiveActivity = dictationLiveActivity
        return .run { _ in await dictationLiveActivity.update(nil, nil) }
      }
      switch command {
      case .stop: return .send(.sessionDetail(.presented(.dictationStopRequested)))
      }

    case let .sharesReceived(shares):
      guard !shares.isEmpty else { return .none }
      state.sendTo = nil
      var newestTarget: SharedDraftTarget = .newSession
      for share in shares {
        let (target, projectID) = state.resolvedShareTarget(share.handoff.target)
        state.sharedDrafts[target, default: SharedComposerDraft()].append(SharedComposerDraft(share, projectID: projectID))
        newestTarget = target
      }
      state.leaveCatchUp()
      haptics.play(.success)
      // The composer on screen keeps only what's for it once the newest
      // share's session is open; until then it takes nothing it would lose.
      let onScreen = state.sessionDetail.map { SharedDraftTarget(sessionID: $0.session?.id) }
      state.shareNavigationTarget = onScreen == newestTarget ? nil : newestTarget
      switch newestTarget {
      case let .session(id):
        return .send(.sessionTapped(id))
      case .newSession:
        if state.sessionDetail?.isDraft != true { state.sessionDetail = state.makeDraft(reason: "something was shared to the app") }
        return .none
      }

    case let .systemActionOpened(destination):
      return openSystemDestination(destination, &state)

    case .systemPublishRequested:
      publishToSystem(state)
      return .none

    default:
      return .none
    }
  }

  /// Hands the list to Siri, Shortcuts, quick actions and Spotlight, never
  /// before it has loaded: an empty list then means "not yet", not "none".
  func publishToSystem(_ state: State) {
    guard state.snapshotLoaded else { return }
    systemIntegration.publish(state.systemPublication)
  }

  /// Opens what an intent, quick action, Spotlight tap or link names.
  /// AppFeature sends this only once the list has loaded.
  func openSystemDestination(
    _ destination: SystemAction.Destination,
    _ state: inout State
  ) -> Effect<Action> {
    state.isSettingsShown = false
    let session: OpenCodeSession?
    switch destination {
    case let .session(id):
      guard let listed = state.sessions.first(where: { $0.id == id }) else { return .none }
      session = listed
    case .lastViewed:
      session = state.lastViewedOrNewestSession
    case .draft:
      session = nil
    }

    guard let session else {
      // A draft, as New Session makes one; one already open keeps its text.
      guard state.connectionStatus != .disconnected else { return .none }
      state.catchUp = nil
      let projectID: String? = if case let .draft(projectID) = destination { projectID } else { nil }
      let project = projectID.flatMap { id in state.projects.first { $0.id == id } }
      var effects: [Effect<Action>] = []
      if state.sessionDetail?.isDraft != true {
        state.sessionDetail = state.makeDraft(directory: project?.directory, reason: "a shortcut started a new session")
      } else if let project, state.sessionDetail?.draftProject != project {
        // The picker's own path.
        effects.append(.send(.sessionDetail(.presented(.projectPicked(project)))))
      }
      // A project that's gone is asked for again, never swapped for another.
      if projectID != nil, project == nil { state.sessionDetail?.draftProject = nil }
      return .concatenate(effects)
    }

    return .send(.sessionTapped(session.id))
  }

  func requestsDisconnected(_ state: State) -> Effect<Action> {
    .merge(
      state.sessionDetail == nil ? .none : .send(.sessionDetail(.presented(.requestsConnectionChanged(false)))),
      forwardToSubagents(state, .requestsConnectionChanged(false))
    )
  }
}
