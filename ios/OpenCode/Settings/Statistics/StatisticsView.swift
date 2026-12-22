import ComposableArchitecture
import SwiftUI

struct StatisticsView: View {
  let server: OpenCodeServer
  @State private var storeSlot = MadeOnce<StoreOf<StatisticsFeature>>()
  @State private var measure = StatisticsMeasure.cost

  private var store: StoreOf<StatisticsFeature> {
    storeSlot.make {
      Store(initialState: StatisticsFeature.State(server: server)) { StatisticsFeature() }
    }
  }

  var body: some View {
    List {
      if !store.isUnsupported {
        if let activity = store.activity { TokenActivitySections(activity: activity) }
        usageSection
        if let report = store.entry?.report, report.overall.totalRequests > 0 { breakdownSection(report) }
      }
    }
    .overlay {
      if store.isUnsupported { unsupported }
    }
    .refreshable { await store.send(.refresh).finish() }
    .navigationTitle(SettingsPage.statistics.rawValue)
    .navigationSubtitle(store.devices.count > 1 ? selectedComputer : "")
    .screenName("Settings › Statistics")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !store.isUnsupported, store.devices.count > 1 {
        ToolbarItem(placement: .topBarTrailing) { computerMenu }
      }
    }
    .task { store.send(.task) }
  }

  private var selectedComputer: String {
    let devices = store.devices
    return devices.first { $0.id == store.selection.device }
      .map { StatisticsText.deviceLabel($0, among: devices) } ?? "All Computers"
  }

  private var computerMenu: some View {
    let devices = store.devices
    return Menu {
      Toggle("All Computers", isOn: isSelected(OMPReportSelection.allDevices))
      ForEach(devices) { device in
        Toggle(isOn: isSelected(device.id)) {
          Text(StatisticsText.deviceLabel(device, among: devices))
          Text(StatisticsText.dataStatus(device, now: .now))
        }
      }
    } label: {
      Label("Computer", systemImage: "desktopcomputer")
    }
    .accessibilityValue(selectedComputer)
    .accessibilityIdentifier("statistics-device")
  }

  private func isSelected(_ device: String) -> Binding<Bool> {
    Binding(
      get: { store.selection.device == device },
      set: { _ in store.send(.deviceChanged(device)) }
    )
  }

  private var usageSection: some View {
    Section {
      if let report = store.entry?.report {
        if report.overall.totalRequests == 0 {
          Text("No activity in this period")
            .foregroundStyle(.secondary)
        } else {
          StatisticsSummary(report: report, range: store.selection.range, measure: $measure)
          ForEach(StatisticsFigure.details(of: report.overall)) { figure in
            LabeledContent(figure.title) {
              Text(figure.value).monospacedDigit()
            }
          }
        }
      } else if store.isLoading || !store.hasOpened {
        ProgressView()
          .frame(maxWidth: .infinity, minHeight: 240)
          .accessibilityLabel("Loading statistics")
      } else {
        failure
      }
    } header: {
      HStack {
        Text("Usage")
        Spacer()
        periodMenu
      }
      .textCase(nil)
    } footer: {
      if let entry = store.entry {
        Text(StatisticsText.footer(
          unpriced: entry.report.overall.unpricedRequests,
          updated: StatisticsText.updated(
            entry.checkedAt, now: .now, isLoading: store.isLoading, failed: store.errorMessage != nil
          )
        ))
      }
    }
  }

  private var periodMenu: some View {
    Menu {
      Picker("Period", selection: Binding(
        get: { store.selection.range },
        set: { store.send(.rangeChanged($0)) }
      )) {
        ForEach(OMPReportRange.allCases) { range in
          Text(range.title).tag(range)
        }
      }
    } label: {
      HStack(spacing: 4) {
        Text(store.selection.range.title)
        Image(systemName: "chevron.up.chevron.down")
          .imageScale(.small)
      }
      .font(.subheadline)
      .foregroundStyle(ThemePalette.accent)
      .contentShape(.rect)
    }
    .accessibilityLabel("Period")
    .accessibilityValue(store.selection.range.title)
    .accessibilityIdentifier("statistics-period")
  }

  private func breakdownSection(_ report: OMPReport) -> some View {
    Section("Breakdown") {
      ForEach(StatisticsList.allCases) { list in
        if let top = list.rows(in: report).first {
          NavigationLink {
            StatisticsListPage(store: store, list: list)
          } label: {
            LabeledContent(list.title) {
              Text(top.title)
                .lineLimit(1)
                .truncationMode(.middle)
            }
          }
          .accessibilityIdentifier("statistics-list-\(list.rawValue.lowercased())")
        }
      }
    }
  }

  private var failure: some View {
    ContentUnavailableView {
      Label("Couldn’t Load Statistics", systemImage: "exclamationmark.triangle")
    } description: {
      if let message = store.errorMessage { Text(message) }
    } actions: {
      Button("Try Again") { store.send(.refresh) }
        .buttonStyle(.borderless)
    }
    .accessibilityIdentifier("statistics-failed")
  }

  private var unsupported: some View {
    ContentUnavailableView {
      Label("No Statistics", systemImage: "chart.bar")
    } description: {
      Text("This server doesn’t provide statistics.")
    } actions: {
      Button("Try Again") { store.send(.refresh) }
        .disabled(store.isLoading)
    }
    .accessibilityIdentifier("statistics-unsupported")
  }
}

