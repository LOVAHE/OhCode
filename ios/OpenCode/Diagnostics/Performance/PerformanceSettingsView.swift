import ComposableArchitecture
import SwiftUI

struct PerformanceSettingsRow: View {
  let server: OpenCodeServer
  let store: StoreOf<PerformanceFeature>

  var body: some View {
    NavigationLink {
      PerformanceSettingsView(store: store)
    } label: {
      SettingsRow(SettingsPage.performance.rawValue, symbol: "gauge.with.dots.needle.67percent", color: .orange, value: store.isRecording ? "Recording" : nil)
    }
    .accessibilityIdentifier("settings-performance")
    .onAppear { store.send(.rowAppeared(server)) }
  }
}

struct PerformanceSettingsView: View {
  let store: StoreOf<PerformanceFeature>

  var body: some View {
    List {
      Section {
        if let live = store.live {
          liveRows(live)
          Button {
            store.send(.stopTapped)
          } label: {
            HStack {
              Text(SettingsField.stopRecording.rawValue)
              if store.isStopping {
                Spacer()
                ProgressView()
              }
            }
          }
          .disabled(store.isStopping)
          .accessibilityIdentifier("performance-stop")
          .id(SettingsField.stopRecording.rawValue)
        } else {
          Button(SettingsField.startRecording.rawValue) { store.send(.startTapped) }
            .disabled(store.isStopping)
            .accessibilityIdentifier("performance-start")
            .id(SettingsField.startRecording.rawValue)
          Toggle(isOn: Binding(get: { store.frameProbe }, set: { store.send(.frameProbeChanged($0)) })) {
            VStack(alignment: .leading, spacing: 2) {
              Text(SettingsField.frameProbe.rawValue)
              Text("Wakes the display every frame while recording, which skews energy figures")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          .accessibilityIdentifier("performance-frame-probe")
          .id(SettingsField.frameProbe.rawValue)
        }
      } header: {
        Text("Recording")
      } footer: {
        Text("Records request timing, wake-ups, redraws, main-thread stalls, CPU and memory for up to 30 minutes, then sends one report to this server. Reports never include messages, prompts, file names or credentials.")
      }

      if !store.reports.isEmpty {
        Section("Reports") {
          ForEach(store.reports) { report in
            reportRow(report)
          }
        }
      }
    }
    .listSectionSpacing(.compact)
    .navigationTitle("Performance")
    .screenName("Settings › Performance")
    .navigationBarTitleDisplayMode(.inline)
    .task { await store.send(.task).finish() }
  }

  @ViewBuilder
  private func liveRows(_ live: PerfLiveStatus) -> some View {
    LabeledContent("Elapsed", value: Duration.seconds(Int(live.elapsedSeconds)).formatted(.time(pattern: .minuteSecond)))
      .monospacedDigit()
    LabeledContent("Requests", value: live.requests.formatted())
    LabeledContent("Stream Lines", value: live.sseLines.formatted())
    LabeledContent("Actions", value: live.actions.formatted())
    LabeledContent("Main-Thread Stalls", value: live.stalls.formatted())
    LabeledContent("Animating", value: "\(live.animatingSeconds.formatted()) s")
    if let wakeups = live.wakeupsPerMinute {
      LabeledContent("Wake-ups", value: "\(Int(wakeups.rounded()).formatted())/min")
    }
    if let cpu = live.cpuPercent {
      LabeledContent("CPU", value: cpu.formatted(.number.precision(.fractionLength(1))) + "%")
    }
  }

  private func reportRow(_ report: PerfStoredReport) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(report.startedAt.formatted(date: .abbreviated, time: .shortened))
        Text(detail(report))
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      Spacer()
      if report.canSend {
        if store.sendingID == report.id {
          ProgressView()
        } else {
          Button("Send") { store.send(.sendTapped(report.id)) }
            .buttonStyle(.borderless)
            .disabled(store.sendingID != nil)
        }
      }
      if let url = store.reportURLs[report.id] {
        ShareLink(item: url) {
          Image(systemName: "square.and.arrow.up")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Share Report")
      }
    }
  }

  private func detail(_ report: PerfStoredReport) -> String {
    let length = Duration.seconds(Int(report.durationMs / 1_000)).formatted(.time(pattern: .minuteSecond))
    let size = Int64(report.bytes).formatted(.byteCount(style: .file))
    let state = switch report.status {
    case .sent: "Sent"
    case .pending: report.lastError.map { "Not sent yet (\($0))" } ?? "Not sent yet"
    case .localOnly where report.isTooLarge: "Saved on iPhone; too large for this server"
    case .localOnly: "Saved on iPhone; this server didn’t take it"
    }
    return "\(length) · \(size) · \(state)"
  }
}
