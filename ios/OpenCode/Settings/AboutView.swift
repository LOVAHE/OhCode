import SwiftUI

/// Settings › About in the App Store build, where it stands in for Developer
/// (docs/releasing.md#app-store-build): the version, the privacy policy and
/// support links, and the on-device diagnostics recorder with its export.
/// Nothing on it uploads anything. `DiagnosticsView` hosts it.
struct AboutView: View {
  @Binding var recordsDiagnostics: Bool
  let diagnostics: DiagnosticsClient

  var body: some View {
    List {
      Section {
        LabeledContent("Version", value: AppVersion.current.version)
          .accessibilityIdentifier("about-version")
        LabeledContent("Build", value: AppVersion.current.build)
          .accessibilityIdentifier("about-build")
      }
      .textSelection(.enabled)
      Section {
        Link(destination: AppLinks.privacyPolicy) {
          SettingsRow("Privacy Policy", symbol: "hand.raised.fill", color: .blue)
        }
        .accessibilityIdentifier("about-privacy-policy")
        Link(destination: AppLinks.support) {
          SettingsRow(SettingsField.support.rawValue, symbol: "questionmark.bubble.fill", color: .green)
        }
        .accessibilityIdentifier("about-support")
        .id(SettingsField.support.rawValue)
      }
      .foregroundStyle(.primary)
      Section {
        Toggle(SettingsField.recordDiagnostics.rawValue, isOn: $recordsDiagnostics)
          .accessibilityIdentifier("Record diagnostics")
          .id(SettingsField.recordDiagnostics.rawValue)
        NavigationLink { DiagnosticsTroubleshootingView(diagnostics: diagnostics) } label: {
          SettingsRow(SettingsPage.troubleshooting.rawValue, symbol: "waveform.path.ecg", color: .teal)
        }
        .accessibilityIdentifier("diagnostics-troubleshooting")
      } header: {
        Text("Diagnostics")
      } footer: {
        Text("Keeps timing and network details on this \(ThisDevice.name) for troubleshooting. Nothing is sent unless you share it.")
      }
    }
    .listSectionSpacing(.compact)
    .navigationTitle("About")
    .screenName("Settings › About")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// Where Settings' policy and help links go.
nonisolated enum AppLinks {
  static let privacyPolicy = URL(string: "https://opencode.ai/legal/privacy-policy")!
  static let support = URL(string: "https://github.com/anomalyco/opencode/issues")!
}
