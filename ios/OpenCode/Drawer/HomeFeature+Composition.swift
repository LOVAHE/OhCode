import ComposableArchitecture
import Foundation

extension HomeFeature {

  private struct HomeWatchedValues {
    var isSettingsShown: Bool
    var search: String
    var transcriptCoverIsStale: Bool
    var pollingPauseIsStale: Bool
    var streamFocusSessionIDs: Set<String>

    init(_ state: inout State) {
      isSettingsShown = state.isSettingsShown
      search = state.search
      transcriptCoverIsStale = state.transcriptCoverIsStale
      pollingPauseIsStale = state.pollingPauseIsStale
      streamFocusSessionIDs = state.streamFocusSessionIDs
    }
  }

  private struct DetailWatchedValues {
    var stackLeftovers: [Int: StackLeftovers]
    var visibleScreen: VisibleScreen
    var browserPageID: UUID?
    var isInitialTranscriptInFlight: Bool
    var systemPublication: SystemPublication
    var dictationRecording: DictationLiveActivity.Recording?
    var sessionIndicators: [String: State.Indicator]
    var shareTargetsPublication: ShareTargetsPublication
    var hasSharedSend: Bool
    var noticeInput: InAppNoticeInput

    init(_ state: inout State, noticeInput: InAppNoticeInput) {
      stackLeftovers = Self.makeStackLeftovers(&state)
      visibleScreen = state.visibleScreen
      browserPageID = state.sessionDetail?.browser.pageID
      isInitialTranscriptInFlight = state.isInitialTranscriptInFlight
      systemPublication = state.systemPublication
      dictationRecording = DictationLiveActivity.recording(in: state.recordingDetail)
      sessionIndicators = LabMarks.isEnabled ? state.sessionIndicators : [:]
      shareTargetsPublication = state.shareTargetsPublication
      hasSharedSend = state.sessionDetail?.sharedSend != nil
      self.noticeInput = noticeInput
    }

    static func makeStackLeftovers(_ state: inout State) -> [Int: StackLeftovers] {
      state.subagentStack.isEmpty
        ? [:]
        : Dictionary(uniqueKeysWithValues: state.subagentStack.map { ($0.id, StackLeftovers($0)) })
    }
  }

  var builtBody: some Reducer<State, Action> {
    let full = fullBody
    let sessions = detailSessionsCore
    return Reduce { state, action in
      let isFast = Self.isFastStreamAction(&state, action)
      let effect = isFast
        ? sessions._reduce(into: &state, action: action)
        : full._reduce(into: &state, action: action)
      return finishBuiltBody(&state, effect: effect)
    }
  }

  @inline(never)
  private static func isFastStreamAction(_ state: inout State, _ action: Action) -> Bool {
    switch action {
    case let .serverEvent(.contentBatch(sessionID, events)):
      state.activeSessionIDs.contains(sessionID)
        || !events.contains { if case .stepStarted = $0 { true } else { false } }
    case .serverEvent(.messageInvalidated),
         .transcriptPrefetched,
         .cachedTranscriptRefreshed:
      true
    case .sessionDetail(.presented(.contentBatch)),
         .sessionDetail(.presented(.familyRunStateChanged)):
      state.sessionDetail != nil
    default:
      false
    }
  }

  @inline(never)
  private func finishBuiltBody(_ state: inout State, effect: Effect<Action>) -> Effect<Action> {
    // Unread or waiting work arriving, by whatever action (a failed
    // receipt included), ends an All Caught Up finish: its `.success` and
    // rest are cancelled, and clearing that work never replays it.
    guard state.catchUpState.justFinished, !state.catchUpSessions.isEmpty else { return effect }
    return .merge(effect, .send(.catchUp(.workArrived)))
  }

  var fullBody: some Reducer<State, Action> {
    // One flat post-reduce pass over Home's outer watches keeps stack depth
    // minimal on a phone's 1 MB main-thread stack instead of nesting wrappers.
    let reducers = CombineReducers { homeReducers }.boxed()
    return Reduce { state, action in
      let old = Self.makeHomeWatches(&state)
      let effect = reducers._reduce(into: &state, action: action)
      return .merge(effect, applyHomeWatches(from: old, into: &state))
    }
    .boxed()
  }

