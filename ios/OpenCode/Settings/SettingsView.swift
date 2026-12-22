import ComposableArchitecture
import SwiftUI

struct SessionSettingsView: View {
  let server: OpenCodeServer
  let connectionStatus: HomeFeature.State.ConnectionStatus
  /// The server a switch is connecting to; Settings stays open through it.
  var switchingTo: OpenCodeServer? = nil
  let connectionErrorMessage: String?
  var credentialsRejected = false
  let onSwitchServer: (OpenCodeServer) -> Void
  let onRenameServer: (String) -> Void
  let onRetryConnection: () -> Void
  var onEditServer: () -> Void = {}
  /// Server management on the server page: Home's actions.
  let onServerAction: (HomeFeature.Action) -> Void
  /// Opened from the drawer's Manage Servers…: the server page is pushed
  /// at once.
  var focusesServers = false
  /// Home, for the pages Settings pushes.
  let home: StoreOf<HomeFeature>
  /// Settings' stack, for the swipe back and VoiceOver's escape.
  let navigator: SettingsNavigator
  /// Back at the root closes Settings; the Settings tab has the sessions
  /// button there instead.
  let onClose: (() -> Void)?
  var sessionsButton: TabPageSessionsButton?
  var query = ""
  @Environment(\.dismissTabSearch) private var dismissSearch
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var searchSelection: SettingsSearchResult?
  @State private var searchMonitor = MadeOnce<ConnectionMonitor>()
  @State private var performanceSlot = MadeOnce<StoreOf<PerformanceFeature>>()
  @Shared(.appTheme) private var appTheme = .system
#if !APP_STORE
  @Shared(.developerMode) private var developerMode = false
#endif
  @Shared(.experimental(.hideModels)) private var hideModelsExperiment = false
  @State private var renamingServer: ServerRenamePrompt?

  var body: some View {
    NavigationStack {
      Group {
        if query.isEmpty {
          page
        } else {
          searchResults
        }
      }
        .tabPageRoot("Settings", navigator: navigator, sessionsButton: sessionsButton)
        .screenName("Settings")
        .navigationDestination(item: $searchSelection) { result in
          ScrollViewReader { proxy in
            destination(result.page)
              .onAppear {
                if let anchor = result.anchor { proxy.scrollTo(anchor, anchor: .center) }
              }
          }
        }
        .toolbar {
          if let onClose {
            ToolbarItem(placement: .topBarLeading) {
              Button("Back", systemImage: "chevron.backward", action: onClose)
                .accessibilityIdentifier("BackButton")
            }
          }
        }
    }
    // One level at a time: a pushed page goes back to the one before it, and
    // only the root page closes Settings.
    .accessibilityAction(.escape) { navigator.escape() }
    .hidesFromProblemReports()
    .renameServerAlert($renamingServer) { _, name in onRenameServer(name) }
  }

  private var performance: StoreOf<PerformanceFeature> {
    performanceSlot.make {
      Store(initialState: PerformanceFeature.State(server: server)) { PerformanceFeature() }
    }
  }

  private var index: SettingsSearchIndex {
    var index = SettingsSearchIndex(
      showsModels: ExperimentalFeature.hideModels.isActive(hideModelsExperiment),
      isRecording: performance.isRecording
    )
#if !APP_STORE
    index.developerMode = developerMode
    index.internalBuild = InternalBuild.isEnabled
#endif
    return index
  }

  private var searchResults: some View {
    let results = index.matches(query)
    return List(results) { result in
#if APP_STORE
      if result.page == .privacy {
        Link(destination: AppLinks.privacyPolicy) { resultLabel(result) }
      } else {
        resultButton(result)
      }
#else
      resultButton(result)
#endif
    }
    .listStyle(.plain)
    .overlay {
      if results.isEmpty { ContentUnavailableView.search(text: query) }
    }
    .onChange(of: server, initial: true) { _, server in
      performance.send(.rowAppeared(server))
    }
  }

  private func resultButton(_ result: SettingsSearchResult) -> some View {
    Button {
      dismissSearch()
      searchSelection = result
    } label: {
      resultLabel(result)
    }
    .buttonStyle(.plain)
  }

