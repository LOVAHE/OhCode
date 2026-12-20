import SwiftUI

struct SessionTabBarContext {
  var selected: SessionTabBarTab
  var canStartNewSession: Bool
  var isSearching: Bool
  var onSelect: (SessionTabBarTab) -> Void
  var onSearch: () -> Void
}

nonisolated enum SessionTabBarMetrics {
  static let gap: CGFloat = 12
  static let glassSpacing: CGFloat = 6
  static let composerGap: CGFloat = 10
  static let dropletInset: CGFloat = 4
  static let heldScale = CGSize(width: 1.33, height: 1.27)
  static let bulge: CGFloat = 1.16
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
        SessionTabBarRoom(isHidden: bridge.tabBarHidden) {
          SessionTabBar(context: context)
            .hiddenUnderComposerPanel(isCovered)
        }
      }
    }
  }
}

private struct SessionTabBarRoom<Bar: View>: View {
  let isHidden: Bool
  @ViewBuilder let bar: Bar
  @Environment(ComposerKeyboardProgress.self) private var keyboard
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let keys = min(max(1 - keyboard.progress, 0), 1)
    let shown = isHidden ? 0 : keys
    SessionTabBarReveal(fraction: reduceMotion ? keys : shown) {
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

struct SessionTabPageBar: View {
  let context: SessionTabBarContext
  @Binding var room: CGFloat
  @State private var windowBottom: CGFloat?

  var body: some View {
    Color.clear
      .overlay(alignment: .bottom) {
        SessionTabBar(context: context)
          .padding(.horizontal, ComposerTunables.horizontalMargin.value)
          .padding(.bottom, ComposerTunables.restingBottomGap(windowBottom: windowBottom))
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 + SessionTabBarMetrics.composerGap }
      }
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { windowBottom = $0 }
      .ignoresSafeArea(.keyboard, edges: .bottom)
  }
}

private struct SessionTabBar: View {
  let context: SessionTabBarContext
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 56

  var body: some View {
    GlassEffectContainer(spacing: SessionTabBarMetrics.glassSpacing) {
      HStack(spacing: 0) {
        SessionTabCapsule(context: context, height: height, isInteractive: true)
          .layoutPriority(1)
        Spacer(minLength: SessionTabBarMetrics.gap)
        SessionTabSearchCircle(height: height, action: context.onSearch)
      }
    }
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .excludedFromDrawerPan()
    .opacity(context.isSearching ? 0 : 1)
    .allowsHitTesting(!context.isSearching)
    .accessibilityHidden(context.isSearching)
  }
}

struct SessionTabSearchCircle: View {
  let height: CGFloat
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "magnifyingglass")
        .font(.body.weight(.semibold))
        .foregroundStyle(.primary)
        .openCodeGlassCircle(height, clear: true)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Search")
    .accessibilityHint("Searches your sessions")
    .accessibilityIdentifier("session-tab-search")
    .accessibilityShowsLargeContentViewer {
      Label("Search", systemImage: "magnifyingglass")
    }
  }
}

struct SessionTabCapsule: View {
  let context: SessionTabBarContext
  let height: CGFloat
  let isInteractive: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  @GestureState private var heldX: CGFloat?
  @State private var width: CGFloat = 0
  @State private var bulges = false

  private let tabs = SessionTabBarTab.allCases

  var body: some View {
    HStack(spacing: 0) {
      ForEach(tabs, id: \.self) { tab in
        segment(tab)
      }
    }
    .frame(maxWidth: .infinity)
    .background(alignment: .leading) { droplet }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .contentShape(.rect)
    .gesture(drag, isEnabled: isInteractive)
    .openCodeGlass(in: .capsule, interactive: isInteractive, clear: true)
    .openCodeTapTarget()
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isTabBar)
    .onChange(of: context.selected) {
      guard !reduceMotion else { return }
      withAnimation(Motion.press.animation(reduceMotion: reduceMotion)) {
        bulges = true
      } completion: {
        withAnimation(Motion.layout.animation(reduceMotion: reduceMotion)) { bulges = false }
      }
    }
  }

  private var tabWidth: CGFloat { width / CGFloat(tabs.count) }

  @ViewBuilder
  private var droplet: some View {
    if tabWidth > 0 {
      let index = tabs.firstIndex(of: context.selected) ?? 0
      let center = heldX.map { min(max($0, tabWidth / 2), width - tabWidth / 2) }
        ?? (CGFloat(index) + 0.5) * tabWidth
      let held = heldX != nil && !reduceMotion
      GlassEffectContainer {
        Color.clear
          .frame(width: tabWidth - 2 * SessionTabBarMetrics.dropletInset, height: height - 2 * SessionTabBarMetrics.dropletInset)
          .glassEffect(.regular.tint(ThemePalette.accent.opacity(contrast == .increased ? 0.32 : 0.16)), in: .capsule)
      }
      .scaleEffect(
        x: held ? SessionTabBarMetrics.heldScale.width : 1,
        y: held ? SessionTabBarMetrics.heldScale.height : bulges ? SessionTabBarMetrics.bulge : 1
      )
      .frame(width: tabWidth, height: height)
      .offset(x: center - tabWidth / 2)
      .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: center)
      .animation(Motion.press.animation(held ? .enter : .exit, reduceMotion: reduceMotion), value: held)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  private var drag: some Gesture {
    DragGesture(minimumDistance: 0)
      .updating($heldX) { value, state, _ in state = value.location.x }
      .onEnded { value in
        let index = SessionTabBarSelection.index(at: value.location.x, width: width, count: tabs.count)
        select(tabs[index])
      }
  }

  private func enabled(_ tab: SessionTabBarTab) -> Bool {
    tab != .chat || context.canStartNewSession
  }

  private func select(_ tab: SessionTabBarTab) {
    guard enabled(tab) else { return }
    context.onSelect(tab)
  }

  private func segment(_ tab: SessionTabBarTab) -> some View {
    let isSelected = context.selected == tab
    let symbol = tab.symbol(selected: isSelected)
    return Image(systemName: symbol)
      .font(.body.weight(.semibold))
      .foregroundStyle(enabled(tab) ? .primary : .tertiary)
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .contentShape(.rect)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(tab.title)
      .accessibilityHint(tab == .chat && isSelected ? "Double-tap again for a new session" : "")
      .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
      .accessibilityRespondsToUserInteraction(enabled(tab))
      .accessibilityAction { select(tab) }
      .accessibilityIdentifier(tab.identifier)
      .accessibilityShowsLargeContentViewer {
        Label(tab.title, systemImage: symbol)
      }
  }
}
