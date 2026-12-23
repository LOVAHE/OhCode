import ComposableArchitecture
import Dependencies
import Sharing
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Developer; in the App Store build, Settings › About
/// (`AboutView`), which keeps only the on-device recorder and its export.
struct DiagnosticsView: View {
  var server: OpenCodeServer? = nil
  var send: (HomeFeature.SettingsAction) -> Void = { _ in }
  @Dependency(\.diagnostics) private var diagnostics
#if APP_STORE
  @State private var enabled = false

  var body: some View {
    AboutView(
      recordsDiagnostics: Binding(get: { enabled }, set: { value in
        enabled = value
        diagnostics.setEnabled(value)
      }),
      diagnostics: diagnostics
    )
    .onReceive(NotificationCenter.default.publisher(for: DiagnosticsRecorder.didChange).receive(on: DispatchQueue.main)) { _ in
      enabled = diagnostics.isEnabled()
    }
    .onAppear { enabled = diagnostics.isEnabled() }
  }
#else
  @State private var enabled = false
  @State private var includesTranscripts = false
  @Shared(.developerMode) private var developerMode = false
  @Shared(.motionWatch) private var motionWatch = false

  var body: some View {
    List {
      Section {
        Toggle(SettingsField.developerMode.rawValue, isOn: Binding(get: { developerMode }, set: { on in
          send(.developerModeChanged(on))
          reload()
        }))
        .id(SettingsField.developerMode.rawValue)
        Toggle(SettingsField.recordDiagnostics.rawValue, isOn: Binding(get: { enabled }, set: { value in
          enabled = value
          diagnostics.setEnabled(value)
          reload()
        }))
          .accessibilityIdentifier("Record diagnostics")
          .id(SettingsField.recordDiagnostics.rawValue)
          .disabled(developerMode)
          .accessibilityHint("Records a bounded timeline of timing and network metadata on this phone")
        if InternalBuild.isEnabled, enabled {
          Toggle(SettingsField.includeTranscripts.rawValue, isOn: Binding(get: { includesTranscripts }, set: { value in
            includesTranscripts = value
            diagnostics.setIncludesTranscripts(value)
          }))
            .accessibilityHint("Keeps a short excerpt of each voice turn in the timeline")
            .id(SettingsField.includeTranscripts.rawValue)
        }
        if developerMode {
          if InternalBuild.isEnabled {
            subtitleToggle(SettingsField.motionWatch.rawValue, "Record layout jumps with 2 seconds of surrounding frames for bug reports",
                           isOn: Binding(get: { motionWatch }, set: { send(.motionWatchChanged($0)); reload() }))
              .accessibilityIdentifier("diagnostics-motion-watch")
              .id(SettingsField.motionWatch.rawValue)
          }
        }
        NavigationLink { DiagnosticsTroubleshootingView(diagnostics: diagnostics) } label: {
          SettingsRow(SettingsPage.troubleshooting.rawValue, symbol: "waveform.path.ecg", color: .teal)
        }
        .accessibilityIdentifier("diagnostics-troubleshooting")
      } header: {
        Text("Recording and Diagnostics")
      } footer: {
        if !developerMode {
          Text("Records timing and network metadata on this iPhone; nothing is uploaded while Developer Mode is off.")
        }
      }

      Section("Share Extension") {
        LabeledContent(SettingsField.appGroup.rawValue) {
          Text(AppGroup.containerURL == nil ? "Unavailable" : AppGroup.identifier)
            .textSelection(.enabled)
        }
        .id(SettingsField.appGroup.rawValue)
      }
      if let server { ServerDetailsSettingsSection(server: server) }
    }
    .listSectionSpacing(.compact)
    .navigationTitle("Developer")
    .screenName("Settings › Developer")
    .navigationBarTitleDisplayMode(.inline)
    .onReceive(NotificationCenter.default.publisher(for: DiagnosticsRecorder.didChange).receive(on: DispatchQueue.main)) { _ in reload() }
    .onAppear { reload() }
  }

  private func subtitleToggle(_ title: String, _ subtitle: String, isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(subtitle).font(.footnote).foregroundStyle(.secondary)
      }
    }
  }

  @MainActor
  private func reload() {
    enabled = diagnostics.isEnabled()
    includesTranscripts = diagnostics.includesTranscripts()
  }
#endif
}

/// The displayed timeline, serialized only when the share sheet asks for it.
nonisolated struct DiagnosticsExport: Transferable, Sendable {
  enum Format: Sendable { case text, json }
  var format: Format
  var events: [DiagnosticsEvent]
  var metricKitPayloads: [MetricKitPayload] = []

  func textData() -> Data {
    let text = DiagnosticsRecorder.exportText(events, metricKitPayloads: metricKitPayloads)
    let log = touchSafetyLog()
    return Data((text + (log.isEmpty ? "" : "\n\nApp log (touch and drag)\n" + log.joined(separator: "\n"))).utf8)
  }

  func jsonData() -> Data {
    let log = touchSafetyLog()
    guard !log.isEmpty else { return DiagnosticsRecorder.exportJSON(events, metricKitPayloads: metricKitPayloads) }
    let bundle = DiagnosticsRecorder.ShareBundle(events: events, metricKitPayloads: metricKitPayloads, appLog: log)
    return (try? DiagnosticsRecorder.prettyJSONEncoder.encode(bundle)) ?? Data("{}".utf8)
  }

  /// Read at export, through the existing diagnostics dependency, not on each
  /// view update. Problem reports already include the complete app-log.txt.
  private func touchSafetyLog() -> [String] {
    @Dependency(\.diagnostics) var diagnostics
    return Array(diagnostics.appLog().filter(Self.isTouchSafetyLine).suffix(500))
  }

  /// The transcript's touch net and the drawer's hold and drag trail
  /// (`DrawerDragDiagnostics`).
  static func isTouchSafetyLine(_ line: String) -> Bool {
    ["transcript_touch_", "transcript_interaction_", "transcript_handoff_", "drawer_hold_", "drawer_drag_"].contains { line.contains($0) }
  }

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .plainText) { export in
      export.textData()
    }
    .exportingCondition { $0.format == .text }
    .suggestedFileName("opencode-diagnostics.txt")
    DataRepresentation(exportedContentType: .json) { export in
      export.jsonData()
    }
    .exportingCondition { $0.format == .json }
    .suggestedFileName("opencode-diagnostics.json")
  }
}