  @inline(never)
  private static func makeHomeWatches(_ state: inout State) -> ReducerWatchBox<HomeWatchedValues> {
    ReducerWatchBox(HomeWatchedValues(&state))
  }

  @inline(never)
  private func applyHomeWatches(from oldBox: ReducerWatchBox<HomeWatchedValues>, into state: inout State) -> Effect<Action> {
    let old = oldBox.value
    var effects: [Effect<Action>] = []
    if old.search != state.search {
      effects.append(sessionSearchChanged(&state))
    } else if state.sessionPages.content != nil {
      effects.append(contentSearchCacheChanged(&state))
    }
    // Only the screen on top shows its transcript: a subagent pushed over
    // it, its browser, Settings or Usage covers it (what arrives is new there).
    if old.transcriptCoverIsStale != state.transcriptCoverIsStale {
      state.syncTranscriptCover()
    }
    // A covered screen's timers stop until it's back (`syncPollingPause`).
    if old.pollingPauseIsStale != state.pollingPauseIsStale {
      effects.append(state.syncPollingPause())
    }
    // The stream sheds other sessions' deltas under load, never these.
    // Watched over all of Home, so Catch Up reconciling to another card
    // counts too.
    if old.streamFocusSessionIDs != state.streamFocusSessionIDs {
      eventStreamFocus.publish(sceneWindow.id, state.streamFocusSessionIDs)
    }
    return effects.isEmpty ? .none : .merge(effects)
  }

  @ReducerBuilder<State, Action>
  var homeReducers: some Reducer<State, Action> {
#if !APP_STORE
    let tracesFeature = TraceUploadsFeature()
#endif
    BindingReducer()
#if !APP_STORE
    Scope(\.traces, action: \.traces) { tracesFeature }
#endif
    EmptyReducer()
      .ifLet(\.$sendTo, action: \.sendTo) { SendToFeature() }

    // Save the outgoing member before the presented reducer selects another
    // one. Drawer navigation instead saves in makeDetail/makeDraft.
    Reduce { state, action in
      if case .sessionDetail(.presented(.familyPicked)) = action { state.rememberSession() }
      return .none
    }

    detailReducer

    Reduce(runPostDetailMaintenance)
  }

  @inline(never)
  private func runPostDetailMaintenance(_ state: inout State, action: Action) -> Effect<Action> {
    var effects: [Effect<Action>] = []

    // Whatever replaced the detail an uncached tap's read belongs to (New
    // Session, a voice draft, Catch Up, a deletion, another tap) ends it.
    if let fetch = state.selectedTranscriptFetch, fetch.transition != state.detailGeneration {
      state.cancelSelectedTranscriptFetch()
      effects.append(.cancel(id: CancelID.selectedTranscript))
    }

    // The pairing's drawer opens only over the bare draft it was asked on:
    // after any action that navigates or presents anything, it's dropped.
    if state.drawerOpenRequest != nil, !state.opensDrawerForPairing {
      AppLog.app.info("paired computer drawer open dropped")
      state.drawerOpenRequest = nil
    }

    // The label steps aside for the drawer, Settings, Usage, Catch Up, and the
    // session it names once that's on screen.
    if var notice = state.inAppNotice {
      if state.isDrawerOpen || state.coversSessionWithPage || state.catchUp != nil {
        state.inAppNotice = nil
        effects.append(.cancel(id: CancelID.inAppNotice))
      } else {
        let openIDs = state.openSessionIDs
        if notice.events.contains(where: { openIDs.contains($0.sessionID) }) {
          notice.events.removeAll { openIDs.contains($0.sessionID) }
          state.inAppNotice = notice.events.isEmpty ? nil : notice
          if notice.events.isEmpty {
            effects.append(.cancel(id: CancelID.inAppNotice))
          }
        }
      }
    }

    // Absorbing shared files is a pure state change; start their uploads here.
    if state.sessionDetail?.unstartedUploadIDs.isEmpty == false {
      effects.append(.send(.sessionDetail(.presented(.queuedUploadsStarted))))
    }

    // Only list and attention changes move the stack; skip the transcript's
    // own high-frequency traffic and actions that already maintain `catchUp`
    // or only update the transcript cache.
    var reconcilesCatchUp = true
    switch action {
    case .sessionDetail, .subagentStack,
         .serverEvent(.contentBatch), .serverEvent(.messageInvalidated),
         .catchUp,
         .transcriptPrefetched, .cachedTranscriptRefreshed, .selectedTranscriptResponse, .coldCachedTranscriptLoaded,
         .viewAcknowledged:
      reconcilesCatchUp = false
#if !APP_STORE
    case .traces:
      reconcilesCatchUp = false
#endif
    default:
      break
    }
    if reconcilesCatchUp {
      let front = state.catchUp?.queue.first
      state.reconcileCatchUp()
      if state.catchUp?.queue.first != front, let openedID = state.catchUp?.queue.first {
        effects.append(cancelBackgroundTranscriptReads(&state, including: [openedID]))
      }
    }

    return effects.isEmpty ? .none : .merge(effects)
  }

