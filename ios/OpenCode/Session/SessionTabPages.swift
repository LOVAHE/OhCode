import ComposableArchitecture
import SwiftUI

struct SessionTabReselect: Equatable {
  var tab: SessionTabBarTab?
  var count = 0

  mutating func request(_ tab: SessionTabBarTab) {
    self.tab = tab
    count += 1
  }
}

struct SessionTabPages: ViewModifier {
  @Bindable var store: StoreOf<HomeFeature>
  let tabBar: SessionTabBarContext?
  let sidebarShown: Bool?
  let focusesServers: Bool
  let isSuspended: Bool
  let reselect: SessionTabReselect
  @Binding var isSearching: Bool
  @Binding var searchScope: SessionSearchScope
  let onOpenSessions: () -> Void
  let onOpenSession: (String) -> Void
  let onEndSearch: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reducedMotion
  @State private var usageSlot = MadeOnce<StoreOf<DrawerUsageFeature>>()
  @State private var usageNavigator = SettingsNavigator.tabPage()
  @State private var settingsNavigator = SettingsNavigator.tabPage()
  @State private var visited: Set<SessionTabBarTab> = []
  @State private var barRoom: CGFloat = 0
  @State private var exclusionSpace = DrawerPanExclusionSpace()
  @State private var settingsIdentity = 0

  private var usageStore: StoreOf<DrawerUsageFeature> {
    usageSlot.make {
      Store(initialState: DrawerUsageFeature.State()) { DrawerUsageFeature() }
    }
  }

  private var page: SessionTabBarTab { tabBar == nil || isSuspended ? .chat : store.selectedTab }

  func body(content: Content) -> some View {
    content
      .accessibilityHidden(page != .chat || isSearching)
      .overlay {
        if let tabBar {
          ZStack {
            ZStack {
              if visited.contains(.usage) {
                DrawerUsagePage(
                  store: usageStore,
                  server: store.server,
                  navigator: usageNavigator,
                  sidebarShown: sidebarShown,
                  onOpenSessions: onOpenSessions
                )
                .background(ThemePalette.groupedCanvas.ignoresSafeArea())
                .tabPage(shown: page == .usage)
              }
              if visited.contains(.settings) {
                settings
                  .id(settingsIdentity)
                  .background(ThemePalette.groupedCanvas.ignoresSafeArea())
                  .tabPage(shown: page == .settings)
              }
            }
            .contentMargins(.bottom, barRoom, for: .scrollContent)
            .contentMargins(.bottom, barRoom, for: .scrollIndicators)
            if page != .chat {
              SessionTabPageBar(context: tabBar, room: $barRoom)
                .transition(.opacity)
            }
          }
          .animation(Motion.swap.animation(reduceMotion: reducedMotion), value: page)
          .drawerPanExclusionSpace(exclusionSpace)
        }
      }
      .overlay {
        if isSearching, let tabBar, !isSuspended {
          SessionSearchOverlay(
            store: store,
            scope: $searchScope,
            tabBar: tabBar,
            sessionsButton: sessionsButton,
            onOpen: onOpenSession,
            onClose: onEndSearch
          )
        }
      }
      .onChange(of: page, initial: true) { _, page in
        visited.insert(page)
        if page == .usage { usageStore.send(.opened(store.server)) }
      }
      .onChange(of: focusesServers) { _, focuses in
        if focuses, visited.contains(.settings) { settingsIdentity += 1 }
      }
      .onChange(of: reselect) { _, reselect in
        switch reselect.tab {
        case .usage: usageNavigator.reselect()
        case .settings: settingsNavigator.reselect()
        case .chat, nil: break
        }
      }
  }

  private var settings: some View {
    SessionSettingsView(
      server: store.server,
      connectionStatus: store.connectionStatus,
      switchingTo: store.switchingTo,
      connectionErrorMessage: store.connectionErrorMessage,
      credentialsRejected: store.credentialsRejected,
      onSwitchServer: { store.send(.serverSwitchTapped($0)) },
      onRenameServer: { store.send(.serverRenamed(store.server, $0)) },
      onRetryConnection: { store.send(.retryConnectionTapped) },
      onEditServer: { store.send(.editServerRequested(store.server)) },
      onServerAction: { store.send($0) },
      focusesServers: focusesServers,
      home: store,
      navigator: settingsNavigator,
      onClose: nil,
      sessionsButton: sessionsButton
    )
  }

