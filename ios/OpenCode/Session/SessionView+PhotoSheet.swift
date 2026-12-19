import ComposableArchitecture
#if DEBUG && canImport(HotReloadUI)
import HotReloadUI
#endif
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Moving menu and photo anchors invalidate only the overlay, not the session.
struct ComposerGeometryScope<Content: View>: View {
  @ViewBuilder var content: () -> Content
  var body: some View {
    #if DEBUG
    let _ = PhotoReturnTrace.bodyChanges(Self.self)
    #endif
    content()
  }
}

@MainActor @Observable
final class ComposerMeasuredGeometry {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  var height: CGFloat = 0
}

/// Photo-only geometry is observed by the overlay/composer scopes. Keeping
/// these as root @State made every close mutation rebuild SessionView, including
/// its transcript and header, during Observation's synchronous transaction flush.
@MainActor @Observable
final class PhotoSheetPresentation {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  var source = CGRect.zero
  var detent = PlusPhotoSheetDetent()
  var foldsToComposer = false
  var landsOn: CGRect?
  var restoresFocus = false
  var keepsMenu = false
  /// Back has landed: the menu's window is up again, in the commit that
  /// removes the sheet folded onto it.
  var menuTakesBack = false
  var restingComposer: CGRect?
  var focusReturn: SessionFeature.State.TaskIdentity?
  var holdsKeyboardPlace = false
  var pickerGeneration = 0
  var pickerFrame = CGRect.zero
}

extension SessionView {

  var photoSheetSource: CGRect {
    get { photoSheetPresentation.source }
    nonmutating set { photoSheetPresentation.source = newValue }
  }
  var photoSheetDetent: PlusPhotoSheetDetent {
    get { photoSheetPresentation.detent }
    nonmutating set { photoSheetPresentation.detent = newValue }
  }
  var photoSheetFoldsToComposer: Bool {
    get { photoSheetPresentation.foldsToComposer }
    nonmutating set { photoSheetPresentation.foldsToComposer = newValue }
  }
  var photoSheetLandsOn: CGRect? {
    get { photoSheetPresentation.landsOn }
    nonmutating set { photoSheetPresentation.landsOn = newValue }
  }
  var photoSheetRestoresFocus: Bool {
    get { photoSheetPresentation.restoresFocus }
    nonmutating set { photoSheetPresentation.restoresFocus = newValue }
  }
  var photoSheetKeepsMenu: Bool {
    get { photoSheetPresentation.keepsMenu }
    nonmutating set { photoSheetPresentation.keepsMenu = newValue }
  }
  var photoSheetMenuTakesBack: Bool {
    get { photoSheetPresentation.menuTakesBack }
    nonmutating set { photoSheetPresentation.menuTakesBack = newValue }
  }
  var photoSheetRestingComposer: CGRect? {
    get { photoSheetPresentation.restingComposer }
    nonmutating set { photoSheetPresentation.restingComposer = newValue }
  }
  var photoFocusReturn: SessionFeature.State.TaskIdentity? {
    get { photoSheetPresentation.focusReturn }
    nonmutating set { photoSheetPresentation.focusReturn = newValue }
  }

  // MARK: Photo sheet (New Plus Menu)

  /// Photos as a sheet the menu's glass grows into (ChatGPT's): Apple's
  /// photo picker inline, with Back, the camera and Add along its foot. The
  /// menu's rows blur out as its content blurs in. It takes the keyboard's
  /// place: the keys go as it grows (the picker runs out of process and
  /// can't be drawn on their window) and come back as it leaves.
  var photoSheetSurface: some View {
    photoSheetMorph(inKeyboardBand: false) { photoSheetContent }
    .photosPicker(
      isPresented: $showsAllPhotos,
      selection: Binding(get: { photoSelection.items }, set: receiveAllPhotos),
      maxSelectionCount: AttachmentPickerButton.maxPhotoSelection,
      selectionBehavior: .ordered,
      matching: store.supportsFileUploads ? .any(of: [.images, .videos]) : .images,
      photoLibrary: .shared()
    )
    .onGeometryChange(for: CGSize.self) { $0.size } action: { oldSize, newSize in
      guard photoSheet.isOpening, oldSize != .zero, oldSize != newSize else { return }
      let compactTop = photoSheetCompactTop(composer: attachmentMenuAnchors.composer)
      let ceiling = headerHeight + ModelPickerTunables.headerGap.value
      photoSheetDetent.compactTop = compactTop
      photoSheetDetent.ceiling = ceiling
      photoSheetDetent.top = photoSheetDetent.isExpanded ? ceiling : compactTop
    }
    .onChange(of: photoSheet.isShown) { _, shown in
      // Folded away: the menu's place is its own again.
      if !shown {
        photoSheetKeepsMenu = false
        photoSheetMenuTakesBack = false
        photoSheetFoldsToComposer = false
        photoSheetDetent.isExpanded = false
        finishPhotoFocusReturn()
        releasePhotoSheetKeyboardPlace(expectingKeyboard: false, animated: true)
      }
    }
    .onChange(of: showsAllPhotos) { _, shown in
      if !shown { finishPhotoFocusReturn() }
    }
  }

