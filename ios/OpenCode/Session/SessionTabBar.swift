import ComposableArchitecture
import SwiftUI

nonisolated enum SessionTabsMetrics {
  static let composerGap: CGFloat = 10

  static func bottomAdjustment(windowInset: CGFloat, isPhone: Bool, keyboardVisible: Bool) -> CGFloat {
    guard isPhone, !keyboardVisible, windowInset >= 34 else { return 0 }
    return -11
  }
}

nonisolated enum SessionTabItem: Hashable, Sendable {
  case page(SessionTabBarTab)
  case search
}

struct SessionTabs<Chat: View>: View {
  @Bindable var store: StoreOf<HomeFeature>
  let keyboard: DrawerKeyboardMonitor
  let windowBottomInset: CGFloat
  let isTabbed: Bool
  let sidebarShown: Bool?
  let focusesServers: Bool
  let reselect: SessionTabReselect
  @Binding var isSearching: Bool
  @Binding var searchScope: SessionSearchScope
  let onSelect: (SessionTabBarTab) -> Void
  let onOpenSessions: () -> Void
  let onNoticeTapped: (InAppNotice.Target) -> Void
  let onOpenSession: (String) -> Void
  let onEndSearch: () -> Void
  @ViewBuilder let chat: Chat
  @State private var usageSlot = MadeOnce<StoreOf<DrawerUsageFeature>>()
  @State private var usageRipple = UsageRippleClock()
  @State private var usageNavigator = SettingsNavigator.tabPage()
  @State private var settingsNavigator = SettingsNavigator.tabPage()
  @State private var settingsIdentity = 0
  @State private var usageQuery = ""
  @State private var settingsQuery = ""
  @State private var composerAccessory = TabAccessoryBridge()
  @State private var usageAccessory = TabAccessoryBridge()
  @State private var settingsAccessory = TabAccessoryBridge()
  @State private var searchVisible = false
  @State private var searchOwnsKeyboard = false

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
    let keyboardVisible = keyboard.isKeyboardOnScreen
    let searchActive = isSearching || searchVisible
    let hidesBar = keyboardVisible && !searchActive && !searchOwnsKeyboard
    return TabView(selection: selection) {
      Tab(SessionTabBarTab.chat.title, systemImage: SessionTabBarTab.chat.symbol, value: SessionTabItem.page(.chat)) {
        chat
          .environment(\.composerAccessory, composerAccessory)
          .environment(\.keyboardHidesTabBar, hidesBar)
      }
      Tab(SessionTabBarTab.usage.title, systemImage: SessionTabBarTab.usage.symbol, value: SessionTabItem.page(.usage)) {
        SessionTabSearchPage(placeholder: SessionTabBarTab.usage.searchPlaceholder, query: $usageQuery, navigator: usageNavigator, accessory: usageAccessory) { query in
          let session = query.isEmpty ? nil : store.sessionDetail
          let models = session?.models ?? []
          DrawerUsagePage(
            store: usageStore,
            ripple: usageRipple,
            server: store.server,
            navigator: usageNavigator,
            sessionsButton: sessionsButton(for: .usage),
            query: query,
            models: models,
            rememberedModels: models.isEmpty ? session?.modelDisplayNamesByServer[store.server.persistenceID]?.entries ?? [] : []
          )
        }
        .environment(\.isScreenHidden, isSearching || store.selectedTab != .usage)
        .toolbarVisibility(hidesBar ? .hidden : .automatic, for: .tabBar)
      }
      Tab(SessionTabBarTab.settings.title, systemImage: SessionTabBarTab.settings.symbol, value: SessionTabItem.page(.settings)) {
        SessionTabSearchPage(placeholder: SessionTabBarTab.settings.searchPlaceholder, query: $settingsQuery, navigator: settingsNavigator, accessory: settingsAccessory) { query in
          settings(query: query)
            .id(settingsIdentity)
        }
        .environment(\.isScreenHidden, isSearching || store.selectedTab != .settings)
        .toolbarVisibility(hidesBar ? .hidden : .automatic, for: .tabBar)
      }
      Tab(value: SessionTabItem.search, role: .search) {
        SessionSearchResults(store: store, scope: searchScope, sessionsButton: sessionsButton(for: nil), onOpen: onOpenSession)
          .searchable(text: $store.search)
          .searchScopes($searchScope) {
            ForEach(SessionSearchScope.allCases) { Text($0.title).tag($0) }
          }
          .onAppear { searchVisible = true }
          .onDisappear { searchVisible = false }
      }
    }
    .tint(ThemePalette.accent)
    .tabBarMinimizeBehavior(.onScrollUp)
    .modifier(TabAccessorySlot(isEnabled: !searchActive && !keyboardVisible && accessory.rests) {
      switch store.selectedTab {
      case .chat:
        ComposerAccessoryFace(bridge: composerAccessory)
      case .usage:
        SearchAccessoryFace(placeholder: SessionTabBarTab.usage.searchPlaceholder, query: $usageQuery, bridge: usageAccessory)
      case .settings:
        SearchAccessoryFace(placeholder: SessionTabBarTab.settings.searchPlaceholder, query: $settingsQuery, bridge: settingsAccessory)
      }
    })
    .tabViewSearchActivation(.searchTabSelection)
    .safeAreaPadding(.bottom, SessionTabsMetrics.bottomAdjustment(
      windowInset: windowBottomInset, isPhone: UIDevice.current.userInterfaceIdiom == .phone, keyboardVisible: keyboardVisible
    ))
    .onChange(of: keyboardVisible, initial: true) { _, visible in
      searchOwnsKeyboard = visible && searchActive
    }
    .onChange(of: isSearching) { _, searching in
      if searching { searchOwnsKeyboard = keyboardVisible }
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

  private var accessory: TabAccessoryBridge {
    switch store.selectedTab {
    case .chat: composerAccessory
    case .usage: usageAccessory
    case .settings: settingsAccessory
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
      sessionsButton: sessionsButton(for: .settings),
      query: query
    )
  }

  private func sessionsButton(for tab: SessionTabBarTab?) -> TabPageSessionsButton {
    TabPageSessionsButton(
      sidebarShown: sidebarShown,
      badge: sidebarShown == true ? nil : store.state.drawerBadge(excluding: tab == nil ? store.sessionDetail?.session?.id : nil),
      notice: tab == nil ? nil : store.inAppNotice,
      action: onOpenSessions,
      onNoticeTapped: onNoticeTapped,
      onVisibility: { visible in
        if let tab { store.send(.tabDrawerButtonVisible(tab, visible)) }
      }
    )
  }
}

@MainActor @Observable
final class TabAccessoryBridge {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  var rests = false
  var isRunning = false
  @ObservationIgnored var focus: () -> Void = {}
  @ObservationIgnored var stop: () -> Void = {}
}

extension EnvironmentValues {
  @Entry var composerAccessory: TabAccessoryBridge? = nil
  @Entry var keyboardHidesTabBar = false
}

private struct TabAccessorySlot<Face: View>: ViewModifier {
  let isEnabled: Bool
  @ViewBuilder let face: Face