private struct StatisticsSummary: View {
  let report: OMPReport
  let range: OMPReportRange
  @Binding var measure: StatisticsMeasure

  var body: some View {
    VStack(spacing: 20) {
      HStack(alignment: .top, spacing: 16) {
        ForEach(StatisticsMeasure.allCases) { total($0) }
      }
      if let timeline = StatisticsTimeline(report: report, range: range) {
        StatisticsChart(timeline: timeline, measure: measure, range: range)
      }
    }
    .padding(.vertical, 8)
  }

  private func total(_ choice: StatisticsMeasure) -> some View {
    let isSelected = choice == measure
    return Button {
      measure = choice
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text(choice.title)
          .font(.subheadline)
          .foregroundStyle(isSelected ? AnyShapeStyle(ThemePalette.accent) : AnyShapeStyle(.secondary))
        Text(choice.total(of: report.overall))
          .font(.title2.weight(.semibold).monospacedDigit())
          .foregroundStyle(isSelected ? .primary : .secondary)
      }
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("statistics-measure-\(choice.rawValue.lowercased())")
  }
}

private struct StatisticsListPage: View {
  let store: StoreOf<StatisticsFeature>
  let list: StatisticsList

  var body: some View {
    List(store.entry.map { list.rows(in: $0.report) } ?? []) { row in
      StatisticsRowView(row: row)
    }
    .navigationTitle(list.title)
    .navigationSubtitle(store.selection.range.title)
    .screenName("Settings › Statistics › \(list.title)")
    .navigationBarTitleDisplayMode(.inline)
  }
}

private struct StatisticsRowView: View {
  let row: StatisticsRow
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let stacks = dynamicTypeSize.isAccessibilitySize
    let layout = stacks
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 12))
    layout {
      if let provider = row.provider {
        ProviderIcon(providerID: provider, canonical: DrawerUsageText.iconProvider(provider))
          .frame(width: 20, height: 20)
          .foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title)
          .lineLimit(stacks ? 3 : 1)
          .truncationMode(.middle)
        if let subtitle = row.subtitle {
          Text(subtitle)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(stacks ? 3 : 1)
            .truncationMode(.middle)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: stacks ? .leading : .trailing, spacing: 2) {
        Text(row.value)
          .monospacedDigit()
        if let detail = row.detail {
          Text(detail)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .layoutPriority(1)
    }
    .accessibilityElement(children: .combine)
  }
}
