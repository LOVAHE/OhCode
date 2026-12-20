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

  private var page: SessionTabBarTab { tabBar == nil || isSuspended ? .newSession : store.selectedTab }

  func body(content: Content) -> some View {
    content
      .accessibilityHidden(page != .newSession || isSearching)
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
                .tabPage(shown: page == .usage)
              }
              if visited.contains(.settings) {
                settings
                  .id(settingsIdentity)
                  .tabPage(shown: page == .settings)
              }
            }
            .safeAreaPadding(.bottom, barRoom)
            if page != .newSession {
              SessionTabPageBar(context: tabBar, room: $barRoom)
                .transition(.opacity)
            }
          }
          .animation(Motion.swap.animation(reduceMotion: reducedMotion), value: page)
          .drawerPanExclusionSpace(exclusionSpace)
        }
      }
      .overlay {
        if isSearching, tabBar != nil, !isSuspended {
          SessionSearchOverlay(store: store, scope: $searchScope, onOpen: onOpenSession, onClose: onEndSearch)
            .transition(.opacity)
        }
      }
      .animation(Motion.swap.animation(reduceMotion: reducedMotion), value: isSearching)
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
        case .newSession, nil: break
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
      sidebarShown: sidebarShown,
      onOpenSessions: onOpenSessions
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
  let action: () -> Void

  var body: some View {
    let title = sidebarShown == nil ? "Open sessions" : sidebarShown == true ? "Hide sidebar" : "Show sidebar"
    Button(title, systemImage: sidebarShown == nil ? "line.3.horizontal" : "sidebar.left", action: action)
      .accessibilityIdentifier("tab-page-sessions")
  }
}

extension View {
  func tabPageRoot(navigator: SettingsNavigator, sidebarShown: Bool?, onOpenSessions: @escaping () -> Void) -> some View {
    toolbar {
      ToolbarItem(placement: .topBarLeading) {
        TabPageSessionsButton(sidebarShown: sidebarShown, action: onOpenSessions)
      }
    }
    .background { SettingsNavigationReader(navigator: navigator).frame(width: 0, height: 0) }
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
  let onOpen: (String) -> Void
  let onClose: () -> Void
  @FocusState private var focused: Bool
  @ScaledMetric(relativeTo: .body) private var fieldHeight: CGFloat = 48

  private static let recentLimit = 30

  var body: some View {
    VStack(spacing: 0) {
      results
      controls
    }
    .background(ThemePalette.canvas.ignoresSafeArea())
    .onAppear { focused = true }
    .screenName("Search")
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
      GlassEffectContainer(spacing: SessionTabBarMetrics.glassSpacing) {
        HStack(spacing: SessionTabBarMetrics.gap) {
          field
          Button(action: onClose) {
            Image(systemName: "xmark")
              .font(.body.weight(.semibold))
              .foregroundStyle(.primary)
              .openCodeGlassCircle(fieldHeight)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Close Search")
          .accessibilityIdentifier("search-close")
        }
      }
    }
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .padding(.horizontal, ComposerTunables.horizontalMargin.value)
    .padding(.top, 8)
    .padding(.bottom, ComposerTunables.keyboardGap.value)
  }

  private var field: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("Search", text: $store.search)
        .font(.body)
        .focused($focused)
        .submitLabel(.search)
        .autocorrectionDisabled()
        .accessibilityIdentifier("search-field")
      if !store.search.isEmpty {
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
    .padding(.leading, 16)
    .padding(.trailing, store.search.isEmpty ? 16 : 2)
    .frame(maxWidth: .infinity, minHeight: fieldHeight)
    .openCodeGlass(in: .capsule)
  }
}