  func body(content: Content) -> some View {
    if #available(iOS 26.1, *) {
      content.tabViewBottomAccessory(isEnabled: isEnabled) { face }
    } else {
      content.tabViewBottomAccessory {
        if isEnabled { face }
      }
    }
  }
}

private struct SearchAccessoryFace: View {
  let placeholder: String
  @Binding var query: String
  let bridge: TabAccessoryBridge

  var body: some View {
    HStack(spacing: ComposerTunables.leadingSpacing.value) {
      Image(systemName: "magnifyingglass")
        .font(.body.weight(.medium))
        .foregroundStyle(.secondary)
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
      Text(query.isEmpty ? placeholder : query)
        .font(ComposerTunables.textStyle.value.font)
        .foregroundStyle(query.isEmpty ? Color(.placeholderText) : .primary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if !query.isEmpty {
        Button {
          query = ""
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
    .padding(.horizontal, 10)
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .contentShape(.rect)
    .onTapGesture { bridge.focus() }
    .accessibilityElement(children: .contain)
    .accessibilityAction { bridge.focus() }
    .accessibilityLabel(placeholder)
    .accessibilityValue(query)
    .accessibilityAddTraits(.isButton)
  }
}

private struct ComposerAccessoryFace: View {
  let bridge: TabAccessoryBridge
  @Environment(\.tabViewBottomAccessoryPlacement) private var placement

  var body: some View {
    HStack(spacing: ComposerTunables.leadingSpacing.value) {
      Image(systemName: "plus")
        .font(.body.weight(.semibold))
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
      Text("Message")
        .font(ComposerTunables.textStyle.value.font)
        .foregroundStyle(Color(.placeholderText))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if bridge.isRunning {
        Button(action: bridge.stop) {
          Image(systemName: "stop.fill")
            .font(.footnote.weight(.bold))
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
      } else if placement != .inline {
        Image(systemName: "mic")
          .font(.body.weight(.semibold))
          .foregroundStyle(.secondary)
          .frame(width: 32, height: 32)
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, 10)
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .contentShape(.rect)
    .onTapGesture { bridge.focus() }
    .accessibilityElement(children: .contain)
    .accessibilityAction { bridge.focus() }
    .accessibilityLabel("Message")
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("composer-accessory")
  }
}

struct AccessoryRest: ViewModifier {
  let rests: Bool

  func body(content: Content) -> some View {
    content
      .frame(height: rests ? 0 : nil, alignment: .bottom)
      .opacity(rests ? 0 : 1)
      .allowsHitTesting(!rests)
      .accessibilityHidden(rests)
  }
}
