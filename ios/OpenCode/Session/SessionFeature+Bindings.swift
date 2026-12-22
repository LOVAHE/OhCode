import ComposableArchitecture
import Foundation
extension SessionFeature {

  /// Bindings, the composer's edits, and the Project sheet's folders.
  func reduceBindings(_ state: inout State, _ action: Action, _ passes: inout Bool) -> Effect<Action> {
    switch action {
    case let .copyTextTapped(text):
      guard !text.isEmpty else { return .none }
      haptics.play(.tap)
      let pasteboard = pasteboard
      return .run { _ in await pasteboard.setString(text) }

    case let .quoteTextTapped(text):
      guard let quoted = MarkdownQuote.blockquote(from: text) else { return .none }
      let base = state.hasLiveDictation ? state.composerWithoutDictation.text : state.draft
      state.setTyped(MarkdownQuote.append(quoted, to: base))
      if state.isAnsweringRequest { state.applyBarEdit() } else { state.clearEditedUndoDraft() }
      state.composerFocusRequest += 1
      haptics.play(.tap)
      return .none

    case let .modelApplied(sessionID, model):
      state.modelApplied(model, sessionID: sessionID)
      return .none

    case .binding(\.draft):
      return draftEdited(&state)

    case let .autocomplete(.textEdited(text, caret)):
      // The binding's edit and the caret it left, in one pass.
      if state.draft != text { state.draft = text }
      let edited = draftEdited(&state)
      guard case let .moved(offset) = caret else { return edited }
      return .merge(edited, reduceAutocomplete(.caretChanged(offset), &state))

    case let .autocomplete(action):
      return reduceAutocomplete(action, &state)

    case .projectPickerDismissed:
      // Folders are browsed only while the Project sheet is open. Cleared
      // once it has gone, so its stack never changes while it slides away.
      if state.activePicker != .project { state.folderBrowser = nil }
      // Session Media's history reads end with its sheet.
      if state.activePicker != .media { state.sessionMedia = nil }
      return .none

    case let .folderBrowser(.presented(.delegate(.selected(directory)))):
      return .send(.projectPicked(.folder(directory, among: state.projects)))

    case .folderBrowser:
      return .none

    case .composerSwipedUp:
      guard !state.hasLiveDictation, state.dictationHold == nil else { return .none }
      haptics.play(.tap)
      state.composerFocusRequest += 1
      return .none

    case .binding:
      return .none

    // Everything else goes on down the chain. Listed rather than `default`,
    // so a new action won't compile until it's routed.
    case .task, .firstContentFrameRendered, .previewStateReplaced, .workingRunElapsed, .visibilityChanged,
         .resyncDelayElapsed, .resyncMinimumElapsed, .viewAcknowledged, .refreshRequested, .refreshResponse, .watchdogElapsed,
         .acceptedTranscriptUpdated, .eventStreamConnected, .contentBatch, .messageInvalidated,
         .externalRunStateChanged, .transcriptBrowsingChanged, .renderedWindowSettled, .newMessagesPassed, .newMessagesFit,
         .showEarlierTapped, .fillEarlierHistory, .earlierHistoryResponse, .cachedTailLoaded, .cachedHistoryLoaded,
         .sendTapped, .sendToTapped, .sharedSendRequested, .queueTapped, .returnKeyTapped, .commandReturnTapped, .nonSendNewlineInserted, .dictation, .sceneActiveChanged,
         .sceneEnteredBackground, .pollingPauseChanged, .browser, .linkMenu, .linkTapped,
         .universalLinkResponse, .sessionLinksAppeared, .visibleScreenChanged, .deferredSendReady, .interruptTapped, .interruptAcknowledged,
         .interruptFailed, .interruptResumed, .runStateRead, .strandedSteerSendFailed, .sessionCreated,
         .promptFailed, .promptAdmitted, .promptEchoResponse, .remotePromptMissing, .replyCompleted,
         .transcriptResponse, .modelButtonTapped, .modelListOpened, .modelListClosed, .modelsResponse, .catalogChanged,
         .modelPicked, .modelPickedWithLevel, .modelLevelPicked, .modelRowLevelChanged,
         .variantPicked, .toggleFavoriteModel, .showAllModelsToggled,
         .projectButtonTapped, .projectPicked,
         .draftProjectTapped, .starterPromptTapped, .familyPicked, .subagentTapped, .familyRefreshRequested, .familyResponse, .sessionSnapshotUpdated,
         .familyRunStateChanged, .activeSessionsRead, .familySessionRenamed, .familySessionDeleted, .shellsResponse,
         .shellStarted, .shellEnded, .jobsResponse, .jobUpdated, .stopScriptTapped, .stopSubagentTapped, .stopFinished, .shellOutputTapped, .shellOutput,
         .moveToBackgroundFinished, .autoBackgroundClaimLapsed, .composerAttachments,
         .failedSendRetryTapped, .failedSendEditTapped, .failedSendDeleteTapped,
         .failedSendMoveTapped, .missingFolderMoved, .missingFolderMoveFailed, .sessionMoved,
         .runErrorActionTapped, .lastMessageUndone, .revertToHereTapped,
         .messageReverted, .redoTapped, .redone, .revertChanged,
         .pendingRequestsResponse, .requestsConnectionChanged, .pendingInputsResponse,
         .pendingInputsRequested, .inputQueueChanged, .pendingInputSendNowTapped,
         .pendingInputMoveToQueueTapped, .pendingInputCancelTapped, .pendingInputEditTapped, .pendingInputEditReady, .pendingInputUpdateFailed,
         .inputEnqueued, .inputCancelled, .requestsChanged, .pendingWorkDue, .pendingWorkCooled, .requestDock, .sessionInfoTapped, .reportProblemTapped, .sessionMenu,
         .sessionSheet, .sessionMediaTapped, .sessionMedia, .delegate:
      passes = true
      return .none
    }
  }

