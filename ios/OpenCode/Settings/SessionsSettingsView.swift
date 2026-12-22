import Dependencies
import Sharing
import SwiftUI

/// Settings › Sessions: Open at Launch, New Sessions (where they start),
/// Composer (Return Key Sends), Dictation and In-App Notices.
struct SessionsSettingsView: View {
  /// The folder the connected server was started in, once it has said.
  var defaultDirectory: String?
  /// This server's Open at Launch, and its chosen session's title.
  var openAtLaunch: OpenAtLaunch = OpenAtLaunch.defaultBase.choice
  var openAtLaunchTitle: String?
  var send: (HomeFeature.SettingsAction) -> Void = { _ in }
  @Shared(.returnKeySends) private var returnKeySends = false
  @Shared(.sendVoiceAsAudio) private var sendVoiceAsAudio = false
  @Shared(.newSessionStart) private var newSessionStart = .defaultDirectory
  @Shared(.dictationEngine) private var dictationEngine = .server
  @Shared(.dictationLanguage) private var dictationLanguage = ""
  @Shared(.inAppNoticeMode) private var noticeMode: InAppNoticeMode
  @State private var dictationLanguages: [String] = []

  var body: some View {
    List {
      Section {
        Picker(SettingsField.openAtLaunch.rawValue, selection: Binding(get: { openAtLaunch }, set: { send(.openAtLaunchChanged($0)) })) {
          Text("New Session").tag(OpenAtLaunch.newSession)
          Text("Last Session").tag(OpenAtLaunch.lastSession)
          if openAtLaunch.sessionID != nil {
            Text(openAtLaunchTitle ?? "Session").tag(openAtLaunch)
          }
        }
        .accessibilityIdentifier("settings-open-at-launch")
        .id(SettingsField.openAtLaunch.rawValue)
      } footer: {
        Text("What the app shows when you open it, or come back after an hour away.")
      }
      Section {
        Picker(SettingsField.startIn.rawValue, selection: Binding(get: { newSessionStart }, set: { send(.newSessionStartChanged($0)) })) {
          ForEach(NewSessionStart.allCases) { Text($0.title).tag($0) }
        }
        .accessibilityIdentifier("settings-new-session-start")
        .id(SettingsField.startIn.rawValue)
      } header: {
        Text("New Sessions")
      } footer: {
        Text(startFooter)
      }
      Section {
        Toggle(SettingsField.returnKeySends.rawValue, isOn: Binding(get: { returnKeySends }, set: { send(.returnKeySendsChanged($0)) }))
          .accessibilityIdentifier("settings-return-key-sends")
          .id(SettingsField.returnKeySends.rawValue)
      } header: {
        Text("Composer")
      } footer: {
        Text("⌘↩\u{FE0E} always sends.")
      }
      Section {
        Picker(SettingsField.dictation.rawValue, selection: Binding(get: { dictationEngine }, set: { send(.dictationEngineChanged($0)) })) {
          ForEach(DictationEngineChoice.allCases) { Text($0.title).tag($0) }
        }
        .accessibilityIdentifier("settings-dictation-engine")
        .id(SettingsField.dictation.rawValue)
        Picker(SettingsField.dictationLanguage.rawValue, selection: Binding(get: { dictationLanguage }, set: { send(.dictationLanguageChanged($0)) })) {
          Text("Automatic (Keyboard)").tag("")
          ForEach(languageChoices, id: \.self) { Text(Self.languageName($0)).tag($0) }
        }
        .accessibilityIdentifier("settings-dictation-language")
        .id(SettingsField.dictationLanguage.rawValue)
        Toggle(SettingsField.sendVoiceAsAudio.rawValue, isOn: Binding(get: { sendVoiceAsAudio }, set: { send(.sendVoiceAsAudioChanged($0)) }))
          .accessibilityIdentifier("settings-send-voice-as-audio")
          .id(SettingsField.sendVoiceAsAudio.rawValue)
      } header: {
        Text("Dictation")
      } footer: {
        Text(dictationFooter)
      }
      .task { dictationLanguages = await DictationLanguageChoices.load() }
      Section {
        SettingsMenuRow(
          SettingsField.notices.rawValue,
          value: noticeMode.title,
          selection: Binding(get: { noticeMode }, set: { send(.inAppNoticeModeChanged($0)) })
        ) {
          ForEach(InAppNoticeMode.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .accessibilityIdentifier("settings-in-app-notices")
        .id(SettingsField.notices.rawValue)
      } footer: {
        Text("Names sessions needing your input or finishing at the drawer button.")
      }
    }
    .listSectionSpacing(.compact)
    .navigationTitle("Sessions")
    .screenName("Settings › Sessions")
    .navigationBarTitleDisplayMode(.inline)
  }

  private var languageChoices: [String] {
    var choices = dictationLanguages
    if !dictationLanguage.isEmpty, !choices.contains(dictationLanguage) { choices.append(dictationLanguage) }
    return choices.sorted { Self.languageName($0).localizedStandardCompare(Self.languageName($1)) == .orderedAscending }
  }

  private static func languageName(_ identifier: String) -> String {
    Locale.current.localizedString(forIdentifier: identifier) ?? identifier
  }

  private var dictationFooter: String {
    let engine = switch dictationEngine {
    case .server: "Your server transcribes what you say, and this iPhone does when the server can’t."
    case .claude: "Your server sends what you say to Claude, and the words appear as you speak. This iPhone transcribes languages Claude doesn’t support, such as Chinese, and takes over when the server can’t."
    case .onDevice: "This iPhone transcribes what you say, without sending it anywhere."
    }
    let language = dictationLanguage.isEmpty
      ? "Automatic listens for the language of the keyboard you’re typing with."
      : "Dictation listens for \(Self.languageName(dictationLanguage))."
    return "\(engine) \(language) With Send Voice as Audio, compatible models also hear your recording."
  }

  private var startFooter: String {
    switch (newSessionStart, defaultDirectory) {
    case let (.defaultDirectory, directory?): "New sessions start in \(directory), where the server was started."
    case (.defaultDirectory, nil): "New sessions start in the folder the server was started in."
    case (.recentProject, _): "New sessions start in the project you used most recently."
    }
  }
}