  /// Home's own actions, the open session and its pushed subagents, and what
  /// follows them (pages, calls, recordings, notices, badges and system targets),
  /// run in a single flat frame so child reducers don't inherit 17 nested
  /// `_OnChangeReducer` frames on a phone's 1 MB main-thread stack.
  var detailReducer: some Reducer<State, Action> {
    let sessions = detailSessionsCore
    return Reduce { state, action in
      if Self.dropsStaleDetailAction(&state, action) { return .none }
      let old = makeDetailWatches(&state)
      let effect = sessions._reduce(into: &state, action: action)
      return .merge(effect, applyDetailWatches(from: old, into: &state))
    }
  }

  @inline(never)
  private static func dropsStaleDetailAction(_ state: inout State, _ action: Action) -> Bool {
    // A popped subagent's view stays in SessionPageStack for its exit
    // animation, and async UI callbacks or queued forwards can land after
    // its state has left subagentStack. Drop them before `.forEach`.
    if case let .subagentStack(.element(id, _)) = action, state.subagentStack[id: id] == nil {
      return true
    }
    if case .sessionDetail = action, state.sessionDetail == nil {
      return true
    }
    return false
  }

  @inline(never)
  private func makeDetailWatches(_ state: inout State) -> ReducerWatchBox<DetailWatchedValues> {
    let notice = noticeInput(&state)
    return ReducerWatchBox(DetailWatchedValues(&state, noticeInput: notice))
  }

  @inline(never)
  private func applyDetailWatches(from oldBox: ReducerWatchBox<DetailWatchedValues>, into state: inout State) -> Effect<Action> {
    var effects: [Effect<Action>] = []
    applyDetailSessionWatches(from: oldBox, into: &state, effects: &effects)
    applyDetailChainWatches(from: oldBox, into: &state, effects: &effects)
    applyDetailPublicationWatches(from: oldBox, into: &state, effects: &effects)
    return effects.isEmpty ? .none : .merge(effects)
  }

  @inline(never)
  private func applyDetailSessionWatches(
    from oldBox: ReducerWatchBox<DetailWatchedValues>,
    into state: inout State,
    effects: inout [Effect<Action>]
  ) {
    let old = oldBox.value
    // A pushed subagent that leaves takes its page with it, and a recording
    // still running there stops (its words wait in its parked composer).
    let currentLeftovers = DetailWatchedValues.makeStackLeftovers(&state)
    if old.stackLeftovers != currentLeftovers {
      let remaining = Set(state.subagentStack.ids)
      let gone = old.stackLeftovers.filter { !remaining.contains($0.key) }.map(\.value)
      if !gone.isEmpty {
        let dictation = dictation
        effects.append(.merge(
          gone.compactMap(\.pageID).map { discardPage($0) } + gone.compactMap(\.livePress).map { press -> Effect<Action> in
            .run { _ in await dictation.cancel(press) }
          }
        ))
      }
    }

    // A link tap waits on the system only while the screen it was tapped on
    // stays the one on screen. Whatever changes that drops the tap.
    if old.visibleScreen != state.visibleScreen, let id = old.visibleScreen.navigationID {
      if old.visibleScreen.stackDepth > 0 {
        if state.subagentStack[id: id]?.linkProbe != nil {
          effects.append(.send(.subagentStack(.element(id: id, action: .visibleScreenChanged))))
        }
      } else if state.sessionDetail?.navigationID == id, state.sessionDetail?.linkProbe != nil {
        effects.append(.send(.sessionDetail(.presented(.visibleScreenChanged))))
      }
    }

    // A session replaced on screen or one that left takes its in-app browser page with it.
    let currentPageID = state.sessionDetail?.browser.pageID
    if old.browserPageID != currentPageID, let pageID = old.browserPageID {
      effects.append(discardPage(pageID))
    }

    if old.isInitialTranscriptInFlight, !state.isInitialTranscriptInFlight {
      effects.append(settleForegroundTranscriptLoad(&state))
    }
  }