  private var photoSheetContent: some View {
    PlusPhotoSheetContent(
      camera: plusCamera,
      isExpanded: photoSheetDetent.isExpanded,
      onPickerFrame: { [photoSheetPresentation] frame in
        if photoSheetPresentation.pickerFrame != frame { photoSheetPresentation.pickerFrame = frame }
      },
      onDrag: dragPhotoSheet,
      onDragEnded: { settlePhotoSheet(predicted: $0, velocity: $1) },
      onDragCancelled: { settlePhotoSheet(predicted: nil, velocity: 0) },
      onToggleExpand: togglePhotoSheetExpand,
      onDismiss: { closePhotoSheet() }
    )
  }

  var photoPickerLayer: some View {
    PlusPhotoPickerLayer(
      selection: photoSelection,
      morph: photoSheet,
      camera: plusCamera,
      frame: photoSheetPresentation.pickerFrame,
      allowsVideos: store.supportsFileUploads,
      generation: photoSheetPresentation.pickerGeneration,
      onDismiss: { closePhotoSheet() }
    )
  }

  /// No menu, sheet or camera up: nothing in the + menu's overlay is there to read.
  var plusMenuRests: Bool {
    attachmentMenu == .closed && !photoSheet.isShown && !plusCamera.expanded
  }

  /// The sheet's morph where the keyboard covers it: the same springs on the
  /// keyboard's own surface, for the menu's rows and glass that cross into
  /// the keys as the sheet grows out of the menu and folds back onto it
  /// (Kit: “the menu is cut off and then it kind of appears”).
  var photoSheetKeyboardBand: some View {
    KeyboardBandSurface(isActive: attachmentMenu == .menu || photoSheet.isShown, takesTouches: false) {
      photoSheetMorph(inKeyboardBand: true) { EmptyView() }
    }
  }

  private func photoSheetMorph<Content: View>(
    inKeyboardBand band: Bool, @ViewBuilder content: @escaping () -> Content
  ) -> ComposerMorphSurface<Content> {
    let shown = photoSheet.isShown
    let top = photoSheetDetent.top
    let ceiling = headerHeight + ModelPickerTunables.headerGap.value
    let tracksSource = shown || attachmentMenu != .closed
    let menuSource = !tracksSource ? .zero : (shown && photoSheetSource != .zero)
      ? photoSheetSource
      : (attachmentMenuAnchors.menu == .zero ? photoSheetSource : attachmentMenuAnchors.menu)
    let seed = tracksSource ? attachmentMenuAnchors.seed : .zero
    let column = attachmentMenuAnchors.composer
    return ComposerMorphSurface(
      morph: photoSheet,
      source: menuSource,
      openedFrom: photoSheetSource == .zero ? nil : photoSheetSource,
      landsOn: photoSheetLandsOn,
      sourceRadius: AttachmentMenuMetrics.cornerRadius,
      target: { screen in
        let wide = screen.width > 600
        return ComposerMorphGeometry.sheet(top: top, column: wide ? column : nil, screen: screen, ceiling: ceiling)
      },
      contentKey: AnyHashable(photoSheetDetent.isExpanded),
      traceName: band ? "photo-band" : "photo-sheet",
      foot: band ? nil : AnyView(PlusPhotoSheetFoot(
        selection: photoSelection,
        camera: plusCamera,
        isExpanded: photoSheetDetent.isExpanded,
        onBack: backFromPhotoSheet,
        onCamera: openPlusCamera,
        onAllPhotos: openAllPhotos,
        onAdd: addPickedPhotos
      )),
      outgoing: photoSheetMenuRows,
      outgoingKey: AnyHashable(attachmentMenuItems),
      outgoingReturns: attachmentMenu == .menu && !photoSheetFoldsToComposer,
      outgoingAlignedToBottom: false,
      seed: seed,
      seedRadius: AttachmentMenuMetrics.seedSize / 2,
      continuousGlass: true,
      dismissesDown: photoSheetFoldsToComposer,
      stretchesUpward: true,
      translatesDownward: photoSheetDetent.dragOriginExpanded == false,
      backdropBlur: band || reduceTransparency ? 0 : ComposerMorphTunables.photoBackdropBlur.value,
      backdropDim: band ? 0 : ComposerMorphTunables.photoBackdropDim.value * (reduceTransparency ? 1.6 : 1),
      onDismiss: { closePhotoSheet() },
      content: content
    )
  }

