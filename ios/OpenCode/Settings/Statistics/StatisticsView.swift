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
        devicePicker
        if let activity = store.activity { TokenActivitySections(activity: activity) }
        periodSection
        if let entry = store.entry {
          dataSection(entry)
          content(entry.report)
        } else if store.isLoading || !store.hasOpened {
          loadingSection
        } else {
          failedSection
        }
      }
    }
    .overlay {
      if store.isUnsupported { unsupported }
    }
    .listSectionSpacing(.compact)
    .refreshable { await store.send(.refresh).finish() }
    .navigationTitle(SettingsPage.statistics.rawValue)
    .screenName("Settings › Statistics")
    .navigationBarTitleDisplayMode(.inline)
    .task { store.send(.task) }
  }

  @ViewBuilder
  private var devicePicker: some View {
    let devices = store.devices
    if devices.count > 1 {
      Section {
        Picker("Computer", selection: Binding(
          get: { store.selection.device },
          set: { store.send(.deviceChanged($0)) }
        )) {
          Text("All").tag(OMPReportSelection.allDevices)
          ForEach(devices) { device in
            Text(StatisticsText.deviceLabel(device, among: devices)).tag(device.id)
          }
        }
        .pickerStyle(.segmented)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("statistics-device")
      }
    }
  }

  private var periodSection: some View {
    Section {
      SettingsMenuRow(
        "Period",
        value: store.selection.range.title,
        selection: Binding(
          get: { store.selection.range },
          set: { store.send(.rangeChanged($0)) }
        )
      ) {
        ForEach(OMPReportRange.allCases) { range in
          Text(range.title).tag(range)
        }
      }
      .accessibilityIdentifier("statistics-period")
    }
  }

  private func dataSection(_ entry: StatisticsCache.Entry) -> some View {
    let devices = entry.report.devices
    let selected = store.selection.device
    let shown = selected == OMPReportSelection.allDevices ? devices : devices.filter { $0.id == selected }
    return Section {
      ForEach(shown) { device in
        StatisticsDeviceRow(device: device, label: StatisticsText.deviceLabel(device, among: devices))
      }
    } header: {
      Text("Latest Data")
    } footer: {
      Text(StatisticsText.updated(entry.checkedAt, now: .now, isLoading: store.isLoading, failed: store.errorMessage != nil))
    }
  }

  @ViewBuilder
  private func content(_ report: OMPReport) -> some View {
    if report.overall.totalRequests == 0 {
      Section {
        ContentUnavailableView {
          Label("No Activity", systemImage: "chart.bar")
        } description: {
          Text("Nothing was used in this period.")
        } actions: {
          Button("Refresh") { store.send(.refresh) }
            .buttonStyle(.borderless)
            .disabled(store.isLoading)
        }
        .listRowBackground(Color.clear)
      }
    } else {
      overviewSection(report.overall)
      chartSection(report)
      ForEach(StatisticsList.allCases) { list in
        StatisticsListSection(store: store, list: list, rows: list.rows(in: report))
      }
    }
  }

  private func overviewSection(_ overall: OMPReport.Overall) -> some View {
    Section {
      StatisticsFigures(figures: StatisticsFigure.all(in: overall))
    } header: {
      Text("Overview")
    } footer: {
      if let unpriced = StatisticsText.unpriced(overall.unpricedRequests) { Text(unpriced) }
    }
  }

  @ViewBuilder
  private func chartSection(_ report: OMPReport) -> some View {
    let range = store.selection.range
    if let timeline = StatisticsTimeline(report: report, range: range) {
      Section("Over Time") {
        VStack(spacing: 16) {
          Picker("Show", selection: $measure) {
            ForEach(StatisticsMeasure.allCases) { measure in
              Text(measure.title).tag(measure)
            }
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("statistics-measure")
          StatisticsChart(timeline: timeline, measure: measure, range: range)
        }
        .padding(.vertical, 8)
      }
    }
  }

  private var loadingSection: some View {
    Section {
      HStack(spacing: 8) {
        ProgressView()
        Text("Loading statistics…")
          .foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)
    }
  }

  private var failedSection: some View {
    Section {
      ContentUnavailableView {
        Label("Couldn’t Load Statistics", systemImage: "exclamationmark.triangle")
      } description: {
        if let message = store.errorMessage { Text(message) }
      } actions: {
        Button("Try Again") { store.send(.refresh) }
          .buttonStyle(.borderless)
      }
      .listRowBackground(Color.clear)
      .accessibilityIdentifier("statistics-failed")
    }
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

private struct StatisticsDeviceRow: View {
  let device: OMPReport.Device
  let label: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      LabeledContent(label) {
        if let date = device.dataDate {
          TimelineView(.everyMinute) { context in
            Text(StatisticsText.dataUntil(date, now: context.date))
              .monospacedDigit()
          }
        } else if device.error == nil {
          Text("No data yet")
        }
      }
      if device.error != nil {
        Text("Couldn’t read this computer’s data")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

private struct StatisticsFigures: View {
  let figures: [StatisticsFigure]
  @ScaledMetric(relativeTo: .title3) private var columnWidth: CGFloat = 130

  var body: some View {
    LazyVGrid(
      columns: [GridItem(.adaptive(minimum: columnWidth), spacing: 16, alignment: .topLeading)],
      alignment: .leading,
      spacing: 16
    ) {
      ForEach(figures) { figure in
        VStack(alignment: .leading, spacing: 2) {
          Text(figure.title)
            .font(.footnote)
            .foregroundStyle(.secondary)
          Text(figure.value)
            .font(.title3.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(figure.title)
        .accessibilityValue(figure.value)
      }
    }
    .padding(.vertical, 6)
  }
}

private struct StatisticsListSection: View {
  let store: StoreOf<StatisticsFeature>
  let list: StatisticsList
  let rows: [StatisticsRow]

  var body: some View {
    if !rows.isEmpty {
      Section(list.title) {
        ForEach(rows.prefix(StatisticsList.shortCount)) { row in
          StatisticsRowView(row: row)
        }
        if rows.count > StatisticsList.shortCount {
          NavigationLink {
            StatisticsListPage(store: store, list: list)
          } label: {
            LabeledContent("Show All", value: rows.count.formatted())
          }
          .accessibilityIdentifier("statistics-all-\(list.rawValue.lowercased())")
        }
      }
    }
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