  private var sessionsButton: TabPageSessionsButton {
    TabPageSessionsButton(
      sidebarShown: sidebarShown,
      badge: sidebarShown == true ? nil : store.state.drawerBadge(excluding: store.sessionDetail?.session?.id),
      action: onOpenSessions
    )
  }
}

extension SettingsNavigator {
  static func tabPage() -> SettingsNavigator {
    let navigator = SettingsNavigator()
    navigator.swipeCloses = false
    return navigator
  }
}

private extension View {
  func tabPage(shown: Bool) -> some View {
    opacity(shown ? 1 : 0)
      .allowsHitTesting(shown)
      .accessibilityHidden(!shown)
      .environment(\.isScreenHidden, !shown)
  }
}

struct TabPageSessionsButton: View {
  let sidebarShown: Bool?
  let badge: DrawerBadge?
  let action: () -> Void

  var body: some View {
    let size = HeaderBlurTunables.buttonSize.value
    if sidebarShown != nil {
      Button(action: action) {
        Image(systemName: "sidebar.left")
          .font(.body.weight(.semibold))
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .foregroundStyle(.primary)
          .openCodeGlassCircle(size)
          .overlay(alignment: .topTrailing) { DrawerBadgeDot(badge: badge) }
      }
      .buttonStyle(.plain)
      .accessibilityLabel(sidebarShown == true ? "Hide sidebar" : "Show sidebar")
    } else {
      DrawerButton(badge: badge, notice: nil, maxWidth: size, size: size, onOpenSessions: action, onNoticeTapped: { _ in })
    }
  }
}

extension View {
  func tabPageRoot(navigator: SettingsNavigator, sessionsButton: TabPageSessionsButton) -> some View {
    toolbar {
      ToolbarItem(placement: .topBarLeading) {
        sessionsButton
      }
      .sharedBackgroundVisibility(.hidden)
    }
    .background { SettingsNavigationReader(navigator: navigator).frame(width: 0, height: 0) }
  }

  func tabPageRoot(navigator: SettingsNavigator, sidebarShown: Bool?, onOpenSessions: @escaping () -> Void) -> some View {
    tabPageRoot(
      navigator: navigator,
      sessionsButton: TabPageSessionsButton(sidebarShown: sidebarShown, badge: nil, action: onOpenSessions)
    )
  }
}

private struct SessionSearchRow: Identifiable {
  var id: String
  var title: String
  var detail: String?
}

struct SessionSearchOverlay: View {
  @Bindable var store: StoreOf<HomeFeature>
  @Binding var scope: SessionSearchScope
  let tabBar: SessionTabBarContext
  let sessionsButton: TabPageSessionsButton
  let onOpen: (String) -> Void
  let onClose: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var focused: Bool
  @State private var isOpen = false
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 56
  @Namespace private var glass

  private static let recentLimit = 30

  var body: some View {
    ComposerKeyboardMorph(focused: focused, expanded: false, pinned: false, reducedMotion: reduceMotion) {
      VStack(spacing: 0) {
        results
          .opacity(isOpen ? 1 : 0)
          .allowsHitTesting(isOpen)
          .accessibilityHidden(!isOpen)
        controls
          .modifier(SearchKeyboardDock())
      }
    }
    .ignoresSafeArea(.keyboard)
    .background(ThemePalette.canvas.opacity(isOpen ? 1 : 0).ignoresSafeArea())
    .onAppear {
      withAnimation(morph) { isOpen = true }
      focused = true
    }
    .screenName("Search")
  }

  private var morph: Animation {
    DockedKeyboard.focusAnimation ?? Motion.reduced.animation(reduceMotion: true)
  }

  private func close() {
    withAnimation(morph, completionCriteria: .logicallyComplete) {
      isOpen = false
    } completion: {
      onClose()
    }
    focused = false
  }

