import ComposableArchitecture
import SwiftUI

nonisolated enum SessionTabsMetrics {
  static let composerGap: CGFloat = 10
}

nonisolated enum SessionTabItem: Hashable, Sendable {
  case page(SessionTabBarTab)
  case search
}

struct SessionTabs<Chat: View>: View {
  @Bindable var store: StoreOf<HomeFeature>
  let isTabbed: Bool
  let sidebarShown: Bool?
  let focusesServers: Bool
  let reselect: SessionTabReselect
  @Binding var isSearching: Bool
  @Binding var searchScope: SessionSearchScope
  let onSelect: (SessionTabBarTab) -> Void
  let onOpenSessions: () -> Void
  let onOpenSession: (String) -> Void
  let onEndSearch: () -> Void
  @ViewBuilder let chat: Chat
  @State private var usageSlot = MadeOnce<StoreOf<DrawerUsageFeature>>()
  @State private var usageNavigator = SettingsNavigator.tabPage()
  @State private var settingsNavigator = SettingsNavigator.tabPage()
  @State private var settingsIdentity = 0
  @State private var usageQuery = ""
  @State private var settingsQuery = ""

  private var usageStore: StoreOf<DrawerUsageFeature> {
    usageSlot.make {
      Store(initialState: DrawerUsageFeature.State()) { DrawerUsageFeature() }
    }
  }

  var body: some View {
    if isTabbed {
      tabs
    } else {
      chat
    }
  }

  private var selection: Binding<SessionTabItem> {
    Binding(
      get: { isSearching ? .search : .page(store.selectedTab) },
      set: { item in
        switch item {
        case .search:
          isSearching = true
        case let .page(tab):
          if isSearching {
            onEndSearch()
            if tab == store.selectedTab { return }
          }
          onSelect(tab)
        }
      }
    )
  }

  private var tabs: some View {
    TabView(selection: selection) {
      Tab(SessionTabBarTab.chat.title, systemImage: SessionTabBarTab.chat.symbol, value: SessionTabItem.page(.chat)) {
        chat
      }
      Tab(SessionTabBarTab.usage.title, systemImage: SessionTabBarTab.usage.symbol, value: SessionTabItem.page(.usage)) {
        SessionTabSearchPage("Search Models", query: $usageQuery, navigator: usageNavigator) { query in
          let session = query.isEmpty ? nil : store.sessionDetail
          let models = session?.models ?? []
          DrawerUsagePage(
            store: usageStore,
            server: store.server,
            navigator: usageNavigator,
            sidebarShown: sidebarShown,
            onOpenSessions: onOpenSessions,
            query: query,
            models: models,
            rememberedModels: models.isEmpty ? session?.modelDisplayNamesByServer[store.server.persistenceID]?.entries ?? [] : []
          )
        }
        .environment(\.isScreenHidden, isSearching || store.selectedTab != .usage)
      }
      Tab(SessionTabBarTab.settings.title, systemImage: SessionTabBarTab.settings.symbol, value: SessionTabItem.page(.settings)) {
        SessionTabSearchPage("Search Settings", query: $settingsQuery, navigator: settingsNavigator) { query in
          settings(query: query)
            .id(settingsIdentity)
        }
        .environment(\.isScreenHidden, isSearching || store.selectedTab != .settings)
      }
      Tab(value: SessionTabItem.search, role: .search) {
        SessionSearchResults(store: store, scope: searchScope, sessionsButton: sessionsButton, onOpen: onOpenSession)
      }
    }
    .tint(ThemePalette.accent)
    .searchable(text: $store.search)
    .tabViewSearchActivation(.searchTabSelection)
    .searchScopes($searchScope) {
      ForEach(SessionSearchScope.allCases) { Text($0.title).tag($0) }
    }
    .onChange(of: store.selectedTab, initial: true) { _, tab in
      if tab == .usage { usageStore.send(.opened(store.server)) }
    }
    .onChange(of: focusesServers) { _, focuses in
      if focuses {
        settingsQuery = ""
        settingsIdentity += 1
      }
    }
    .onChange(of: reselect) { _, reselect in
      switch reselect.tab {
      case .usage: usageNavigator.reselect()
      case .settings: settingsNavigator.reselect()
      case .chat, nil: break
      }
    }
  }

  private func settings(query: String) -> some View {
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
      sessionsButton: sessionsButton,
      query: query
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