  /// The draft changed in the field. A keyboard edit mid-dictation wins: stop
  /// transcribing rather than letting the next volatile result clobber what
  /// the user typed. Return's newline alone is a send, not a new answer.
  private func draftEdited(_ state: inout State) -> Effect<Action> {
    if !state.isOnlyReturn(state.draft) { state.applyBarEdit() }
    if state.dictationError != nil { state.dictationError = nil }
    if state.holdsSharedItems, !state.hasPromptContent { state.holdsSharedItems = false }
    if state.isEditingQueuedMessage, !state.hasPromptContent { state.isEditingQueuedMessage = false }
    state.clearEditedUndoDraft()
    return .merge(
      stopDictation(&state),
      ComposerAutocompleteReducer.draftChanged(
        in: &state,
        client: openCodeClient,
        clock: clock,
        cancelCatalogID: CancelID.autocompleteCatalog,
        cancelCommandsID: CancelID.autocompleteCommands,
        cancelFilesID: CancelID.autocompleteFiles,
        cancelSessionsID: CancelID.autocompleteSessions,
        cancelAutoRunID: CancelID.autocompleteAutoRun
      )
    )
  }

  private func reduceAutocomplete(_ action: ComposerAutocompleteAction, _ state: inout State) -> Effect<Action> {
    ComposerAutocompleteReducer.reduce(
      action,
      in: &state,
      client: openCodeClient,
      clock: clock,
      uuid: { uuid() },
      haptics: haptics,
      cancelCatalogID: CancelID.autocompleteCatalog,
      cancelCommandsID: CancelID.autocompleteCommands,
      cancelFilesID: CancelID.autocompleteFiles,
      cancelSessionsID: CancelID.autocompleteSessions,
      cancelAutoRunID: CancelID.autocompleteAutoRun,
      cancelCommandWaitID: CancelID.autocompleteCommandWait
    )
  }
}