  @inline(never)
  private func applyDetailChainWatches(
    from oldBox: ReducerWatchBox<DetailWatchedValues>,
    into state: inout State,
    effects: inout [Effect<Action>]
  ) {
    let old = oldBox.value
    // Siri, Shortcuts, quick actions and Spotlight offer what the drawer does.
    if old.systemPublication != state.systemPublication {
      publishToSystem(state)
    }

    // The recording's Live Activity follows it across sessions, pushed only
    // when what it shows changes.
    let recording = DictationLiveActivity.recording(in: state.recordingDetail)
    if old.dictationRecording != recording {
      let content = DictationLiveActivity.content(for: recording, previous: state.dictationActivity, now: now)
      if content != state.dictationActivity {
        state.dictationActivity = content
        let attributes = recording.map { DictationActivityAttributes(serverID: $0.serverID) }
        let dictationLiveActivity = dictationLiveActivity
        effects.append(.run { _ in await dictationLiveActivity.update(content, attributes) })
      }
    }

    let currentIndicators = LabMarks.isEnabled ? state.sessionIndicators : [:]
    if old.sessionIndicators != currentIndicators {
      for (sessionID, indicator) in currentIndicators where old.sessionIndicators[sessionID] != indicator {
        LabMarks.mark("indicator:\(indicator.labMarkName)", sessionID: sessionID)
      }
    }
  }

  @inline(never)
  private func applyDetailPublicationWatches(
    from oldBox: ReducerWatchBox<DetailWatchedValues>,
    into state: inout State,
    effects: inout [Effect<Action>]
  ) {
    let old = oldBox.value
    // The share sheet offers what the drawer does, kept current for a share
    // sheet opened over the app.
    if old.shareTargetsPublication != state.shareTargetsPublication, state.hasConnected {
      shareInbox.publishTargets(state.shareTargetsPublication)
    }

    // A Send Later share sends itself once its composer has it.
    let hasSharedSend = state.sessionDetail?.sharedSend != nil
    if old.hasSharedSend != hasSharedSend, hasSharedSend {
      effects.append(.send(.sessionDetail(.presented(.sharedSendRequested))))
    }

    // In-App Notices follow Home's live state, never the push.
    let nextNotice = noticeInput(&state)
    if old.noticeInput != nextNotice {
      effects.append(inAppNoticeSignalChanged(from: old.noticeInput, to: nextNotice, state: &state))
    }
  }

  var detailSessionsCore: some Reducer<State, Action> {
    let catchUp = CatchUpFeature()
    let settings = HomeSettingsFeature()
    let connection = HomeConnectionFeature()
    let session = SessionFeature(bodyCache: bodyCache.session)
    let archive = SessionArchiveFeature()
    let base: Reduce<State, Action> = CombineReducers {
      Scope(\.catchUpState, action: \.catchUp) {
        catchUp
      }
      // Home first coordinates against the previous child state (connection
      // recovery), then the children settle that action.
      Reduce(core)
      Scope(\.settings, action: \.settings) { settings }
      Scope(\.archive, action: \.archive) { archive }
      Scope(\.connection, action: \.connection) { connection }
    }
    .boxed()
#if !APP_STORE
    let withOnboarding = base
      .ifLet(\.$onboardingPlayground, action: \.onboardingPlayground) {
        OnboardingPlaygroundFeature().boxed()
      }
      .boxed()
#else
    let withOnboarding = base
#endif
    return withOnboarding
    .forEach(\.subagentStack, action: \.subagentStack) {
      session.boxed()
    }
    .boxed()
    // Outermost so `sessionDetail` (the hot interactive screen) runs after the
    // sibling presentations' frames have already popped off the 1 MB stack.
    .ifLet(\.$sessionDetail, action: \.sessionDetail) {
      session.boxed()
    }
    .boxed()
  }
}
