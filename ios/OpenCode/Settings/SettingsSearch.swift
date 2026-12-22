import Foundation

nonisolated enum SettingsPage: String, CaseIterable, Sendable {
  case servers = "Servers"
  case appearance = "Appearance"
  case themes = "Theme"
  case sessions = "Sessions"
  case storage = "Storage"
  case statistics = "Statistics"
  case models = "Models"
  case performance = "Performance"
  case controls = "Controls & Shortcuts"
#if APP_STORE
  case diagnostics = "About"
  case privacy = "Privacy Policy"
#else
  case experimental = "Experimental"
  case diagnostics = "Developer"
  case playgrounds = "Playgrounds"
#endif
  case serverDetails = "Server Details"
  case troubleshooting = "Troubleshooting"

  var parent: SettingsPage? {
    switch self {
    case .themes: .appearance
    case .troubleshooting: .diagnostics
#if !APP_STORE
    case .serverDetails, .playgrounds: .diagnostics
#endif
    default: nil
    }
  }
}

nonisolated enum SettingsField: String, CaseIterable, Sendable {
  case connection = "Connection"
  case testConnection = "Test Connection"
  case addServer = "Add Server"
  case renameServer = "Rename Server…"
  case mode = "Mode"
  case navigation = "Navigation"
  case openAtLaunch = "Open at Launch"
  case startIn = "Start In"
  case returnKeySends = "Return Key Sends"
  case dictation = "Dictation"
  case dictationLanguage = "Dictation Language"
  case sendVoiceAsAudio = "Send Voice as Audio"
  case notices = "In-App Notices"
  case clearSelected = "Clear Selected"
  case cacheLimit = "Maximum Cache Size"
  case modelPicker = "Model Picker"
  case startRecording = "Start Recording"
  case stopRecording = "Stop and Send"
  case frameProbe = "Measure Frame Hitches"
  case controlCenter = "Control Center"
  case lockScreen = "Lock Screen"
  case actionButton = "Action Button"
  case liveActivities = "Live Activities"
  case share = "Share Sheet"
  case allExperiments = "All Experiments"
  case developerMode = "Developer Mode"
  case recordDiagnostics = "Record Diagnostics"
  case includeTranscripts = "Include Transcripts"
  case touchProbe = "Touch Probe"
  case motionWatch = "Motion Watch"
  case teamFeedback = "Team Feedback"
  case tuning = "Tuning"
  case appGroup = "App Group"
  case support = "Support"
#if !APP_STORE
  case onboarding = "Onboarding"
#endif

  var page: SettingsPage {
    switch self {
    case .connection, .testConnection, .addServer, .renameServer: .servers
    case .mode, .navigation: .appearance
    case .openAtLaunch, .startIn, .returnKeySends, .dictation, .dictationLanguage, .sendVoiceAsAudio, .notices: .sessions
    case .clearSelected, .cacheLimit: .storage
    case .modelPicker: .models
    case .startRecording, .stopRecording, .frameProbe: .performance
    case .controlCenter, .lockScreen, .actionButton, .liveActivities, .share: .controls
#if !APP_STORE
    case .allExperiments: .experimental
    case .onboarding: .playgrounds
#endif
    default: .diagnostics
    }
  }

  var section: String? {
    switch self {
    case .testConnection: "Connection Diagnostics"
    case .startIn: "New Sessions"
    case .returnKeySends: "Composer"
    case .dictation, .dictationLanguage, .sendVoiceAsAudio: SettingsField.dictation.rawValue
    case .startRecording, .stopRecording, .frameProbe: "Recording"
    case .controlCenter, .lockScreen, .actionButton: "Add a Control"
    case .share: "Share"
    case .appGroup: "Share Extension"
#if APP_STORE
    case .recordDiagnostics: "Diagnostics"
#else
    case .developerMode, .recordDiagnostics, .includeTranscripts, .touchProbe, .motionWatch: "Recording and Diagnostics"
#endif
    default: nil
    }
  }
}

nonisolated struct SettingsSearchResult: Hashable, Identifiable, Sendable {
  let page: SettingsPage
  var row: String? = nil
  var section: String? = nil
  var anchor: String? = nil

  var id: Self { self }
  var title: String { row ?? page.rawValue }
  var breadcrumb: String {
    ["Settings", page.parent?.rawValue, row == nil ? nil : page.rawValue, section == row ? nil : section]
      .compactMap { $0 }.joined(separator: " › ")
  }
}

nonisolated struct SettingsSearchIndex {
  var showsModels = false
  var developerMode = false
  var internalBuild = false
  var isRecording = false

  func matches(_ query: String) -> [SettingsSearchResult] {
    let terms = ModelSearch.normalize(query).split(separator: " ").map(String.init)
    guard !terms.isEmpty else { return [] }
    return SettingsPage.allCases.filter(isVisible).flatMap { page in
      var results = [SettingsSearchResult(page: page)]
      for field in SettingsField.allCases where field.page == page && isVisible(field) {
        results.append(.init(page: page, row: field.rawValue, section: field.section, anchor: field.rawValue))
      }
      results += dynamicRows(on: page)
      return results.filter { result in
        let text = ModelSearch.normalize("\(result.breadcrumb) \(result.title)")
        return terms.allSatisfy { text.contains($0) }
      }
    }
  }

  private func isVisible(_ page: SettingsPage) -> Bool {
    switch page {
    case .models: showsModels
#if !APP_STORE
    case .playgrounds: developerMode
#endif
    default: true
    }
  }

  private func isVisible(_ field: SettingsField) -> Bool {
    switch field {
    case .startRecording, .frameProbe: !isRecording
    case .stopRecording: isRecording
#if APP_STORE
    case .allExperiments, .developerMode, .includeTranscripts, .touchProbe, .motionWatch, .teamFeedback, .tuning, .appGroup: false
#else
    case .support: false
    case .includeTranscripts, .touchProbe: false
    case .motionWatch: internalBuild && developerMode
    case .teamFeedback, .tuning: developerMode
#endif
    default: true
    }
  }

  private func dynamicRows(on page: SettingsPage) -> [SettingsSearchResult] {
    switch page {
    case .themes:
      AppTheme.allCases.map { .init(page: page, row: $0.title, anchor: $0.id) }
    case .storage:
      StorageCategory.allCases.map { .init(page: page, row: $0.title, anchor: $0.id) }
        + StorageCategory.autoRemovable.map { .init(page: page, row: $0.title, section: "Auto-Remove", anchor: "remove-\($0.id)") }
    case .controls:
      OpenCodeControlInfo.all.map { SettingsSearchResult(page: page, row: String(localized: $0.title), section: "Controls", anchor: $0.id) }
        + SettingsShortcut.all.map { .init(page: page, row: String(localized: $0.title), section: SettingsShortcut.section, anchor: $0.id) }
#if !APP_STORE
    case .experimental:
      ExperimentalGroup.allCases.flatMap { group in
        group.features.map { SettingsSearchResult(page: page, row: $0.title, section: group.title, anchor: $0.id) }
      }
    case .playgrounds:
      TuningPlayground.allCases.map { .init(page: page, row: $0.title, anchor: $0.id) }
#endif
    default: []
    }
  }
}
