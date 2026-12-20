import ComposableArchitecture
import SwiftUI

extension SessionView {
  var sessionLifecycle: some View {
    sessionScaffold
    // Keyed by visit and session: the drawer swaps the screen in place, a
    // draft opened from another draft starts a fresh task, and a draft
    // becoming its own session continues the one it started.
    .task(id: store.taskIdentity) {
      if isChatTab {
        guard startedTask != store.taskIdentity else { return }
        startedTask = store.taskIdentity
      }
      LabMarks.mark("session_task_started", sessionID: store.session?.id)
      store.send(.task)
    }
    .onAppear {
      resetDictationPresentation()
      resetLocationPresentation()
      store.send(.visibilityChanged(scenePhase == .active))
      // A held mic's bar shows its scope at once.
      DotScopeRenderer.prepare()
    }
    .onChange(of: scenePhase) { _, phase in
      store.send(.sceneActiveChanged(phase == .active))
      store.send(.visibilityChanged(phase == .active))
      if phase != .active {
        photoFlights.reset()
        modelListFocusRestore.cancel()
        // A drag the system took mid-way settles rather than staying put.
        onePicker.settleInteraction()
      }
      if phase == .background { store.send(.sceneEnteredBackground) }
    }
    .onDisappear {
      modelListFocusRestore.cancel()
      photoFlights.reset()
      scrollEdgeBridge.sendTransition.cancel()
      guard !isChatTab else { return }
      cancelImageImport()
      if store.isVisible { store.send(.visibilityChanged(false)) }
    }
  }

  var sessionWatchers: some View {
    sessionLifecycle
    .onAppear {
      PickerTunables.register()
      ComposerMorphTunables.registerPlusMenuSheet()
    }
#if !APP_STORE
    .onChange(of: composerPlaygroundBridge?.commandGeneration) { _, _ in
      guard let commands = composerPlaygroundBridge?.drain() else { return }
      for command in commands {
        handlePlaygroundCommand(command)
      }
    }
#endif
    .onChange(of: store.taskIdentity) { _, _ in
      cancelImageImport()
      scrollEdgeBridge.resetShowsJumpButton()
      attachmentMenuRestoresFocus = false
      attachmentMenuPress.cancelled()
      var still = Transaction()
      still.disablesAnimations = true
      withTransaction(still) {
        attachmentMenu = .closed
        showsBackgroundWork = false
      }
      resetPhotoSheet()
      closeModelPanels()
      resetRequestPanel()
      resetDictationPresentation()
      resetLocationPresentation()
      photoSelection.reset()
    }
  }
}
