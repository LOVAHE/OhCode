import ComposableArchitecture
import SwiftUI

struct SessionTabBarContext {
  var isDraft: Bool
  var isSettingsShown: Bool
  var server: OpenCodeServer
  var canStartNewSession: Bool
  var onNewSession: () -> Void
  var onSettings: () -> Void
  var onSearch: () -> Void
}

nonisolated enum SessionTabBarMetrics {
  static let gap: CGFloat = 12
  static let glassSpacing: CGFloat = 6
  static let composerGap: CGFloat = 10
  static let highlightInset: CGFloat = 4
}

extension View {
  func sessionTabBar(_ context: SessionTabBarContext?, bridge: SessionScrollEdgeBridge, isCovered: Bool) -> some View {
    modifier(SessionTabBarSlot(context: context, bridge: bridge, isCovered: isCovered))
  }
}

private struct SessionTabBarSlot: ViewModifier {
  let context: SessionTabBarContext?
  let bridge: SessionScrollEdgeBridge
  let isCovered: Bool

  func body(content: Content) -> some View {
    VStack(spacing: 0) {
      content
      if let context {
        SessionTabBarRoom {
          SessionTabBar(context: context, bridge: bridge)
            .hiddenUnderComposerPanel(isCovered)
        }
      }
    }
  }
}

private struct SessionTabBarRoom<Bar: View>: View {
  @ViewBuilder let bar: Bar
  @Environment(ComposerKeyboardProgress.self) private var keyboard

  var body: some View {
    let shown = min(max(1 - keyboard.progress, 0), 1)
    SessionTabBarReveal(fraction: shown) {
      bar.padding(.top, SessionTabBarMetrics.composerGap)
    }
    .opacity(shown)
    .allowsHitTesting(shown > 0.95)
    .accessibilityHidden(shown < 0.95)
  }
}

private struct SessionTabBarReveal: Layout {
  var fraction: CGFloat

  var animatableData: CGFloat {
    get { fraction }
    set { fraction = newValue }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let bar = subviews.first else { return .zero }
    let size = bar.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(width: proposal.width ?? size.width, height: size.height * fraction)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let bar = subviews.first else { return }
    bar.place(
      at: CGPoint(x: bounds.minX, y: bounds.minY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: nil)
    )
  }
}

private struct SessionTabBar: View {
  let context: SessionTabBarContext
  let bridge: SessionScrollEdgeBridge

  var body: some View {
    SessionTabBarContent(context: context, isMinimized: bridge.tabBarMinimized)
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }
}

private struct SessionTabBarContent: View {
  let context: SessionTabBarContext
  let isMinimized: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  @ScaledMetric(relativeTo: .body) private var expandedHeight: CGFloat = 56
  @ScaledMetric(relativeTo: .body) private var minimizedHeight: CGFloat = 44
  @ScaledMetric(relativeTo: .body) private var minimizedSegmentWidth: CGFloat = 48
  @Namespace private var selectionNamespace
  @State private var isUsageShown = false
  @State private var usageSlot = MadeOnce<StoreOf<DrawerUsageFeature>>()

  private var usageStore: StoreOf<DrawerUsageFeature> {
    usageSlot.make {
      Store(initialState: DrawerUsageFeature.State()) { DrawerUsageFeature() }
    }
  }

  var body: some View {
    let height = isMinimized ? minimizedHeight : expandedHeight
    let selected = SessionTabBarSelection.selected(
      isDraft: context.isDraft,
      isUsageShown: isUsageShown,
      isSettingsShown: context.isSettingsShown
    )
    GlassEffectContainer(spacing: SessionTabBarMetrics.glassSpacing) {
      HStack(spacing: 0) {
        segments(selected: selected, height: height)
          .layoutPriority(1)
        Spacer(minLength: SessionTabBarMetrics.gap)
        searchButton(height: height)
      }
    }
    .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: selected)
  }

  private func segments(selected: SessionTabBarTab?, height: CGFloat) -> some View {
    HStack(spacing: 0) {
      ForEach(SessionTabBarTab.allCases, id: \.self) { tab in
        segment(tab, isSelected: selected == tab, height: height)
      }
    }
    .frame(maxWidth: isMinimized ? nil : .infinity)
    .glassEffect(.regular.interactive(), in: .capsule)
    .openCodeTapTarget(accessibility: false)
  }

  private func segment(_ tab: SessionTabBarTab, isSelected: Bool, height: CGFloat) -> some View {
    let enabled = tab != .newSession || context.canStartNewSession
    return Button {
      tapped(tab)
    } label: {
      Image(systemName: tab.symbol(selected: isSelected))
        .font(.body.weight(.semibold))
        .foregroundStyle(enabled ? .primary : .tertiary)
        .frame(width: isMinimized ? minimizedSegmentWidth : nil, height: height)
        .frame(maxWidth: isMinimized ? nil : .infinity)
        .background { highlight(isSelected) }
        .openCodeTapTarget()
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .accessibilityLabel(tab.title)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier(tab.identifier)
    .accessibilityShowsLargeContentViewer {
      Label(tab.title, systemImage: tab.symbol(selected: isSelected))
    }
    .popover(isPresented: tab == .usage ? $isUsageShown : .constant(false)) {
      DrawerUsageCard(store: usageStore, server: context.server)
        .presentationCompactAdaptation(.popover)
    }
  }

  @ViewBuilder
  private func highlight(_ isSelected: Bool) -> some View {
    if isSelected {
      Capsule()
        .fill(Color.primary.opacity(contrast == .increased ? 0.22 : 0.12))
        .padding(SessionTabBarMetrics.highlightInset)
        .matchedGeometryEffect(id: "selection", in: selectionNamespace)
    }
  }

  private func searchButton(height: CGFloat) -> some View {
    Button {
      context.onSearch()
    } label: {
      Image(systemName: "magnifyingglass")
        .font(.body.weight(.semibold))
        .foregroundStyle(.primary)
        .openCodeGlassCircle(height)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Search")
    .accessibilityHint("Searches your sessions")
    .accessibilityIdentifier("session-tab-search")
    .accessibilityShowsLargeContentViewer {
      Label("Search", systemImage: "magnifyingglass")
    }
  }

  private func tapped(_ tab: SessionTabBarTab) {
    switch tab {
    case .newSession: context.onNewSession()
    case .usage: isUsageShown = true
    case .settings: context.onSettings()
    }
  }
}
