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
          DrawerUsageReportSection(report: usage.reports[index], now: now)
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
        DrawerUsageLimitRow(limit: limit, now: now)
      }
    }
  }
}

private struct DrawerUsageLimitRow: View {
  let limit: OMPUsageLimit
  let now: Date

  var body: some View {
    let fraction = limit.usedFraction.map { min(max($0, 0), 1) }
    let tone = DrawerUsageTone(fraction: fraction, status: limit.status)
    let percent = fraction.map { DrawerUsageText.percent($0) }
    let reset = DrawerUsageText.reset(limit.resetDate, now: now)
    let state: String? = fraction == nil ? stateText(tone) : nil
    VStack(alignment: .leading, spacing: 5) {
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
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(limit.label)
    .accessibilityValue(accessibilityValue(percent: percent, state: state, reset: reset))
  }

  private func stateText(_ tone: DrawerUsageTone) -> String? {
    switch tone {
    case .normal: nil
    case .warning: "Running low"
    case .critical: "Limit reached"
    }
  }

  private func accessibilityValue(percent: String?, state: String?, reset: String?) -> String {
    [percent.map { "\($0) used" }, state, reset].compactMap { $0 }.joined(separator: ", ")
  }
}
