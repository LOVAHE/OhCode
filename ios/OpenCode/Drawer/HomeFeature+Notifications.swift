import ComposableArchitecture
import Foundation

extension HomeFeature {
  /// Cheap COW input key for In-App Notices `.onChange` so high-frequency
  /// transcript actions short-circuit by buffer pointer without building a
  /// 50–500 entry `[String: InAppNoticeSignal.Session]` dictionary on every action.
  struct InAppNoticeInput: Equatable {
    var mode: InAppNoticeMode
    var isLive: Bool
    var server: OpenCodeServer?
    var sessions: [OpenCodeSession]
    var activeSessionIDs: Set<String>
    var parents: State.ParentSources
    var attentionSessionIDs: Set<String>
    var sessionReadDates: [String: Date]
    var manuallyUnreadSessionKeys: Set<String>
    var mutedSessionKeys: Set<String>

    static let off = Self(
      mode: .off, isLive: false, server: nil, sessions: [], activeSessionIDs: [],
      parents: .empty, attentionSessionIDs: [],
      sessionReadDates: [:], manuallyUnreadSessionKeys: [], mutedSessionKeys: []
    )

    var signal: InAppNoticeSignal {
      guard mode != .off, isLive, let server else { return .none }
      let status = State.StatusSnapshot(
        serverID: server.persistenceID,
        showsActivity: true,
        busy: parents.busy(activeSessionIDs),
        attention: attentionSessionIDs,
        mutedKeys: mutedSessionKeys,
        manuallyUnreadKeys: manuallyUnreadSessionKeys,
        readDates: sessionReadDates
      )
      var signals: [String: InAppNoticeSignal.Session] = [:]
      signals.reserveCapacity(sessions.count)
      for session in sessions where session.parentID == nil && !status.isMuted(session.id) {
        let indicator = status.indicator(for: session)
        signals[session.id] = .init(
          title: session.title,
          needsInput: indicator == .attention,
          unread: indicator == .unread,
          idle: session.idleMilliseconds
        )
      }
      return InAppNoticeSignal(isLive: true, sessions: signals)
    }
  }

  /// Home's live state as In-App Notices reads it; nothing while it's off.
  func noticeInput(_ state: State) -> InAppNoticeInput {
    var copy = state
    return noticeInput(&copy)
  }

  func noticeInput(_ state: inout State) -> InAppNoticeInput {
    let mode = noticeMode(&state)
    guard mode != .off else { return .off }
    let isLive = state.isConnected && state.hasConnected && state.snapshotLoaded && state.noticeReadiness == .settled
    guard isLive else {
      return InAppNoticeInput(
        mode: mode, isLive: false, server: state.server,
        sessions: [], activeSessionIDs: [], parents: .empty,
        attentionSessionIDs: [], sessionReadDates: [:], manuallyUnreadSessionKeys: [], mutedSessionKeys: []
      )
    }
    return InAppNoticeInput(
      mode: mode,
      isLive: true,
      server: state.server,
      sessions: state.sessions,
      activeSessionIDs: state.activeSessionIDs,
      parents: state.parentSources,
      attentionSessionIDs: state.attentionSessionIDs,
      sessionReadDates: state.sessionReadDates,
      manuallyUnreadSessionKeys: state.manuallyUnreadSessionKeys,
      mutedSessionKeys: state.mutedSessionKeys
    )
  }

  /// Off wherever the drawer button can't show the label.
  func noticeMode(_ state: inout State) -> InAppNoticeMode {
    inAppNoticeSettings.mode().effective(showsDrawerLabel: state.showsDrawerLabel)
  }

  /// Most a session's events are remembered for, so repeats stay quiet.
  static let noticedEventLimit = 200

  func inAppNoticeSignalChanged(from oldInput: InAppNoticeInput, to newInput: InAppNoticeInput, state: inout State) -> Effect<Action> {
    let mode = newInput.mode
    let old = oldInput.signal
    let new = newInput.signal
    // Turned off, or answered and read anywhere: what it named goes.
    var cleared = false
    if var notice = state.inAppNotice, mode == .off || new.isLive {
      notice.events.removeAll { mode == .off || !new.stillHolds($0) }
      if notice.events.isEmpty {
        state.inAppNotice = nil
        cleared = true
      } else {
        state.inAppNotice = notice
      }
    }
    if new.isLive {
      // A request answered may come back later as a new one.
      state.noticedEvents.removeAll { key in
        key.hasPrefix("input|") && new.sessions[String(key.dropFirst("input|".count))]?.needsInput != true
      }
    }

    let excludedIDs = state.noticeExcludedSessionIDs
    let canShow = state.canShowInAppNotice
    var fresh: [InAppNotice.Event] = []
    for (event, key) in InAppNoticeSignal.events(from: old, to: new) where !state.noticedEvents.contains(key) {
      // Passed over now (the drawer open, the session on screen) is passed
      // over for good: it never turns up late.
      state.noticedEvents.append(key)
      guard mode.shows(event.kind), !excludedIDs.contains(event.sessionID), canShow else { continue }
      fresh.append(event)
    }
    if state.noticedEvents.count > Self.noticedEventLimit {
      state.noticedEvents.removeFirst(state.noticedEvents.count - Self.noticedEventLimit)
    }
    // A new notice's timer replaces the old one in flight.
    guard !fresh.isEmpty else { return cleared ? .cancel(id: CancelID.inAppNotice) : .none }

    var notice = state.inAppNotice ?? {
      state.inAppNoticeGeneration += 1
      return InAppNotice(id: state.inAppNoticeGeneration, events: [])
    }()
    let added = notice.merge(fresh)
    state.inAppNotice = notice
    guard !added.isEmpty else { return .none }
    let urgent = added.contains { $0.kind == .needsInput }
    // With several windows (Multiple Windows), only the one in use speaks up.
    if sceneWindow.isFront {
      if urgent { haptics.play(.attention) }
      accessibilityAnnouncer.announce(notice.announcement, urgent)
    }
    let id = notice.id, hold = notice.hold
    return .run { send in
      try await clock.sleep(for: hold)
      await send(.inAppNoticeExpired(id: id))
    }
    .cancellable(id: CancelID.inAppNotice, cancelInFlight: true)
  }
}
