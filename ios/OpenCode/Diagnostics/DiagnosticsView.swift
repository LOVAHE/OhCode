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
  @Dependency(\.teamFeedback) private var teamFeedback
  @State private var enabled = false
  @State private var includesTranscripts = false
  @State private var teamEnrollment: TeamFeedbackEnrollment?
  @Shared(.developerMode) private var developerMode = false
  @Shared(.motionWatch) private var motionWatch = false
  @Shared(.touchProbe) private var touchProbe = false

  var body: some View {
    List {
      Section {
        Toggle(SettingsField.developerMode.rawValue, isOn: Binding(get: { developerMode }, set: { on in
          send(.developerModeChanged(on))
          reload()
        }))
        .accessibilityHint("Adds Report a Problem to the session menu and uploads problem reports to the OpenCode log server")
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
          subtitleToggle(SettingsField.touchProbe.rawValue, "Record touches and gestures on the session screen for scrolling bug reports",
                         isOn: Binding(get: { touchProbe }, set: { send(.touchProbeChanged($0)) }))
            .accessibilityIdentifier("diagnostics-touch-probe")
            .id(SettingsField.touchProbe.rawValue)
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
        Text(developerMode
          ? "Adds Report a Problem to the session menu and uploads problem reports (kept 30 days)."
          : "Records timing and network metadata on this iPhone; nothing is uploaded while Developer Mode is off.")
      }

      if developerMode || teamEnrollment != nil {
        Section {
          TeamFeedbackSettingsSection(
            enrollment: teamEnrollment,
            onReplayTutorial: { teamFeedback.requestReplayTutorial() },
            onLeave: { teamFeedback.requestLeave() }
          )
        } header: {
          Text(SettingsField.teamFeedback.rawValue)
        } footer: {
          Text(teamEnrollment != nil
            ? "Hold three fingers anywhere to record voice, taps, drawings, screen frames and redacted diagnostics for the shared Team Feedback queue."
            : "Open your personal ohcode://team/join link to send three-finger Scrawl recordings and redacted diagnostics to the shared Team Feedback queue.")
        }
      }

      if developerMode {
        Section {
          TuningSettingsSection()
          NavigationLink { PlaygroundsSettingsView(send: send) } label: {
            SettingsRow(SettingsPage.playgrounds.rawValue, symbol: "play.rectangle.on.rectangle", color: .indigo)
          }
          .accessibilityIdentifier("experimental-playgrounds")
        } header: {
          Text(SettingsField.tuning.rawValue)
        } footer: {
          Text("Pair with a Mac or use three-finger double tap to tune springs and spacing live.")
            .accessibilityIdentifier("tuning-gesture-hint")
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
    // Recording's toggles only: the timeline itself is Troubleshooting's,
    // and the keychain's enrollment changes only with Team Feedback.
    .onReceive(NotificationCenter.default.publisher(for: DiagnosticsRecorder.didChange).receive(on: DispatchQueue.main)) { _ in reloadRecording() }
    .onReceive(NotificationCenter.default.publisher(for: TeamFeedbackRuntime.didChangeNotification).receive(on: DispatchQueue.main)) { _ in reload() }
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
    reloadRecording()
    teamEnrollment = teamFeedback.loadEnrollment()
  }

  @MainActor
  private func reloadRecording() {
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

#if !APP_STORE
/// Pairing the Tuning Panel with the tune page on a Mac, which then does the
/// tuning while the phone shows the app.
struct TuningSettingsSection: View {
  @Environment(\.tuningOverlay) private var tuningOverlay
  private var tuning: StoreOf<TuningFeature> { tuningOverlay.store }

  @ViewBuilder
  var body: some View {
    LabeledContent("Mac", value: status)
      .accessibilityIdentifier("tuning-mac-status")
      .id(SettingsField.tuning.rawValue)
    if tuning.link == nil {
      HStack {
        Text("Pair With Mac")
        Spacer()
        // Pastes the tune page's link without the paste prompt.
        PasteButton(payloadType: String.self) { strings in
          guard let text = strings.first else { return }
          Task { @MainActor [tuningOverlay] in tuningOverlay.pair(text) }
        }
        .labelStyle(.titleOnly)
        .buttonBorderShape(.capsule)
        .accessibilityIdentifier("tuning-pair")
      }
    } else {
      Button("Unpair", role: .destructive) { tuningOverlay.unpair() }
    }
  }

  private var status: String {
    switch tuning.remote {
    case let .connected(name): name.map { "Connected to \($0)" } ?? "Connected"
    case .connecting: "Connecting…"
    case .retrying: "Reconnecting…"
    case .refused: "Wrong pairing code"
    case .off: tuning.link == nil ? "Not paired" : "Not connected"
    }
  }
}

struct TeamFeedbackSettingsSection: View {
  var enrollment: TeamFeedbackEnrollment?
  var onReplayTutorial: () -> Void
  var onLeave: () -> Void

  @ViewBuilder
  var body: some View {
    LabeledContent(
      "Status",
      value: enrollment.map { "Enrolled as \($0.displayName)" } ?? "Not enrolled"
    )
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("team-feedback-status")
    .id(SettingsField.teamFeedback.rawValue)

    if let enrollment {
      LabeledContent("Destination", value: "\(enrollment.destinationHost) · Team Feedback")
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("team-feedback-destination")

      Button("Replay Tutorial") {
        onReplayTutorial()
      }
      .accessibilityIdentifier("team-feedback-replay-tutorial")

      Button("Leave Team Feedback", role: .destructive) {
        onLeave()
      }
      .accessibilityIdentifier("team-feedback-leave")
    }
  }
}
#endif
