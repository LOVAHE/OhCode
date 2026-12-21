import ComposableArchitecture
#if DEBUG && canImport(HotReloadUI)
import HotReloadUI
#endif
import SwiftUI

#if DEBUG && canImport(HotReloadUI)
@HotReloadable
#endif
struct HomeView: View {
  @Bindable var store: StoreOf<HomeFeature>
  @Environment(\.scenePhase) var scenePhase
  @Environment(\.accessibilityReduceMotion) var reducedMotion
#if !APP_STORE
  @Environment(\.composerPlaygroundBridge) private var composerPlaygroundBridge
#endif
  @Dependency(\.haptics) var haptics
  @State var isSessionDrawerPresented: Bool
  /// True when an app-level sheet, alert, or onboarding covers Home in this window.
  let isBlockedByAppOverlay: Bool

  init(
    store: StoreOf<HomeFeature>,
    initiallyOpenDrawer: Bool = false,
    isBlockedByAppOverlay: Bool = false
  ) {
    self.store = store
    _isSessionDrawerPresented = State(initialValue: initiallyOpenDrawer)
    self.isBlockedByAppOverlay = isBlockedByAppOverlay
  }
  /// The session last chosen in the drawer, until it's the one shown.
  @State var chosenSessionID: String?
  /// The window's own (Multiple Windows); one window's is the saved setting.
  private var isSidebarShown: Bool { store.isSidebarShown }
  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceTransparency) var reducedTransparency
  @Environment(\.colorSchemeContrast) var contrast
  @State var pinDrag = DrawerPinDrag()
  /// New Session and Settings, measured, so the last row scrolls clear of
  /// them at any text size.
  @State var drawerControlsHeight: CGFloat = 50
  /// New Session's width, for the target over its raised part.
  @State var drawerNewSessionWidth: CGFloat = 0
  /// How far the drawer's list has scrolled beneath its title.
  @State var headerScroll = DrawerHeaderScrollState()
  @State var timeReveal = DrawerTimeReveal()
  /// How far the rows slide to uncover their times.
  @ScaledMetric(relativeTo: .footnote) private var timeRevealReach: CGFloat = 76
  @State private var catchUpProxy = CatchUpStageProxy()
  /// Counts the times leaving Catch Up hands VoiceOver back to its row.
  @State var catchUpFocusRequests = 0
  @State private var catchUpPreviews = CatchUpPreviewStores()
  @Shared(.savedServers) private var savedServers
  @SharedReader(.sessionNavigationStyle) var navigationStyle
  @State var serverSwap = ServerSwapMotion()
  /// The header shows the search field in place of the title.
  @State var search = DrawerSearchState()
  @State var shortcutMotion = DrawerShortcutMotion()
  #if DEBUG || PERF
  @State var controlsTrace = DrawerControlsTrace()
  #endif
  /// The window's bottom safe area, which never includes the keyboard
  /// (`SessionDrawerContainer.onWindowBottomInset`, OC-528).
  @State private var drawerWindowBottom: CGFloat?
  /// Manage Servers… opens Settings at its server page.
  @State var settingsFocusesServers = false
  @State var isTabSearching = false
  @State var tabSearchScope: SessionSearchScope = .sessions
  @State var tabReselect = SessionTabReselect()
  @State private var settingsCover = SettingsCover()

  // The body is split so each piece type-checks quickly: as one chain of
  // modifiers it took the type checker over fifteen seconds.
  private var homeLayout: some View {
    GeometryReader { geometry in
      // An iPad-wide window lists the sessions in a sidebar beside the
      // session, shown or hidden with the header's button; anything
      // narrower slides the phone's drawer under it.
      let usesSidebar = geometry.size.width >= SidebarMetrics.minimumWindowWidth
      // Three quarters of a phone; on an iPad's wider window, no wider than
      // a sidebar.
      let drawerWidth: CGFloat = usesSidebar ? SidebarMetrics.width : min(geometry.size.width * 0.83, 400)
      if let sessionStore = store.scope(\.sessionDetail, action: \.sessionDetail.presented) {
        let sidebarShown: Bool? = usesSidebar ? isSidebarShown : nil
        let drawerPresented: Binding<Bool> = usesSidebar ? .constant(false) : $isSessionDrawerPresented
        let onCatchUpOpen: (() -> Void)? = store.catchUp == nil ? nil : { _ = store.send(.catchUpOpenTapped) }
        let openSessions = {
          if sidebarShown != true { _ = UIResponder.current?.resignFirstResponder() }
          if usesSidebar {
            store.send(.settings(.sidebarToggled))
          } else {
            setSessionDrawerPresented(true)
          }
        }
        let noticeTapped = { (target: InAppNotice.Target) in
          if target == .drawer, !usesSidebar { openSessions() }
          store.send(.inAppNoticeTapped)
        }
        let isTabbed = navigationStyle.showsTabBar
        let sessionContent = SessionTabs(
          store: store,
          keyboard: drawerKeyboard,
          windowBottomInset: drawerWindowBottom ?? 0,
          isTabbed: isTabbed,
          sidebarShown: sidebarShown,
          focusesServers: settingsFocusesServers,
          reselect: tabReselect,
          isSearching: $isTabSearching,
          searchScope: $tabSearchScope,
          onSelect: { tabTapped($0) },
          onOpenSessions: openSessions,
          onNoticeTapped: noticeTapped,
          onOpenSession: { openTabSearchResult($0) },
          onEndSearch: { endTabSearch() }
        ) {
          SessionView(
            store: sessionStore,
            onOpenSessions: openSessions,
            onNoticeTapped: noticeTapped,
            onCatchUpOpen: onCatchUpOpen,
            listContext: openSessionContext,
            onConnectionAction: serverConnectionAction,
            sidebarShown: sidebarShown,
            isChatTab: isTabbed
          )
        }
        SessionDrawerContainer(
          isPresented: drawerPresented,
          width: drawerWidth,
          sidebarShown: sidebarShown,
          reducedMotion: reducedMotion,
          content: sessionContent,
          drawer: DeferredDrawerContent {
            sessionDrawer(width: drawerWidth, insets: drawerInsets(geometry.safeAreaInsets))
              // The sidebar's edge against the session.
              .overlay(alignment: .trailing) {
                if usesSidebar {
                  Rectangle()
                    .fill(Color(.separator))
                    .frame(width: 1 / displayScale)
                    .ignoresSafeArea()
                }
              }
              .ignoresSafeArea()
          },
          chrome: catchUpChrome,
          preview: { catchUpPreview($0, sidebarShown: usesSidebar ? isSidebarShown : nil) },
          catchUp: catchUpStage,
          catchUpProxy: catchUpProxy,
          catchUpTuning: store.catchUp != nil ? CatchUpTunables.layoutSnapshot() : CatchUpLayoutTuning(),
          onArrived: {
            if !$0 { pinDrag.cancelDrag(immediate: true) }
            // The Archived page belongs to one visit too: once the drawer is
            // shut, it opens on the session list again.
            if !$0, store.archiveStatus.archived.isShown { store.send(.archive(.archived(.pageShown(false)))) }
            if $0, search.isSearching, !search.isFocused { search.requestFocus() }
            store.send(.sessionDrawerArrived(isOpen: $0))
          },
          onCommitted: { [haptics] in haptics.play(.snap) },
          onTouchDown: { [haptics] in haptics.prepare(.snap) },
          onReveal: { [timeReveal, timeRevealReach, reducedMotion] in
            timeReveal.update($0, reach: timeRevealReach, reducedMotion: reducedMotion)
          },
          onWindowBottomInset: { bottom in
            if drawerWindowBottom != bottom { drawerWindowBottom = bottom }
          },
          contentSessionID: DrawerKeyboard.closingSession(chosen: chosenSessionID, shown: selectedSessionID),
          pages: stackPages(root: sessionStore, sidebarShown: sidebarShown).map(\.page),
          isCovered: store.coversSessionWithPage,
          settingsCover: settingsCover,
          onPagesPopped: { depth in
            // The reader went back one page: a web page closes; a subagent
            // pops to the screen beneath it.
            let entries = stackPages(root: sessionStore, sidebarShown: nil)
            guard entries.indices.contains(depth) else {
              store.send(.subagentsPopped(toDepth: depth))
              return
            }
            switch entries[depth].kind {
            case let .web(owner): owner.send(.browser(.closeTapped))
            case let .subagent(index): store.send(.subagentsPopped(toDepth: index))
            }
          }
        )
        // The hosted drawer and card own the full screen; their own views
        // already account for the safe area with the insets passed above.
        .ignoresSafeArea()
        // Beside a sidebar the drawer button has no label, so In-App
        // Notices acts as Off.
        .onChange(of: usesSidebar, initial: true) { _, sidebar in
          if sidebar { isSessionDrawerPresented = false }
          store.send(.drawerLabelAvailabilityChanged(!sidebar))
        }
        // A computer just paired: open its sessions as the drawer button does.
        .onChange(of: store.opensDrawerForPairing, initial: true) { _, opens in
          guard opens, store.opensDrawerForPairing else { return }
          store.send(.drawerOpenRequestHandled)
          if usesSidebar {
            if !isSidebarShown { store.send(.settings(.sidebarToggled)) }
          } else {
            setSessionDrawerPresented(true)
          }
        }
      }
    }
  }

  /// The drawer's insets with the window's bottom safe area: New Session and
  /// Settings sit on it whatever the keyboard does, even when a reader's
  /// inset goes stale with the keyboard's height (OC-528).
  private func drawerInsets(_ insets: EdgeInsets) -> EdgeInsets {
    guard let drawerWindowBottom else { return insets }
    return EdgeInsets(top: insets.top, leading: insets.leading, bottom: drawerWindowBottom, trailing: insets.trailing)
  }

  private var homePresentation: some View {
    let sessionID: String? = store.topDetail?.session?.id
    return homeLayout
    // The drawer's insets never include the keyboard: its bottom inset pads
    // New Session and Settings, which raised them with the keyboard (and,
    // when that inset went stale, left them in the middle of the drawer).
    .ignoresSafeArea(.keyboard)
    // Settings, sheets, and viewers shown over Home name themselves later,
    // so they win while they're up.
    .screenName(visibleScreenName)
    .screenContext("server", store.server.friendlyName)
    .screenContext("session", sessionID)
    .modifier(SettingsPresentation(
      store: store,
      focusesServers: settingsFocusesServers,
      cover: settingsCover,
      presentsSettings: !navigationStyle.showsTabBar
    ))
    // Keyed by the server: a switch from the drawer swaps Home's state in
    // place, and the new server's Home starts here like a fresh one.
    .task(id: store.server.persistenceID) {
      store.send(.task)
    }
  }

  private var drawerLifecycle: some View {
    homePresentation
    // Search belongs to one visit to the drawer on one server.
    .onChange(of: isSessionDrawerPresented) { (_: Bool, open: Bool) in
      if !open {
        pinDrag.cancelDrag(immediate: true)
        endSearch()
      }
      // A new visit to the drawer starts from the session on screen.
      if open { chosenSessionID = nil }
    }
    .onChange(of: isDrawerVisible) { (_: Bool, visible: Bool) in
      if !visible {
        pinDrag.cancelDrag(immediate: true)
        shortcutMotion.drawerDidHide()
      }
    }
    .onChange(of: store.isSidebarShown) { (_: Bool, shown: Bool) in
      if !shown {
        endSearch()
      }
    }
    .onChange(of: selectedSessionID) { (_: String?, shown: String?) in
      if shown == chosenSessionID { chosenSessionID = nil }
    }
    .onChange(of: store.server.persistenceID) {
      pinDrag.cancelDrag(immediate: true)
      endSearch()
    }
    .onChange(of: store.isSettingsShown) { (_: Bool, shown: Bool) in
      if shown { pinDrag.cancelDrag(immediate: true) }
      if !shown { settingsFocusesServers = false }
    }
    .onChange(of: store.drawerCloseRequests) { closeSessionDrawer() }
#if !APP_STORE
    .onChange(of: composerPlaygroundBridge?.drawerRequestGeneration) { (_: Int?, _: Int?) in
      guard let open = composerPlaygroundBridge?.requestedDrawerOpen else { return }
      setSessionDrawerPresented(open)
    }
#endif
  }

  private var homeLifecycle: some View {
    drawerLifecycle
    // The tuning panel lists what's on screen.
    .tuningContext(tuningContext)
    .task(id: store.server.persistenceID) {
      store.send(.systemPublishRequested)
    }
#if !APP_STORE
    .traceUploads(store.scope(\.traces, action: \.traces))
#endif
    .sendToSheet(store)
    .modifier(SessionKeyboardShortcutsModifier(
      store: store,
      search: search,
      isBlockedByAppOverlay: isBlockedByAppOverlay,
      onSelectSession: { (id: String) in selectSessionFromShortcut(id) },
      onFocusSearch: { focusDrawerSearchFromShortcut() },
      onStartNewSession: { startNewSessionFromDrawer() }
    ))
  }

  var body: some View {
    #if DEBUG
    let _ = { if DrawerPerfProbe.isEnabled { DrawerPerfProbe.homeBodyEvaluations += 1 } }()
    #endif
    let deletionTitle: String = store.pendingDeletion.map { "Delete “\($0.title)”?" } ?? "Delete session?"
    homeLifecycle
    .confirmationDialog(
      deletionTitle,
      isPresented: Binding(
        get: { store.pendingDeletion != nil },
        set: { if !$0 { store.send(.deleteSessionCancelled) } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete", role: .destructive) { store.send(.deleteSessionConfirmed) }
      Button("Cancel", role: .cancel) { store.send(.deleteSessionCancelled) }
    } message: {
      Text("This removes the session from the server for all clients.")
    }
    .renameSessionAlert(
      store.pendingRename,
      onCancel: { store.send(.renameSessionCancelled) },
      onRename: { store.send(.renameSessionSubmitted(sessionID: $0, title: $1)) }
    )
    .onChange(of: scenePhase) { (oldPhase: ScenePhase, phase: ScenePhase) in
      DiagnosticsRecorder.shared.recordMark("app_\(String(describing: phase))", sessionID: nil)
      if phase == .active {
        store.send(.sceneBecameActive)
      } else {
        pinDrag.cancelDrag(immediate: true)
        if oldPhase == .background, phase == .inactive {
          // Coming back: iOS shows the app's last snapshot until its next
          // frame, so what the 30-minute rule chooses is on that frame,
          // swapped in place without motion.
          var still = Transaction(animation: nil)
          still.disablesAnimations = true
          withTransaction(still) { store.send(.sceneWillEnterForeground) }
        }
        // Leaving flushes, and reaching the background drains what came
        // since; coming back (background → inactive) has nothing to save.
        if oldPhase == .active || phase == .background { store.send(.transcriptCacheFlushRequested) }
        if phase == .background { store.send(.sceneEnteredBackground) }
      }
    }
  }

  var selectedSessionID: String? { store.sessionDetail?.session?.id }

  var isDrawerVisible: Bool {
    scenePhase == .active
      && store.catchUp == nil
      && (store.showsDrawerLabel ? (isSessionDrawerPresented || store.isDrawerOpen) : isSidebarShown)
  }

  /// The row the drawer highlights. Catch Up shows its cards in the session's
  /// place, but the drawer behind it still belongs to the session it was
  /// opened from: it fades out, and comes back on Back or Done, with that
  /// row highlighted rather than jumping to each card.
  var drawerSelectedSessionID: String? {
    if let catchUp = store.catchUp { return catchUp.returnSessionID }
    return selectedSessionID
  }

  /// What the session's stack shows, bottom first: each subagent pushed over
  /// the session, and a web page over whichever screen opened it (D-40, Push
  /// In). Back (the back button, the back swipe, VoiceOver's escape) goes to
  /// the screen beneath.
  private func stackPages(
    root: StoreOf<SessionFeature>,
    sidebarShown: Bool?
  ) -> [StackEntry] {
    var entries: [StackEntry] = []
    func web(over owner: StoreOf<SessionFeature>) {
      guard let pageID = owner.browser.pageID else { return }
      let browser = owner.scope(\.browser, action: \.browser)
      entries.append(StackEntry(
        kind: .web(owner),
        page: SessionStackPage(
          id: BrowserPage.stackID(pageID),
          view: AnyView(BrowserPage(store: browser, replyStatus: { owner.browserReplyStatus })),
          yieldsBackSwipe: { browser.canGoBack }
        )
      ))
    }
    web(over: root)
    let children = Array(store.scope(\.subagentStack, action: \.subagentStack))
    for (index, child) in children.enumerated() {
      let session = child.session
      entries.append(StackEntry(
        kind: .subagent(index),
        page: SessionStackPage(
          id: child.navigationID,
          view: AnyView(
            SessionView(
              store: child,
              listContext: SessionListContext(
                project: SessionListContext.project(for: session, in: store.projects),
                defaultDirectory: store.defaultDirectory
              ),
              sidebarShown: sidebarShown,
              onBack: { store.send(.subagentsPopped(toDepth: index)) }
            )
          )
        )
      ))
      web(over: child)
    }
    return entries
  }

  private var openSessionContext: SessionListContext {
    sessionListContext(for: store.sessionDetail?.session)
  }

  private func sessionListContext(for session: OpenCodeSession?) -> SessionListContext {
    let listed = session.flatMap { session in store.sessions.first { $0.id == session.id } }
    let isCatchUp = store.catchUp != nil
    return SessionListContext(
      project: SessionListContext.project(for: session, in: store.projects),
      isPinned: listed.map { store.state.isPinned($0.id) },
      isUnread: listed.map { store.state.isUnread($0) } ?? false,
      isMuted: listed.map { store.state.isMuted($0.id) } ?? false,
      isOpenAtLaunch: listed.map { store.state.isOpenAtLaunch($0.id) } ?? false,
      elsewhere: isCatchUp ? nil : store.state.drawerBadge(excluding: session?.id),
      notice: isCatchUp ? nil : store.inAppNotice,
      connection: isCatchUp ? nil : serverConnectionNotice,
      defaultDirectory: store.defaultDirectory
    )
  }

  /// Server Flow: what the session's pill says while the server is away.
  private var serverConnectionNotice: ServerConnectionNotice? {
    ServerConnectionNotice(
      status: store.connection.displayedStatus,
      credentialsRejected: store.credentialsRejected,
      errorMessage: store.connectionErrorMessage,
      server: store.server,
      isSwitching: store.switchingTo != nil
    )
  }

  func serverConnectionAction(_ action: ServerConnectionNotice.Action) {
    switch action {
    case .retry: store.send(.retryConnectionTapped)
    case .pairAgain: store.send(.pairServerRequested)
    case .editServer: store.send(.editServerRequested(store.server))
    }
  }

  private var catchUpStage: CatchUpStage? {
    guard let catchUp = store.catchUp else { return nil }
    _ = store.previewRevision
    return CatchUpStage(
      queue: catchUp.queue,
      undoDirection: catchUp.handled.last?.disposition,
      onDismiss: { [store] disposition in
        guard let sessionID = store.catchUp?.queue.first else { return }
        store.send(.catchUpCardDismissed(sessionID: sessionID, disposition))
      },
      onUndo: { [store] in store.send(.catchUpUndoTapped) },
      onExit: { leaveCatchUp() },
      onFinish: { leaveCatchUp(finished: true) }
    )
  }

  /// Back, VoiceOver's escape, or the last card gone (`finished`, which
  /// the drawer's Catch Up row celebrates): the stack hands back to the
  /// drawer it was opened from, as it was. Set before the stack ends, so the
  /// card sees both in one update and returns to the open drawer rather than
  /// landing shut and opening again. Navigation: no haptic.
  private func leaveCatchUp(finished: Bool = false) {
    guard !finished || store.catchUp?.queue.isEmpty == true else { return }
    let action: HomeFeature.Action = finished ? .catchUpFinished(reducedMotion: reducedMotion) : .catchUpExitTapped
    guard store.showsDrawerLabel else {
      store.send(action)
      return
    }
    isSessionDrawerPresented = true
    store.send(action)
    // VoiceOver lands back on the Catch Up row (`DrawerListController`).
    catchUpFocusRequests += 1
  }

  /// The real session screen for the card behind the open one, rendered
  /// from its cached transcript by an inert store.
  @ViewBuilder
  private func catchUpPreview(_ sessionID: String?, sidebarShown: Bool?) -> some View {
    if let sessionID, let session = store.sessions.first(where: { $0.id == sessionID }) {
      let previewStore = catchUpPreviews.store(for: session, in: store.state)
      CatchUpPreviewCard(
        store: previewStore,
        revision: catchUpPreviews.revision,
        listContext: sessionListContext(for: session),
        sidebarShown: sidebarShown
      )
    } else {
      Color(.systemBackground)
    }
  }

  @ViewBuilder
  private var catchUpChrome: some View {
    if let catchUp = store.catchUp {
      CatchUpChrome(
        remaining: catchUp.queue.count,
        canUndo: !catchUp.handled.isEmpty,
        onExit: { leaveCatchUp() },
        onUndo: { catchUpProxy.undoCard() },
        onDismiss: { catchUpProxy.dismissCard($0) }
      )
    }
  }

  /// The drawer's top, pinned above the list: its title (the server in use)
  /// and, in Classic, Usage and the search button, whose glass
  /// stretches over the title into the search field (`DrawerSearchPill`).
  var drawerHeader: some View {
    let classic = !navigationStyle.showsTabBar
    return ZStack(alignment: .trailing) {
      HStack(spacing: DrawerTunables.searchGap.value) {
        drawerTitle
          .frame(maxWidth: .infinity, alignment: .leading)
        if classic {
          DrawerUsageButton(server: store.server)
        }
      }
      .padding(.leading, DrawerMetrics.textInset)
      .padding(.trailing, classic ? DrawerSearchPill.size + DrawerTunables.searchGap.value : 0)
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(DrawerSearchTitleFade(state: search))
      if classic {
        DrawerSearchPill(
          state: search,
          store: store,
          reducedMotion: reducedMotion,
          onEnd: endSearch
        )
      }
    }
    .windowControlsClearance()
  }

  /// The servers in the menu, in a steady order, so the menu never moves as
  /// servers are used.
  var menuServers: [OpenCodeServer] {
    switchableServers(current: store.server, saved: savedServers)
      .sorted { $0.friendlyName.localizedStandardCompare($1.friendlyName) == .orderedAscending }
  }

  /// Server Flow: the server the drawer shows, the one picked from the start.
  var serverSwapTarget: ServerSwapTarget? {
    ServerSwapTarget(current: store.server, switchingTo: store.switchingTo, servers: menuServers)
  }

  /// The server in use, by name, with the server menu.
  @ViewBuilder
  private var drawerTitle: some View {
    let servers = menuServers
    let manage = {
      settingsFocusesServers = true
      openSettings()
    }
    ServerFlowTitle(
      current: store.server,
      servers: servers,
      status: store.connection.displayedStatus,
      credentialsRejected: store.credentialsRejected,
      switchingTo: store.switchingTo,
      reachability: store.serverReachability,
      motion: serverSwap,
      onSwitch: { store.send(.serverSwitchTapped($0)) },
      onRetry: { store.send(.retryConnectionTapped) },
      onEdit: { store.send(.editServerRequested(store.server)) },
      onManage: manage
    )
  }

  /// The drawer animates search itself (`DrawerSearchPill`): it's hosted
  /// apart from this view, out of reach of `withAnimation`.
  /// Cancel and Escape clear the search and bring the title back.
  func endSearch() {
    DrawerKeyboardHold.setDrawerSearching(false)
    guard search.isSearching || search.isFocused || !store.search.isEmpty else { return }
    withAnimation(DrawerSearchPill.morph(opening: false, reduceMotion: reducedMotion)) {
      if !store.search.isEmpty { store.search = "" }
      if search.isSearching { search.isSearching = false }
    }
  }
}