  private func resultLabel(_ result: SettingsSearchResult) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(result.title)
        .foregroundStyle(.primary)
      Text(result.breadcrumb)
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(.rect)
  }

  @ViewBuilder
  private func destination(_ page: SettingsPage) -> some View {
    switch page {
    case .servers:
      serverPage
    case .appearance:
      AppearanceSettingsView { home.send(.settings($0)) }
    case .themes:
      ThemesSettingsView { home.send(.settings($0)) }
    case .sessions:
      SessionsSettingsView(
        defaultDirectory: home.defaultDirectory,
        openAtLaunch: home.openAtLaunch,
        openAtLaunchTitle: home.openAtLaunchTitle
      ) { home.send(.settings($0)) }
    case .storage:
      StorageView(home: home)
    case .statistics:
      StatisticsView(server: server)
        .id(server.persistenceID)
    case .models:
      ModelVisibilitySettingsView(server: home.server)
    case .performance:
      PerformanceSettingsView(store: performance)
    case .controls:
      ControlsAndShortcutsView()
#if APP_STORE
    case .privacy:
      Link(SettingsPage.privacy.rawValue, destination: AppLinks.privacyPolicy)
#else
    case .experimental:
      ExperimentalSettingsView { home.send(.settings($0)) }
    case .playgrounds:
      PlaygroundsSettingsView { home.send(.settings($0)) }
#endif
    case .diagnostics, .troubleshooting:
      DiagnosticsView(server: server) { home.send(.settings($0)) }
    case .serverDetails:
      ServerDetailsView(server: server)
        .id(server.persistenceID)
    }
  }

  private var serverPage: some View {
    let link = ConnectionMonitor.link(connectionStatus, switchingTo: switchingTo, credentialsRejected: credentialsRejected)
    let monitor = searchMonitor.make { ConnectionMonitor(server: server, link: link) }
    return ServerPage(
      monitor: monitor, status: connectionStatus, error: connectionErrorMessage,
      onRetry: { monitor.retry(onRetryConnection) }, onEditServer: onEditServer,
      onSwitch: {
        searchSelection = nil
        onSwitchServer($0)
      },
      onRename: { renamingServer = ServerRenamePrompt(server) }, onServerAction: onServerAction
    )
    .onChange(of: server, initial: true) { monitor.update(server: server, link: link) }
    .onChange(of: link) { monitor.update(server: server, link: link) }
    .onChange(of: reduceMotion, initial: true) { monitor.reduceMotion = reduceMotion }
  }

  private var page: some View {
    List {
      Section {
        ConnectionCard(
          server: server,
          status: connectionStatus,
          switchingTo: switchingTo,
          error: connectionErrorMessage,
          credentialsRejected: credentialsRejected,
          onRetry: onRetryConnection,
          onEditServer: onEditServer,
          // Settings stays open: the card shows the switch, then the new server.
          onSwitch: onSwitchServer,
          onRename: { renamingServer = ServerRenamePrompt(server) },
          onServerAction: onServerAction,
          opensServerPage: focusesServers
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
      }
#if APP_STORE
      // Under the server it describes, as Developer held it before.
      ServerDetailsSettingsSection(server: server)
#endif

      // Preferences: Appearance and Sessions, with Models under Hide Unused Models.
      Section {
        NavigationLink {
          destination(.appearance)
        } label: {
          SettingsRow(SettingsPage.appearance.rawValue, symbol: "paintpalette.fill", color: .purple, value: appTheme.title)
        }
        .accessibilityIdentifier("settings-appearance")
        NavigationLink {
          destination(.sessions)
        } label: {
          SettingsRow(SettingsPage.sessions.rawValue, symbol: "bubble.left.fill", color: .blue)
        }
        .accessibilityIdentifier("settings-sessions")
        StorageSettingsRow(home: home)
        NavigationLink {
          destination(.statistics)
        } label: {
          SettingsRow(SettingsPage.statistics.rawValue, symbol: "chart.bar.fill", color: .indigo)
        }
        .accessibilityIdentifier("settings-statistics")
        if ExperimentalFeature.hideModels.isActive(hideModelsExperiment) {
          NavigationLink {
            destination(.models)
          } label: {
            SettingsRow(SettingsPage.models.rawValue, symbol: "cpu", color: .teal)
          }
          .accessibilityIdentifier("settings-models")
        }
      }
      Section {
        PerformanceSettingsRow(server: server, store: performance)
        ControlsAndShortcutsSettingsRow()
      }
#if APP_STORE
      Section {
        NavigationLink {
          destination(.diagnostics)
        } label: {
          SettingsRow(SettingsPage.diagnostics.rawValue, symbol: "info.circle.fill", color: .gray)
        }
        .accessibilityIdentifier("settings-about")
        Link(destination: AppLinks.privacyPolicy) {
          SettingsRow(SettingsPage.privacy.rawValue, symbol: "hand.raised.fill", color: .blue)
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("settings-privacy-policy")
      } footer: {
        Text(AppVersion.current.label)
          .font(.footnote.monospacedDigit())
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
          .padding(.top, 14)
          .textSelection(.enabled)
          .accessibilityIdentifier("settings-version")
      }
#else
      Section {
        NavigationLink {
          destination(.experimental)
        } label: {
          ExperimentalSettingsRow()
        }
        .accessibilityIdentifier("settings-experimental")
        NavigationLink {
          destination(.diagnostics)
        } label: {
          SettingsRow(SettingsPage.diagnostics.rawValue, symbol: "hammer.fill", color: .teal, value: developerMode ? "On" : "Off")
        }
        .accessibilityIdentifier("settings-developer")
      } footer: {
        VStack(alignment: .leading, spacing: 14) {
          Text("Unfinished features, diagnostics, and live tuning.")
          Text(AppVersion.current.label)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .textSelection(.enabled)
            .accessibilityIdentifier("settings-version")
        }
      }
#endif
    }
    .listSectionSpacing(.compact)
  }
}

/// What's running: the version derived from git history, the build number,
/// and the commit, stamped in at build time ("Version 0.2.3 (226) · ec7d822").
nonisolated struct AppVersion: Equatable, Sendable {
  var version: String
  var build: String
  var commit: String?

  static let current = AppVersion(info: Bundle.main.infoDictionary ?? [:])
  /// The App Store build shows the version the App Store lists (`appStoreVersion`).
#if APP_STORE
  static let showsStoreVersion = true
#else
  static let showsStoreVersion = false
#endif

  init(version: String, build: String, commit: String?) {
    self.version = version
    self.build = build
    self.commit = commit
  }

  init(info: [String: Any]) {
    // The per-commit version; the App Store version only as a fallback.
    version = (Self.showsStoreVersion ? nil : info["OpenCodeVersion"] as? String)
      ?? info["CFBundleShortVersionString"] as? String ?? "?"
    build = info["CFBundleVersion"] as? String ?? "?"
    commit = (info["OpenCodeCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  var label: String {
    "Version \(version) (\(build))" + (commit.map { " · \($0)" } ?? "")
  }
}