  private var query: String { store.search.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var rows: [SessionSearchRow] {
    switch scope {
    case .sessions:
      let sessions = store.visibleSessions.sorted { $0.updatedAt > $1.updatedAt }
      let shown = query.isEmpty ? Array(sessions.prefix(Self.recentLimit)) : sessions
      return shown.map { SessionSearchRow(id: $0.id, title: $0.title, detail: nil) }
    case .messages:
      guard !query.isEmpty else { return [] }
      return store.contentSearchResults.map {
        SessionSearchRow(id: $0.session.id, title: $0.session.title, detail: $0.snippet?.text)
      }
    case .projects:
      guard !query.isEmpty else { return [] }
      let projects = store.projects
      return store.sessions
        .filter { $0.parentID == nil && !$0.isArchived }
        .sorted { $0.updatedAt > $1.updatedAt }
        .compactMap { session in
          guard let project = SessionListContext.project(for: session, in: projects),
                project.name.localizedCaseInsensitiveContains(query)
                  || project.directory.localizedCaseInsensitiveContains(query) else { return nil }
          return SessionSearchRow(id: session.id, title: session.title, detail: project.name)
        }
    }
  }

  private var results: some View {
    let rows = rows
    return List(rows) { row in
      Button {
        onOpen(row.id)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(row.title)
            .foregroundStyle(.primary)
            .lineLimit(1)
          if let detail = row.detail {
            Text(detail)
              .font(.footnote)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .listRowBackground(Color.clear)
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.immediately)
    .safeAreaInset(edge: .top, spacing: 0) {
      sessionsButton
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, TranscriptMetrics.clustered)
        .padding(.top, TranscriptMetrics.clustered)
    }
    .overlay {
      if rows.isEmpty {
        if query.isEmpty {
          Text(scope == .messages ? "Search the messages on this iPhone" : "Search your projects")
            .foregroundStyle(.secondary)
        } else {
          ContentUnavailableView.search(text: query)
        }
      }
    }
  }

  private var controls: some View {
    VStack(spacing: 10) {
      if isOpen {
        chips
          .transition(.opacity.combined(with: .offset(y: 12)))
      }
      GlassEffectContainer(spacing: SessionTabBarMetrics.glassSpacing) {
        HStack(spacing: SessionTabBarMetrics.gap) {
          if !isOpen {
            SessionTabCapsule(context: tabBar, height: height, isInteractive: false)
              .glassEffectID("tabs", in: glass)
              .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
              .layoutPriority(1)
          }
          field
          if isOpen {
            closeButton
          }
        }
      }
    }
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .padding(.horizontal, ComposerTunables.horizontalMargin.value)
    .padding(.top, 8)
  }

  private var chips: some View {
    GlassEffectContainer(spacing: 8) {
      HStack(spacing: 8) {
        ForEach(SessionSearchScope.allCases) { option in
          Button {
            scope = option
          } label: {
            Text(option.title)
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 14)
              .frame(minHeight: 36)
              .openCodeGlass(in: .capsule, interactive: true, tint: scope == option ? ThemePalette.accent : nil)
          }
          .buttonStyle(.plain)
          .openCodeTapTarget()
          .accessibilityAddTraits(scope == option ? .isSelected : [])
          .accessibilityIdentifier("search-scope-\(option.rawValue)")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var closeButton: some View {
    Button(action: close) {
      Image(systemName: "xmark")
        .font(.body.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(width: height, height: height)
        .openCodeGlass(in: .circle, interactive: true)
        .glassEffectID("close", in: glass)
        .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
    }
    .buttonStyle(.plain)
    .openCodeTapTarget()
    .accessibilityLabel("Close Search")
    .accessibilityIdentifier("search-close")
  }

  private var field: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.body.weight(isOpen ? .regular : .semibold))
        .foregroundStyle(isOpen ? .secondary : .primary)
        .accessibilityHidden(true)
      TextField("Search", text: $store.search)
        .font(.body)
        .focused($focused)
        .submitLabel(.search)
        .autocorrectionDisabled()
        .opacity(isOpen ? 1 : 0)
        .accessibilityIdentifier("search-field")
      if isOpen, !store.search.isEmpty {
        Button {
          store.search = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear Search")
      }
    }
    .padding(.leading, isOpen ? 16 : SearchFieldMetrics.closedInset(height))
    .padding(.trailing, isOpen && !store.search.isEmpty ? 2 : isOpen ? 16 : 0)
    .frame(width: isOpen ? nil : height, height: height, alignment: .leading)
    .frame(maxWidth: isOpen ? .infinity : height, alignment: .leading)
    .clipShape(.capsule)
    .openCodeGlass(in: .capsule, clear: true)
    .glassEffectID("search", in: glass)
    .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
  }
}

private enum SearchFieldMetrics {
  static let glyph: CGFloat = 20

  static func closedInset(_ height: CGFloat) -> CGFloat { (height - glyph) / 2 }
}

private struct SearchKeyboardDock: ViewModifier {
  @Environment(ComposerKeyboardProgress.self) private var keyboard

  func body(content: Content) -> some View {
    content
      .modifier(ComposerKeyboardSpacing())
      .padding(.bottom, keyboard.keyboardHeight)
  }
}