  private func openAllPhotos() {
    guard photoSheet.isOpen else { return }
    showsAllPhotos = true
  }

  /// Ordered selection publishes on Add, not on every tap: the whole
  /// selection, which the composer then follows (`syncPickedPhotos`). The
  /// sheet stays underneath Apple's modal, so Cancel/interactive dismissal
  /// preserves it.
  private func receiveAllPhotos(_ items: [PhotosPickerItem]) {
    photoSelection.items = items
    photoSheetPresentation.pickerGeneration += 1
    guard !items.isEmpty, photoSheet.isOpen else { return }
    showsAllPhotos = false
    closePhotoSheet()
  }

  /// Add: the picked photos are already in the composer, so the sheet goes,
  /// handing the keyboard back if it was up.
  func addPickedPhotos() {
    guard photoSheet.isOpen else { return }
    attachmentMenuPress.addPressed()
    closePhotoSheet()
  }

  private func openPlusCamera() {
    guard photoSheet.isOpen else { return }
    if scrollEdgeBridge.sendTransition.input?.isFirstResponder == true { dismissComposerKeyboard() }
    withAnimation(Motion.panelOpen.animation(reduceMotion: reducedMotion)) {
      plusCamera.expanded = true
    }
  }

  /// The sheet's resting top: tall enough, standing on the screen's bottom,
  /// for `pickers.photos.rows` of the picker's grid between the grabber and
  /// the foot, or higher for `pickers.photos.height`, never above the header.
  func photoSheetCompactTop(composer: CGRect) -> CGFloat {
    let ceiling = headerHeight + ModelPickerTunables.headerGap.value
    guard let window = scrollEdgeBridge.sendTransition.input?.window ?? activeSceneWindow() else { return ceiling }
    let bounds = window.bounds
    let wide = bounds.width > 600 && composer.width > 0
    let width = wide ? composer.width : bounds.width - ComposerMorphTunables.sideInset.value * 2
    let floor = bounds.height - ComposerMorphTunables.bottomInset.value
    var top = floor - PlusPhotoSheetContent.height(rows: PickerTunables.photoRows.value, width: width)
    let share = PickerTunables.photoHeight.value
    if share > 0 { top = min(top, bounds.height * (1 - share)) }
    return max(top, ceiling)
  }

  private var photoSheetMenuRows: AnyView {
    let unified = ComposerMorphGeometry.unifiedMenuState(
      menuShown: attachmentMenu == .menu,
      morph: photoSheet,
      dismissesDown: photoSheetFoldsToComposer
    )
    let isInteractive = unified.menuInteractive
    let buttonCenterX = attachmentMenuAnchors.buttonCenterXInMenu
    let highlighted = isInteractive ? attachmentMenuPress.highlighted : nil
    let entranceProgress = unified.entranceProgress
    return AnyView(
      PlusMenuRowsHost(
        items: attachmentMenuItems,
        buttonCenterX: buttonCenterX,
        highlighted: highlighted,
        isInteractive: isInteractive,
        entranceProgress: entranceProgress,
        menuWidth: attachmentMenuAnchors.menu.width,
        onChoose: tapAttachmentRow
      )
      .equatable()
    )
  }

