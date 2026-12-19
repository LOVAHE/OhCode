import ComposableArchitecture
import SwiftUI

struct DrawerUsageButton: View {
  let server: OpenCodeServer
  @State private var storeSlot = MadeOnce<StoreOf<DrawerUsageFeature>>()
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
      DrawerUsageCard(store: store, server: server)
        .presentationCompactAdaptation(.popover)
    }
  }
}

struct DrawerUsageCard: View {
  let store: StoreOf<DrawerUsageFeature>
  let server: OpenCodeServer
  @ScaledMetric(relativeTo: .body) private var width: CGFloat = 300
  @State private var contentHeight: CGFloat?

  init(store: StoreOf<DrawerUsageFeature>, server: OpenCodeServer) {
    self.store = store
    self.server = server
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

private struct DrawerUsageReportSection: View {
  let report: OMPUsageReport
  let forecast: OMPUsageForecast?
  let now: Date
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
          now: now
        )
      }
    }
  }
}

private struct DrawerUsageLimitRow: View {
  let limit: OMPUsageLimit
  let window: OMPUsageForecast.Window?
  let now: Date
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isExpanded = false

  var body: some View {
    let fraction = limit.usedFraction.map { min(max($0, 0), 1) }
    let tone = DrawerUsageTone(fraction: fraction, status: limit.status)
    let percent = fraction.map { DrawerUsageText.percent($0) }
    let reset = DrawerUsageText.reset(limit.resetDate, now: now)
    let state: String? = fraction == nil ? stateText(tone) : nil
    let runway = window.flatMap { UsageRunway(window: $0, resetsAt: limit.resetDate) }
    let forecast = runway == nil ? nil : window?.forecast
    let resetsAt = window?.resetDate ?? limit.resetDate
    let summary = forecast.flatMap { UsageRunwayText.accessibilitySummary($0, resetsAt: resetsAt, now: now) }
    if let runway, let forecast {
      Button {
        withAnimation(Motion.layout.animation(reduceMotion: reduceMotion)) { isExpanded.toggle() }
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          summaryRows(fraction: fraction, tone: tone, percent: percent, state: state, reset: reset)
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
      .accessibilityValue(accessibilityValue(percent: percent, state: state, reset: reset, forecast: summary))
      .accessibilityHint(isExpanded ? "Shows a smaller forecast" : "Shows a larger forecast")
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier("drawer-usage-runway-\(limit.id)")
    } else {
      VStack(alignment: .leading, spacing: 5) {
        summaryRows(fraction: fraction, tone: tone, percent: percent, state: state, reset: reset)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(limit.label)
      .accessibilityValue(accessibilityValue(percent: percent, state: state, reset: reset, forecast: nil))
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
