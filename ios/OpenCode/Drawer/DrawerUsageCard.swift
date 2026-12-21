import ComposableArchitecture
import SwiftUI

struct DrawerUsageButton: View {
  let server: OpenCodeServer
  @State private var storeSlot = MadeOnce<StoreOf<DrawerUsageFeature>>()
  @State private var ripple = UsageRippleClock()
  @State private var isPresented = false

  private var store: StoreOf<DrawerUsageFeature> {
    storeSlot.make {
      Store(initialState: DrawerUsageFeature.State()) { DrawerUsageFeature() }
    }
  }

  var body: some View {
    Button {
      isPresented = true
    } label: {
      Image(systemName: DrawerUsageText.symbol)
        .font(.body.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(.primary)
        .openCodeGlassCircle(DrawerSearchPill.size)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Usage")
    .accessibilityHint("Shows how much of each subscription’s limits you’ve used")
    .accessibilityIdentifier("drawer-usage")
    .accessibilityShowsLargeContentViewer {
      Label("Usage", systemImage: DrawerUsageText.symbol)
    }
    .popover(isPresented: $isPresented) {
      DrawerUsageCard(store: store, server: server, ripple: ripple)
        .presentationCompactAdaptation(.popover)
    }
  }
}

struct DrawerUsageCard: View {
  let store: StoreOf<DrawerUsageFeature>
  let server: OpenCodeServer
  let ripple: UsageRippleClock
  @ScaledMetric(relativeTo: .body) private var width: CGFloat = 300
  @State private var contentHeight: CGFloat?

  init(store: StoreOf<DrawerUsageFeature>, server: OpenCodeServer, ripple: UsageRippleClock) {
    self.store = store
    self.server = server
    self.ripple = ripple
  }

  private static let estimatedHeight: CGFloat = 120

  var body: some View {
    let usage = store.usage
    let height = contentHeight ?? Self.estimatedHeight
    VStack(alignment: .leading, spacing: 0) {
      header(hasUsage: usage != nil)
      ScrollView {
        TimelineView(.everyMinute) { context in
          content(usage: usage, now: context.date)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { contentHeight = $0 }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(idealHeight: height, maxHeight: height)
    }
    .frame(idealWidth: width, maxWidth: width)
    .onAppear { store.send(.opened(server)) }
  }

  private func header(hasUsage: Bool) -> some View {
    HStack(spacing: 8) {
      Text("Usage")
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
      if store.isLoading, hasUsage {
        ProgressView()
          .controlSize(.small)
          .frame(width: 44, height: 44)
          .accessibilityLabel("Updating usage")
      } else {
        Button {
          store.send(.refreshTapped(server))
        } label: {
          Image(systemName: "arrow.clockwise")
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(store.isLoading)
        .accessibilityLabel("Refresh Usage")
        .accessibilityIdentifier("drawer-usage-refresh")
      }
    }
    .padding(.leading, 16)
    .padding(.trailing, 4)
    .padding(.top, 4)
  }

  @ViewBuilder
  private func content(usage: OMPUsage?, now: Date) -> some View {
    if let usage {
      VStack(alignment: .leading, spacing: 18) {
        if let outlook = UsageOutlook(usage: usage, forecast: store.forecast) {
          UsageOutlookCard(outlook: outlook, clock: ripple, refreshedAt: store.usageFetchedAt, isCompact: true)
        }
        if usage.reports.isEmpty {
          Text("No Subscriptions to Show")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        ForEach(usage.reports.indices, id: \.self) { index in
          DrawerUsageReportSection(report: usage.reports[index], forecast: store.forecast, now: now)
        }
        footer(usage)
      }
    } else if store.failed, !store.isLoading {
      Text("Usage isn’t available on this server")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("drawer-usage-unavailable")
    } else {
      HStack(spacing: 8) {
        ProgressView()
          .controlSize(.small)
        Text("Loading usage…")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)
    }
  }

  private func footer(_ usage: OMPUsage) -> some View {
    let time = DrawerUsageText.updated(usage.generatedDate)
    return Text(store.failed ? "Couldn’t refresh usage · Updated \(time)" : "Updated \(time)")
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

nonisolated struct UsageSearch {
  private let terms: [String]
  private let models: [OpenCodeModel]
  private let rememberedModels: [ModelDisplayNames.Entry]

  init(query: String, models: [OpenCodeModel] = [], rememberedModels: [ModelDisplayNames.Entry] = []) {
    self.terms = ModelSearch.normalize(query).split(separator: " ").map(String.init)
    self.models = models
    self.rememberedModels = rememberedModels
  }

  func reports(in usage: OMPUsage, forecast: OMPUsageForecast?) -> [OMPUsageReport] {
    guard !terms.isEmpty else { return usage.reports }
    return usage.reports.compactMap { report in
      let provider = forecast?.providers.first { $0.provider == report.provider }
      let header = ModelSearch.normalize([
        report.provider, DrawerUsageText.providerName(report.provider), report.plan, provider?.label,
      ].compactMap { $0 }.joined(separator: " "))
      let remaining = terms.filter { !header.contains($0) }
      guard !remaining.isEmpty else { return report }

      let windows = report.limits.map { limit in
        let label = provider?.windows.first { $0.limitId == limit.id }?.label
        return ModelSearch.normalize([limit.label, limit.id, limit.window, label].compactMap { $0 }.joined(separator: " "))
      }
      let modelTerms = remaining.filter { term in !windows.contains { $0.contains(term) } }
      if !modelTerms.isEmpty {
        if hasModel(matching: remaining, provider: report.provider) { return report }
        guard modelTerms != remaining, hasModel(matching: modelTerms, provider: report.provider) else { return nil }
      }
      let windowTerms = remaining.filter { !modelTerms.contains($0) }
      let limits = zip(report.limits, windows).compactMap { limit, window in
        windowTerms.allSatisfy { window.contains($0) } ? limit : nil
      }
      guard !limits.isEmpty else { return nil }
      return OMPUsageReport(provider: report.provider, plan: report.plan, limits: limits)
    }
  }

  private func hasModel(matching terms: [String], provider: String) -> Bool {
    let canonical = DrawerUsageText.iconProvider(provider)
    func matches(_ providerID: String) -> Bool { providerID == provider || providerID == canonical }
    func matchesName(_ name: String, _ key: String, _ id: String) -> Bool {
      let text = ModelSearch.normalize("\(name) \(key) \(id)")
      return terms.allSatisfy { text.contains($0) }
    }
    if models.isEmpty {
      return rememberedModels.contains { matches($0.providerID) && matchesName($0.name, $0.key, $0.modelID) }
    }
    return models.contains { model in
      (matches(model.providerID) || model.canonicalProviderID.map(matches) == true)
        && matchesName(model.name, model.key, model.modelID)
    }
  }
}

struct DrawerUsagePage: View {
  let store: StoreOf<DrawerUsageFeature>
  let ripple: UsageRippleClock
  let server: OpenCodeServer
  let navigator: SettingsNavigator
  let sessionsButton: TabPageSessionsButton
  let query: String
  let models: [OpenCodeModel]
  let rememberedModels: [ModelDisplayNames.Entry]

  var body: some View {
    NavigationStack {
      TimelineView(.everyMinute) { context in
        list(now: context.date)
      }
      .refreshable { await store.send(.refreshTapped(server)).finish() }
      .tabPageRoot("Usage", navigator: navigator, sessionsButton: sessionsButton)
    }
    .screenName("Usage")
  }

  private func list(now: Date) -> some View {
    List {
      if let usage = store.usage {
        let search = UsageSearch(query: query, models: models, rememberedModels: rememberedModels)
        let reports = search.reports(in: usage, forecast: store.forecast)
        if query.isEmpty, let outlook = UsageOutlook(usage: usage, forecast: store.forecast) {
          Section {
            UsageOutlookCard(outlook: outlook, clock: ripple, refreshedAt: store.usageFetchedAt)
              .listRowInsets(EdgeInsets())
          }
        }
        if reports.isEmpty {
          Section {
            if query.isEmpty {
              Text("No Subscriptions to Show")
                .foregroundStyle(.secondary)
            } else {
              ContentUnavailableView.search(text: query)
            }
          } footer: {
            updated(usage)
          }
        }
        ForEach(reports.indices, id: \.self) { index in
          Section {
            DrawerUsageReportSection(report: reports[index], forecast: store.forecast, now: now, startsExpanded: true)
              .id(reports[index].provider)
              .padding(.vertical, 6)
          } footer: {
            if index == reports.count - 1 { updated(usage) }
          }
        }
      } else if store.failed, !store.isLoading {
        Text("Usage isn’t available on this server")
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("drawer-usage-unavailable")
      } else {
        HStack(spacing: 8) {
          ProgressView()
          Text("Loading usage…")
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      }
    }
    .listSectionSpacing(.compact)
  }

  private func updated(_ usage: OMPUsage) -> some View {
    let time = DrawerUsageText.updated(usage.generatedDate)
    return Text(store.failed ? "Couldn’t refresh usage · Updated \(time)" : "Updated \(time)")
  }
}

private struct DrawerUsageReportSection: View {
  let report: OMPUsageReport
  let forecast: OMPUsageForecast?
  let now: Date
  var startsExpanded = false
  @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 16

  var body: some View {
    let detail = DrawerUsageText.detail(report)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        ProviderIcon(providerID: report.provider, canonical: DrawerUsageText.iconProvider(report.provider))
          .frame(width: iconSize, height: iconSize)
          .foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 1) {
          Text(DrawerUsageText.providerName(report.provider))
            .font(.subheadline.weight(.semibold))
          if let detail {
            Text(detail)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      ForEach(report.limits) { limit in
        DrawerUsageLimitRow(
          limit: limit,
          window: forecast?.window(provider: report.provider, limitID: limit.id),
          now: now,
          startsExpanded: startsExpanded
        )
      }
    }
  }
}

private struct DrawerUsageLimitRow: View {
  let limit: OMPUsageLimit
  let window: OMPUsageForecast.Window?
  let now: Date
  var startsExpanded = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var expandedChoice: Bool?

  private var isExpanded: Bool { expandedChoice ?? startsExpanded }

  var body: some View {
    let fraction = limit.usedFraction.map { min(max($0, 0), 1) }
    let tone = DrawerUsageTone(fraction: fraction, status: limit.status)
    let percent = fraction.map { DrawerUsageText.percent($0) }
    let reset = DrawerUsageText.reset(limit.resetDate, now: now)
    let state: String? = fraction == nil ? stateText(tone) : nil
    let runway = window.flatMap { UsageRunway(window: $0, resetsAt: limit.resetDate) }
    let forecast = runway == nil ? nil : window?.forecast
    let resetsAt = window?.resetDate ?? limit.resetDate
    let pace = window?.forecast?.pace
    let summary = [
      pace.map(UsagePaceText.accessibilitySummary),
      forecast.flatMap { UsageRunwayText.accessibilitySummary($0, resetsAt: resetsAt, now: now) },
    ].compactMap { $0 }.joined(separator: ". ")
    if let runway, let forecast {
      Button {
        withAnimation(Motion.layout.animation(reduceMotion: reduceMotion)) { expandedChoice = !isExpanded }
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          summaryRows(fraction: fraction, tone: tone, percent: percent, state: state, reset: reset)
          if let pace { UsagePaceLine(pace: pace) }
          DrawerUsageRunwaySection(
            runway: runway,
            forecast: forecast,
            resetsAt: resetsAt,
            tone: tone.color,
            isExpanded: isExpanded,
            now: now
          )
          .padding(.top, 3)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(limit.label)
      .accessibilityValue(accessibilityValue(percent: percent, state: state, reset: reset, forecast: summary.isEmpty ? nil : summary))
      .accessibilityHint(isExpanded ? "Shows a smaller forecast" : "Shows a larger forecast")
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier("drawer-usage-runway-\(limit.id)")
    } else {
      VStack(alignment: .leading, spacing: 5) {
        summaryRows(fraction: fraction, tone: tone, percent: percent, state: state, reset: reset)
        if let pace { UsagePaceLine(pace: pace) }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(limit.label)
      .accessibilityValue(accessibilityValue(percent: percent, state: state, reset: reset, forecast: summary.isEmpty ? nil : summary))
    }
  }

  @ViewBuilder
  private func summaryRows(
    fraction: Double?,
    tone: DrawerUsageTone,
    percent: String?,
    state: String?,
    reset: String?
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(limit.label)
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let percent {
        Text(percent)
          .font(.footnote.weight(.semibold).monospacedDigit())
          .foregroundStyle(tone.color)
      } else if let state {
        Text(state)
          .font(.footnote.weight(.semibold))
          .foregroundStyle(tone.color)
      }
    }
    if let fraction {
      ProgressView(value: fraction)
        .progressViewStyle(.linear)
        .tint(tone.color)
    }
    if let reset {
      Text(reset)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private func stateText(_ tone: DrawerUsageTone) -> String? {
    switch tone {
    case .normal: nil
    case .warning: "Running low"
    case .critical: "Limit reached"
    }
  }

  private func accessibilityValue(percent: String?, state: String?, reset: String?, forecast: String?) -> String {
    [percent.map { "\($0) used" }, state, reset, forecast].compactMap { $0 }.joined(separator: ", ")
  }
}

private struct UsagePaceLine: View {
  let pace: OMPUsageForecast.Pace

  var body: some View {
    let color = UsagePaceText.color(pace.advice)
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(UsagePaceText.verdict(pace.advice))
        .font(.footnote.weight(.semibold))
        .frame(maxWidth: .infinity, alignment: .leading)
      Text("\(UsagePaceText.index(pace)) at reset")
        .font(.footnote.monospacedDigit())
    }
    .foregroundStyle(color)
    .padding(.top, 2)
  }
}

private struct DrawerUsageRunwaySection: View {
  let runway: UsageRunway
  let forecast: OMPUsageForecast.Projection
  let resetsAt: Date?
  let tone: Color
  let isExpanded: Bool
  let now: Date
  @ScaledMetric(relativeTo: .caption) private var chevronSize: CGFloat = 11

  var body: some View {
    let caption = UsageRunwayText.caption(forecast, resetsAt: resetsAt, now: now)
    let runsOut = UsageRunwayText.runsOut(forecast, resetsAt: resetsAt)
    let note = UsageRunwayText.confidenceNote(forecast)
    let reasons = UsageRunwayText.reasons(forecast)
    let pace = isExpanded ? UsageRunwayText.pace(forecast) : nil
    VStack(alignment: .leading, spacing: 4) {
      UsageRunwayChart(runway: runway, tone: tone, size: isExpanded ? .detail : .compact)
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        captionText(caption, runsOut: runsOut, note: note)
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.down")
          .font(.system(size: chevronSize, weight: .semibold))
          .foregroundStyle(.tertiary)
          .rotationEffect(.degrees(isExpanded ? 180 : 0))
          .accessibilityHidden(true)
      }
      if let reasons {
        Text(reasons)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(isExpanded ? nil : 1)
          .fixedSize(horizontal: false, vertical: isExpanded)
      }
      if let pace {
        Text(pace)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func captionText(_ caption: String?, runsOut: Bool, note: String?) -> Text {
    let lead = Text(caption ?? "")
      .foregroundStyle(runsOut ? DrawerUsageTone.warning.color : Color.secondary)
      .fontWeight(runsOut ? .semibold : .regular)
    guard let note else { return lead }
    let tail = Text(caption == nil ? note : " · \(note)").foregroundStyle(Color.secondary)
    return Text("\(lead)\(tail)")
  }
}