  func openPhotoSheet() {
    let menu = attachmentMenuAnchors.menu
    guard menu != .zero else { return }
    photoSheetMenuTakesBack = false
    photoFlights.cancelAll()
    let composer = attachmentMenuAnchors.composer
    let hadKeyboard = messageFieldFocused || attachmentMenuRestoresFocus || scrollEdgeBridge.sendTransition.input?.isFirstResponder == true
    let compactTop = photoSheetCompactTop(composer: composer)
    let ceiling = headerHeight + ModelPickerTunables.headerGap.value
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still) {
      if !photoSheet.isOpening {
        photoSheetSource = menu
      }
      photoSheetDetent.open(compactTop: compactTop, ceiling: ceiling)
      photoSheetFoldsToComposer = false
    }
    photoFocusReturn = nil
    photoSheetRestoresFocus = hadKeyboard
    // Where the composer rests with the keyboard up: the sheet folds, and a
    // photo taken with its camera flies, to its place there as the keyboard
    // comes back.
    photoSheetRestingComposer = hadKeyboard && scrollEdgeBridge.composerFrame != .zero ? scrollEdgeBridge.composerFrame : nil
    // The menu itself doesn't give the keyboard back: the sheet does.
    attachmentMenuRestoresFocus = false
    #if DEBUG
    ComposerMorphTrace.begin("photo-sheet", phase: "open")
    #endif
    // The keys go as it grows, in its spring's turn, and the transcript keeps
    // their place until they come back (ChatGPT's: the sheet takes it).
    if hadKeyboard, !photoSheetPresentation.holdsKeyboardPlace {
      photoSheetPresentation.holdsKeyboardPlace = true
      scrollEdgeBridge.holdKeyboardPlace()
    }
    let openAnimation = Motion.panelOpen.animation(reduceMotion: reducedMotion)
    photoSheet.armThenOpen(
      openAnimation,
      contentDelay: ComposerMorphTunables.photoContentDelay.value
    ) {
      #if DEBUG
      ComposerMorphTrace.mark("photo-sheet", "prepared")
      #endif
    } launch: {
      if messageFieldFocused || scrollEdgeBridge.sendTransition.input?.isFirstResponder == true {
        dismissComposerKeyboard()
      }
    } opened: {
      #if DEBUG
      ComposerMorphTrace.mark("photo-sheet", "spring")
      #endif
    }
  }

  private func dragPhotoSheet(_ translation: CGFloat) {
    guard photoSheet.isOpen else { return }
    photoSheetDetent.ceiling = headerHeight + ModelPickerTunables.headerGap.value
    if photoSheetDetent.compactTop <= 0 {
      photoSheetDetent.compactTop = photoSheetCompactTop(composer: attachmentMenuAnchors.composer)
    }
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still) {
      photoSheet.drag = photoSheetDetent.dragChanged(translation)
    }
  }

  private func settlePhotoSheet(predicted: CGFloat?, velocity: CGFloat) {
    guard photoSheet.isOpen, photoSheet.drag != 0 else { return }
    photoSheetDetent.ceiling = headerHeight + ModelPickerTunables.headerGap.value
    if photoSheetDetent.compactTop <= 0 {
      photoSheetDetent.compactTop = photoSheetCompactTop(composer: attachmentMenuAnchors.composer)
    }
    photoSheetDetent.drag = photoSheet.drag
    var nextDetent = photoSheetDetent
    switch nextDetent.settle(predicted: predicted, velocity: velocity) {
    case .close:
      photoSheetDetent = nextDetent
      closePhotoSheet(velocity: velocity)
    case .stay(_, _, let initialVelocity):
      // Let go: it settles on the release spring, carrying the finger's speed.
      let spring = ComposerMorph.scaled(Motion.release.animation(initialVelocity: initialVelocity, reduceMotion: reducedMotion))
      withAnimation(spring) {
        photoSheetDetent = nextDetent
        photoSheet.drag = 0
      }
    }
  }

  private func togglePhotoSheetExpand() {
    guard photoSheet.isOpen else { return }
    photoSheetDetent.ceiling = headerHeight + ModelPickerTunables.headerGap.value
    if photoSheetDetent.compactTop <= 0 {
      photoSheetDetent.compactTop = photoSheetCompactTop(composer: attachmentMenuAnchors.composer)
    }
    var nextDetent = photoSheetDetent
    _ = nextDetent.toggle()
    withAnimation(ComposerMorph.scaled(Motion.layout.animation(nextDetent.isExpanded ? .enter : .exit, reduceMotion: reducedMotion))) {
      photoSheetDetent = nextDetent
      photoSheet.drag = 0
    }
  }

  /// Back to the menu: the sheet folds onto the menu's glass, which (and
  /// whose rows) come back as it lands, with the keyboard if it was up.
  func backFromPhotoSheet() {
    guard photoSheet.isOpening else { return }
    #if DEBUG
    ComposerMorphTrace.begin("photo-sheet", phase: "close")
    #endif
    let restores = photoSheetRestoresFocus
    photoFocusReturn = restores ? store.taskIdentity : nil
    photoSheetRestoresFocus = false
    attachmentMenuRestoresFocus = restores
    photoSheetFoldsToComposer = false
    plusCamera.expanded = false
    let animation = Motion.panelClose.animation(reduceMotion: reducedMotion)
    photoSheetLandsOn = photoSheetSource == .zero ? nil : photoSheetSource
    guard restores else {
      // On the next turn, after the tap's commit: started in it, a busy frame
      // spent most of the spring before its first frame drew.
      photoSheet.launchThenFold(animation, reduceMotion: reducedMotion) {} edge: {
        nil
      } landed: {
        handMenuBackOnLanding()
      }
      return
    }
    // The keyboard went as the sheet opened: unless it's somehow still up,
    // the sheet's edge rides its curve as it comes back.
    let keyboardStayed = scrollEdgeBridge.sendTransition.input?.isFirstResponder == true
    var raised = false
    photoSheet.launchThenFold(animation, reduceMotion: reducedMotion) {
      raised = raiseMessageKeyboard()
      if !raised { photoSheetLandsOn = nil }
    } edge: {
      raised && !keyboardStayed ? DockedKeyboard.focusAnimation : nil
    } landed: {
      handMenuBackOnLanding()
    }
    releasePhotoSheetKeyboardPlace(expectingKeyboard: true, animated: true)
  }

  /// The menu takes its glass back as the fold lands, in that commit: until
  /// then its window stays retired and the card sits under the returning
  /// keyboard (Kit: “it's like not over the thing”).
  private func handMenuBackOnLanding() {
    guard !photoSheetFoldsToComposer else { return }
    // One commit: the menu's window comes up and draws in it
    // (`PlusMenuWindowBridge` lays out on resume) as the sheet goes. Kept
    // 50 ms longer, the sheet's glass stacked under the menu's and flashed
    // brighter (Kit, Oct 23: “a weird flash”).
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still) {
      photoSheetMenuTakesBack = true
      photoSheet.reset()
    }
  }

  /// Dismisses the sheet and the menu (Add, the ×, a tap outside, or dragging
  /// down): the sheet scales into the + and fades, keeping its content sharp,
  /// and the keyboard comes back if it was up.
  func closePhotoSheet(velocity: CGFloat = 0, completion: @escaping () -> Void = {}) {
    guard photoSheet.isOpening else { return }
    #if DEBUG
    ComposerMorphTrace.begin("photo-sheet", phase: "close")
    #endif
    let restores = photoSheetRestoresFocus
    var destination = attachmentMenuAnchors.seed
    if restores, let rest = photoSheetRestingComposer {
      // Fold toward the + above the returning keyboard, not its stale position
      // at the screen floor. Attachment growth changes the top, not this foot.
      destination = destination.offsetBy(
        dx: rest.minX - attachmentMenuAnchors.composer.minX,
        dy: rest.maxY - attachmentMenuAnchors.composer.maxY
      )
    }
    photoFocusReturn = restores ? store.taskIdentity : nil
    let initialVelocity = PlusPhotoSheetDetent.normalizedInitialVelocity(
      velocity: velocity,
      from: photoSheetDetent.top + photoSheet.drag,
      to: attachmentMenuAnchors.seed.minY
    )
    attachmentMenuRestoresFocus = false
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still) {
      photoSheetFoldsToComposer = true
      photoSheetLandsOn = destination
      plusCamera.expanded = false
    }
    withAnimation(AttachmentMenuMotion.close(reduceMotion: reducedMotion)) { attachmentMenu = .closed }
    // The sheet folds into the composer on the panel close, carrying the throw.
    let animation = Motion.panelClose.animation(initialVelocity: initialVelocity, reduceMotion: reducedMotion)
    if restores {
      let screen = store.taskIdentity
      #if DEBUG
      PhotoReturnTrace.mark("focus-before")
      #endif
      _ = restoreFocusAfterModelList(screen: screen)
      #if DEBUG
      PhotoReturnTrace.mark("focus-after")
      #endif
    }
    releasePhotoSheetKeyboardPlace(expectingKeyboard: restores, animated: true)
    // Keep expansion owned by the photo sheet through UIKit's synchronous
    // layout. Clearing it before focus arrived collapsed the composer by
    // 44 pt, then expanded it again in the keyboard's first frame.
    photoSheetRestoresFocus = false
    photoSheet.fold(animation, reduceMotion: reducedMotion, contentFollowsFold: true, completion: completion)
    #if DEBUG
    PhotoReturnTrace.mark("fold-started")
    #endif
  }

  /// Dismisses the sheet downward where something else closed the menu.
  func foldPhotoSheet() {
    photoFocusReturn = nil
    photoSheetRestoresFocus = false
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still) {
      photoSheetFoldsToComposer = true
      photoSheetLandsOn = attachmentMenuAnchors.seed
      plusCamera.expanded = false
    }
    photoSheet.fold(
      Motion.panelClose.animation(reduceMotion: reducedMotion),
      reduceMotion: reducedMotion,
      contentFollowsFold: true
    )
    releasePhotoSheetKeyboardPlace(expectingKeyboard: false, animated: true)
  }

  func resetPhotoSheet() {
    photoFocusReturn = nil
    showsAllPhotos = false
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still) {
      photoSheet.reset()
      photoSheetDetent = PlusPhotoSheetDetent()
      photoSheetFoldsToComposer = false
      plusCamera.expanded = false
    }
    photoFlights.cancelAll()
    photoSheetRestoresFocus = false
    photoSheetKeepsMenu = false
    releasePhotoSheetKeyboardPlace(expectingKeyboard: false, animated: false)
  }

  private func releasePhotoSheetKeyboardPlace(expectingKeyboard: Bool, animated: Bool) {
    guard photoSheetPresentation.holdsKeyboardPlace else { return }
    photoSheetPresentation.holdsKeyboardPlace = false
    scrollEdgeBridge.releaseKeyboardPlace(
      expectingKeyboardReturn: expectingKeyboard || scrollEdgeBridge.sendTransition.input?.isFirstResponder == true,
      animated: animated && !reducedMotion
    )
  }

  /// The hidden composer can reject the first responder handoff during the
  /// fold. Retry once it is reachable, after both photo presentations finish.
  private func finishPhotoFocusReturn() {
    guard !photoSheet.isShown, !showsAllPhotos, let screen = photoFocusReturn else { return }
    photoFocusReturn = nil
    guard store.taskIdentity == screen, scenePhase == .active else { return }
    if attachmentMenu == .menu {
      _ = raiseMessageKeyboard(screen: screen)
    } else {
      _ = restoreFocusAfterModelList(screen: screen)
    }
  }

  /// The message field takes the keyboard back with the menu still up.
  private func raiseMessageKeyboard(screen: SessionFeature.State.TaskIdentity? = nil) -> Bool {
    let target = screen ?? store.taskIdentity
    guard store.taskIdentity == target, scenePhase == .active, attachmentMenu == .menu,
          let field = scrollEdgeBridge.sendTransition.input, field.window != nil, field.isReachable(ignoringFade: true)
    else { return false }
    if let dismissing = MessageFieldFocusHandback.dismissingSheet(above: field) {
      deferFocusUntilSheetDismissed(dismissing) {
        _ = raiseMessageKeyboard(screen: target)
      }
      return false
    }
    photoSheetKeepsMenu = true
    guard MessageFieldFocusHandback.attempt(field, sessionSheetDismissing: false) == .raised else {
      photoSheetKeepsMenu = false
      return false
    }
    if !messageFieldFocused {
      messageFieldFocused = true
    }
    return true
  }

  func captureCameraPhoto(_ data: Data, in containerFrame: CGRect? = nil) {
    let batchID = UUID()
    let attachmentID = UUID()
    let photoID = "camera-\(attachmentID.uuidString)"
    let flies = !reducedMotion
    let rest = photoSheet.isOpening && photoSheetRestoresFocus ? photoSheetRestingComposer : nil
    let arrival: Animation = flies ? PhotoFlightTunables.rowAnimation : Motion.layout.animation(reduceMotion: reducedMotion)
    let fallbackWindow: UIWindow? = if containerFrame != nil, scrollEdgeBridge.sendTransition.input?.window == nil {
      activeSceneWindow()
    } else {
      nil
    }
    let hostWindow = scrollEdgeBridge.sendTransition.input?.window ?? fallbackWindow
    imageImporter.cancel()
    if flies, let composer = scrollEdgeBridge.composerFrame, !composer.isEmpty {
      let sourceFrame: CGRect = if let containerFrame {
        PlusCameraPresentation.squareCaptureFrame(
          in: containerFrame.isEmpty ? (hostWindow.map { $0.convert($0.bounds, to: nil) } ?? .zero) : containerFrame
        )
      } else {
        plusCamera.captureSourceFrame(fallback: composer)
      }
      if sourceFrame != .zero {
        photoFlights.source(
          photoID,
          PhotoFlights.Source(
            frame: sourceFrame,
            radius: PlusCameraTunables.captureRadius.value,
            image: UIImage(data: data),
            isEphemeral: true
          )
        )
      }
    }
    if photoSheet.isOpening { closePhotoSheet() }
    let holdsRow = flies && store.pendingAttachments.isEmpty && store.pendingFiles.isEmpty
      && photoFlights.reservedAttachments.isEmpty
    withAnimation(arrival) {
      photoFlights.reserve([attachmentID], batch: batchID, holdingRow: holdsRow)
    }
    photoFlights.revealHeldRow(arrival)
    if flies {
      photoFlights.anchor = scrollEdgeBridge.sendTransition.input
      photoFlights.launch(
        [(photo: photoID, attachment: attachmentID)],
        batch: batchID,
        restingComposer: rest,
        fallbackWindow: fallbackWindow
      )
    }
    startImageImport(
      [.loader({ data }, attachmentID: attachmentID)],
      batch: batchID,
      arrival: arrival,
      onAdded: focusComposer
    )
  }

  private func activeSceneWindow() -> UIWindow? {
    let scene = ActiveScene.current
      ?? UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
    let windows = scene?.windows ?? []
    return windows.first { $0.isKeyWindow && $0.windowLevel == .normal }
      ?? windows.first { !$0.isHidden && $0.windowLevel == .normal }
  }

  /// Picker taps attach immediately: images on the inline image path,
  /// videos as uploads. Deselecting removes the attachment.
  func syncPickedPhotos() {
    let change = photoSelection.reconcile()
    let landed = composerAttachmentIDs
    change.removed.forEach(removeComposerAttachment)
    for video in change.added where video.isVideo {
      startFileImport([.photosPickerItem(video.item, id: video.id)], onFailed: {
        photoSelection.drop([video.id])
      })
    }
    let droppedLoading = imageImporter.isLoading && change.removed.contains { !landed.contains($0) }
    guard droppedLoading || change.added.contains(where: { !$0.isVideo }) else { return }
    // One import at a time: restart it with every selected image still loading.
    let present = composerAttachmentIDs
    let images = photoSelection.selectedImages.filter { !present.contains($0.id) }
    guard !images.isEmpty else { return imageImporter.cancel() }
    startImageImport(images.map { .photosPickerItem($0.item, attachmentID: $0.id) })
  }

  func removeComposerAttachment(_ id: UUID) {
    withAnimation(Motion.collapse.animation(reduceMotion: reducedMotion)) {
      if let index = store.pendingAttachments.firstIndex(where: { $0.id == id }) {
        _ = store.send(.attachmentRemoved(index))
      } else if store.pendingFiles.contains(where: { $0.id == id }) {
        _ = store.send(.fileRemoved(id))
      }
    }
  }

  /// Ends typing in the composer (or the answer it's become).
  func endTextFocus() {
    withAnimation(composerFocusAnimation) {
      messageFieldFocused = false
    }
  }

  /// Rides the keyboard's own curve; none under Reduce Motion or while the
  /// drawer holds the keyboard.
  var composerFocusAnimation: Animation? {
    DockedKeyboard.focusAnimation
  }

  /// `point`, in `AttachmentMenuAnchors.space`, in window coordinates.
  private func composerWindowPoint(_ point: CGPoint) -> CGPoint? {
    let rect = attachmentMenuAnchors.composer
    guard rect != .zero, let composerFrame = scrollEdgeBridge.composerFrame, composerFrame != .zero else { return nil }
    return CGPoint(x: point.x - rect.minX + composerFrame.minX, y: point.y - rect.maxY + composerFrame.maxY)
  }

  /// A drag on the composer that starts on or near its text selection is the
  /// selection's, even just outside the text view, where a handle hangs.
  func composerSelectionClaims(_ point: CGPoint) -> Bool {
    guard let textView = scrollEdgeBridge.sendTransition.input as? ImagePasteTextView, textView.window != nil,
          let windowPoint = composerWindowPoint(point) else { return false }
    return textView.selectionClaims(textView.convert(windowPoint, from: nil))
  }

  func composerSwipeUpBandContains(_ point: CGPoint) -> Bool {
    let rect = attachmentMenuAnchors.composer
    guard rect != .zero, rect.contains(point), !composerSwipeYields(from: point) else { return false }
    let textView = scrollEdgeBridge.sendTransition.input as? ImagePasteTextView
    if let textView, textView.window != nil, textView.bounds.width > 0,
       let globalPoint = composerWindowPoint(point) {
      let textFrame = textView.convert(textView.bounds, to: nil)
      if composerPresentation.expanded, store.requestBar == nil {
        return globalPoint.y >= textFrame.minY && globalPoint.y <= textFrame.maxY
      }
      return globalPoint.x >= textFrame.minX && globalPoint.x <= textFrame.maxX
    }
    if composerPresentation.expanded, store.requestBar == nil {
      let controlsHeight = ComposerTunables.innerVertical.value + ComposerLayout.configuredRowHeight + ComposerLayout.expandedRowGap
      let maxY = rect.maxY - controlsHeight
      let minY = textView.map { $0.bounds.height > 0 ? max(rect.minY, maxY - $0.bounds.height) : rect.minY } ?? rect.minY
      return point.y >= minY && point.y <= maxY
    }
    return false
  }

  @discardableResult
  static func performSwipeUpFocus(
    store: StoreOf<SessionFeature>,
    textView: ImagePasteTextView?,
    messageFieldFocused: Bool,
    isCatchUpCard: Bool = false,
    composerSwipeYields: Bool
  ) -> Bool {
    guard let textView,
          textView.window != nil,
          textView.isReachable(ignoringFade: false),
          !DrawerKeyboardHold.isHeld(textView),
          !messageFieldFocused, !isCatchUpCard,
          !textView.isSuppressingFocusAfterSwipe,
          !textView.isFocusingFromSwipe,
          !composerSwipeYields,
          !store.isPreparingDictation, !store.isDictating
    else { return false }
    textView.markFocusingFromSwipe()
    store.send(.composerSwipedUp)
    return true
  }

  func focusComposerFromSwipe() {
    Self.performSwipeUpFocus(
      store: store,
      textView: scrollEdgeBridge.sendTransition.input as? ImagePasteTextView,
      messageFieldFocused: messageFieldFocused,
      isCatchUpCard: onCatchUpOpen != nil,
      composerSwipeYields: composerSwipeYields
    )
  }

  func dismissComposerKeyboard() {
    photoFlights.clearRestingComposer()
    // With several windows (Multiple Windows), only the one in use.
    let scenes = ActiveScene.current.map { [$0] } ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
    for scene in scenes {
      for window in scene.windows { window.endEditing(true) }
    }
    UIApplication.shared.sendAction(
      #selector(UIResponder.resignFirstResponder),
      to: nil,
      from: nil,
      for: nil
    )
    endTextFocus()
  }

  func cancelImageImport() {
    imageImporter.cancel()
    attachmentError = nil
  }
}
