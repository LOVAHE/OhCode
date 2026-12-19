import ComposableArchitecture
import Foundation

/// Preferences and their platform effects. Home supplies the current server;
/// session navigation (including the onboarding playground) stays with Home.
@Reducer
struct HomeSettingsFeature {
  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    @Shared var isSidebarShown: Bool

    init(server: OpenCodeServer, isSidebarShown: Shared<Bool> = Shared(.sidebarShown)) {
      self.server = server
      _isSidebarShown = isSidebarShown
    }
  }

  @CasePathable
  enum Action: Equatable, Sendable {
    case sidebarToggled
    case inAppNoticeModeChanged(InAppNoticeMode)
    case experimentalFeatureChanged(ExperimentalFeature, Bool)
    /// Settings › Experimental › All Experiments.
    case allExperimentsChanged(Bool)
    case developerModeChanged(Bool)
    case motionWatchChanged(Bool)
    case touchProbeChanged(Bool)
#if !APP_STORE
    case onboardingPlaygroundOpened
#endif
    case appThemeChanged(AppTheme)
    case appearanceColorSchemeChanged(AppearanceColorScheme)
    case returnKeySendsChanged(Bool)
    case sendVoiceAsAudioChanged(Bool)
    case dictationEngineChanged(DictationEngineChoice)
    case dictationLanguageChanged(String)
    /// Settings › Sessions › Start In.
    case newSessionStartChanged(NewSessionStart)
    /// Settings › Sessions › Open at Launch, for this server.
    case openAtLaunchChanged(OpenAtLaunch)
    case sessionNavigationStyleChanged(SessionNavigationStyle)
  }

  @Dependency(\.diagnostics) var diagnostics
  @Dependency(\.haptics) var haptics

  @discardableResult
  private func setShared<Key: SharedKey>(_ key: Key.Default, to next: Key.Value) -> Bool
  where Key.Value: Equatable {
    @Shared(key) var current
    guard current != next else { return false }
    $current.withLock { $0 = next }
    return true
  }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      let server = state.server
      switch action {
      case .sidebarToggled:
        let next = !state.isSidebarShown
        state.$isSidebarShown.withLock { $0 = next }
        return .none

      case let .inAppNoticeModeChanged(next):
        setShared(.inAppNoticeMode, to: next)
        return .none

      case let .experimentalFeatureChanged(feature, on):
        guard setShared(.experimental(feature), to: on) else { return .none }
        @Shared(.allExperiments) var all
        if all, feature.joinsAll { setShared(.allExperimentsSkips(feature), to: !on) }
        return .none

      case let .allExperimentsChanged(on):
        guard setShared(.allExperiments, to: on) else { return .none }
        if on { ExperimentalFeature.switchAllOn() } else { ExperimentalFeature.restoreFromAll() }
        return .none

      case let .developerModeChanged(on):
        setShared(.developerMode, to: on)
        diagnostics.developerModeChanged(on)
        // Traces need a timeline.
        if on, !diagnostics.isEnabled() {
          diagnostics.setEnabled(true)
        }
        return .none

      case let .motionWatchChanged(on):
        diagnostics.setMotionWatchEnabled(on)
        return .none

      case let .touchProbeChanged(on):
        setShared(.touchProbe, to: on)
        diagnostics.setTouchProbeEnabled(on)
        return .none

#if !APP_STORE
      case .onboardingPlaygroundOpened:
        return .none
#endif

      case let .appThemeChanged(next):
        guard setShared(.appTheme, to: next) else { return .none }
        @Shared(.appearanceColorScheme) var scheme = .system
        ThemePalette.applyToWindows(theme: next, colorScheme: scheme, animated: true)
        haptics.play(.selection)
        return .none

      case let .appearanceColorSchemeChanged(next):
        guard setShared(.appearanceColorScheme, to: next) else { return .none }
        @Shared(.appTheme) var theme = .system
        ThemePalette.applyToWindows(theme: theme, colorScheme: next, animated: true)
        haptics.play(.selection)
        return .none

      case let .returnKeySendsChanged(on):
        setShared(.returnKeySends, to: on)
        return .none

      case let .sendVoiceAsAudioChanged(on):
        setShared(.sendVoiceAsAudio, to: on)
        return .none

      case let .dictationEngineChanged(choice):
        setShared(.dictationEngine, to: choice)
        return .none

      case let .dictationLanguageChanged(language):
        setShared(.dictationLanguage, to: language)
        return .none

      case let .newSessionStartChanged(start):
        setShared(.newSessionStart, to: start)
        return .none

      case let .sessionNavigationStyleChanged(style):
        setShared(.sessionNavigationStyle, to: style)
        return .none

      case let .openAtLaunchChanged(next):
        guard OpenAtLaunch.stored(serverID: server.persistenceID) != next else { return .none }
        OpenAtLaunch.store(next, serverID: server.persistenceID)
        return .none
      }
    }
  }
}
