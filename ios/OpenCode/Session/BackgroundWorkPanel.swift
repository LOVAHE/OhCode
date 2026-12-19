import ComposableArchitecture
import SwiftUI
import UIKit

/// The bounds the panel grows out of: the background-activity capsule, the
/// todo pill, and the composer pill rows it widens across.
private struct BackgroundActivityAnchorKey: PreferenceKey {
  static let defaultValue: [String: Anchor<CGRect>] = [:]
  static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
    value.merge(nextValue()) { current, _ in current }
  }
}

extension View {
  /// Marks the capsule the background-work panel anchors to.
  func backgroundActivityAnchor() -> some View {
    transformAnchorPreference(key: BackgroundActivityAnchorKey.self, value: .bounds) { $0["capsule"] = $1 }
  }

  func todoPillAnchor() -> some View {
    transformAnchorPreference(key: BackgroundActivityAnchorKey.self, value: .bounds) { $0["todo"] = $1 }
  }

  func composerPillRowsAnchor() -> some View {
    transformAnchorPreference(key: BackgroundActivityAnchorKey.self, value: .bounds) { $0["rows"] = $1 }
  }

  /// The background-work panel above the composer and the shell output sheet.
  /// `isCovered`: a panel grown out of the composer (the model list, the
  /// level picker) stands over the capsule's place, so it hides like the pills.
  /// `transcript`: a vertical drag on the capsule scrolls it.
  func backgroundWork(
    store: StoreOf<SessionFeature>, isPresented: Binding<Bool>,
    section: Binding<BackgroundWorkSection> = .constant(.work), isCovered: Bool = false,
    transcript: SessionScrollEdgeBridge? = nil, onToggle: @escaping () -> Void = {}
  ) -> some View {
    modifier(BackgroundWorkPresentation(
      store: store, isPresented: isPresented, section: section, isCovered: isCovered, transcript: transcript, onToggle: onToggle
    ))
  }
}

private struct BackgroundWorkCoversPillsKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// The open panel covers the composer pills beside and above the capsule.
  fileprivate var backgroundWorkCoversPills: Bool {
    get { self[BackgroundWorkCoversPillsKey.self] }
    set { self[BackgroundWorkCoversPillsKey.self] = newValue }
  }
}

/// A composer pill the open panel grows over: it steps aside rather than
/// show through the panel's glass.
private struct CoveredByBackgroundWork: ViewModifier {
  @Environment(\.backgroundWorkCoversPills) private var covered

  func body(content: Content) -> some View {
    content
      .opacity(covered ? 0 : 1)
      .allowsHitTesting(!covered)
      .accessibilityHidden(covered)
  }
}

extension View {
  func coveredByBackgroundWork() -> some View {
    modifier(CoveredByBackgroundWork())
  }
}

private struct BackgroundWorkPresentation: ViewModifier {
  @Bindable var store: StoreOf<SessionFeature>
  @Binding var isPresented: Bool
  @Binding var section: BackgroundWorkSection
  let isCovered: Bool
  let transcript: SessionScrollEdgeBridge?
  /// Before the capsule toggles the panel (the composer gives up focus).
  let onToggle: () -> Void

  init(
    store: StoreOf<SessionFeature>, isPresented: Binding<Bool>, section: Binding<BackgroundWorkSection>, isCovered: Bool,
    transcript: SessionScrollEdgeBridge?, onToggle: @escaping () -> Void
  ) {
    _store = Bindable(store)
    _isPresented = isPresented
    _section = section
    self.isCovered = isCovered
    self.transcript = transcript
    self.onToggle = onToggle
    // A session that opens on running work shows its capsule at once.
    _capsuleShown = State(initialValue: store.hasBackgroundWork)
    _capsuleMounted = State(initialValue: store.hasBackgroundWork)
    BackgroundWorkTunables.register()
  }
  @State private var stage = BackgroundWorkStage.closed
  /// Landed open: accessibility meets the panel. (The orbs run throughout.)
  @State private var settled = false
  /// The rows' height, measured while the capsule shows, so the panel's
  /// glass is laid out at its real height before it morphs.
  @State private var contentHeight: CGFloat?
  @State private var todoContentHeight: CGFloat?
  @State private var retained = Retained()
  /// The session whose work the glass shows.
  @State private var glassSession: String?
  /// Each open, close, or reset starts a new motion; a superseded one's
  /// completion must not settle or close the glass mid-flight.
  @State private var motion = 0
  @State private var dragController = BackgroundWorkDragController()
  @GestureState private var isGestureActive = false
  @State private var scrollOffset: CGFloat = 0
  /// The capsule's glass is up: it follows the work on an animation, so it
  /// materializes and dematerializes inside the container.
  @State private var capsuleShown = false
  /// The container and the capsule's last frame and rows stay until its
  /// glass has finished leaving.
  @State private var capsuleMounted = false
  /// UIKit draws the session: false under a pushed subagent or web page,
  /// behind Catch Up's card or under Settings, so the glyphs and the shell
  /// probe stop there.
  @State private var isDrawn = true
  @Namespace private var glassNamespace
  @Environment(\.accessibilityReduceMotion) private var reducedMotion
  @Environment(\.colorScheme) private var colorScheme
  /// What the glass last showed. When the work ends, the capsule and its
  /// rows leave the session at once; the panel closes over what it had.
  final class Retained {
    nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
    var capsule: CGRect?
    var todo: CGRect?
    var pillRows: CGRect?
    var agents: [OpenCodeSession] = []
    var shells: [OpenCodeShell] = []
    var scripts: [BackgroundScript] = []
    var todos: [TodoProgressItem] = []
  }

  #if DEBUG
  @State private var trace = GlassMorphTrace()
  @State private var dragTrace = GlassMorphTrace()
  /// `-lab-glass-trace`: each stage the glass passed through, and why it
  /// closed without landing (`fade`, `reset`), for UI tests.
  @State private var stageLog: [String] = []
  @State private var countChanges = 0
  /// Window frames of the capsule's glass and the panel, for the trace.
  @State private var traced = TracedFrames()
  final class TracedFrames {
    nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
    var pill = CGRect.zero
    var panel = CGRect.zero
    var placed = CGRect.zero
  }
  #endif

  func body(content: Content) -> some View {
    let currentDrag = dragController.drag
    let active = (agents: store.activeSubagents, shells: store.backgroundShells, scripts: store.backgroundScripts)
    let hasWork = !active.agents.isEmpty || !active.shells.isEmpty || !active.scripts.isEmpty
    content
      .environment(\.backgroundWorkCoversPills, stage == .panel)
      .overlayPreferenceValue(BackgroundActivityAnchorKey.self) { anchors in
        GeometryReader { proxy in
          surface(
            live: anchors["capsule"].map { proxy[$0] },
            todo: anchors["todo"].map { proxy[$0] }, pillRows: anchors["rows"].map { proxy[$0] },
            active: active, hasWork: hasWork, drag: currentDrag, in: proxy
          )
        }
      }
      .onChange(of: isPresented) { _, presented in
        if presented {
          guard stage != .panel else { return }
          guard section == .work || store.showsTodoProgress else {
            isPresented = false
            return
          }
          #if DEBUG
          trace.begin(
            "open", from: traced.pill, region: traced.pill.union(traced.panel),
            followingGlyphs: true
          )
          #endif
          open()
        } else if stage == .panel {
          #if DEBUG
          let startRect = traced.placed != .zero ? traced.placed : traced.panel
          trace.begin(
            "close", from: startRect, region: traced.pill.union(traced.panel).union(startRect),
            followingGlyphs: true
          )
          #endif
          close()
        }
      }
      #if DEBUG
      .overlay(alignment: .topLeading) {
        if GlassMorphTrace.isEnabled {
          Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier("background-work-glass-trace")
            .accessibilityValue([trace.summary, dragTrace.summary].filter { !$0.isEmpty }.joined(separator: "|"))
          Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier("background-work-stages")
            .accessibilityValue(stageLog.joined(separator: " "))
        }
      }
      .onChange(of: stage) { _, stage in
        if GlassMorphTrace.isEnabled { stageLog.append(String(describing: stage)) }
      }
      // `-lab-count-trace`: each change of counts with the capsule at rest,
      // as `count-<n>`, follows its glass resizing and how far its words reach.
      .onChange(of: [active.agents.count, active.shells.count, active.scripts.count]) { _, _ in
        guard GlassMorphTrace.tracesCounts, stage == .closed, traced.pill != .zero,
              abs(traced.pill.minX - 20) < 2 else { return }
        countChanges += 1
        trace.begin("count-\(countChanges)", from: traced.pill, region: traced.pill, matchingCorner: true, probingInk: true)
      }
      #endif
      .onChange(of: hasWork) { _, hasWork in
        if hasWork {
          // Work returning mid-fade starts a capsule at rest.
          if section == .work {
            motion += 1
            if !isPresented {
              stage = .closed
              dragController.reset()
            }
          }
          capsuleMounted = true
          withAnimation(Motion.microIn.animation(reduceMotion: reducedMotion)) { capsuleShown = true }
        } else if section == .todo, isPresented || stage != .closed {
          capsuleShown = false
          capsuleMounted = false
        } else if isPresented {
          // The binding's change closes it.
          isPresented = false
        } else if stage != .closed {
          // Mid-close: the glass leaves where it is.
          close()
        } else {
          dismissCapsule()
        }
      }
      .onChange(of: store.showsTodoProgress) { _, shows in
        if !shows, section == .todo, isPresented { isPresented = false }
      }
      // Opening taps, closing is quiet, like the attachment menu.
      .haptic(.tap, trigger: isPresented) { _, open in open }
      .onChange(of: store.session?.id) { _, _ in reset() }
      .onChange(of: store.taskIdentity) { _, _ in reset() }
      // A call takes the composer's place; its transcript covers the pills.
      .onChange(of: store.voice != nil) { _, inCall in
        if inCall { isPresented = false }
      }
      .onChange(of: isCovered) { _, covered in
        if covered {
          dragController.reset()
          if isPresented {
            isPresented = false
          } else if stage != .closed {
            close()
          }
        } else if store.hasBackgroundWork {
          capsuleShown = true
        }
      }
      .onChange(of: store.isCovered) { _, covered in
        if covered { settleClosedImmediately() }
      }
      .onChange(of: isDrawn) { _, drawn in
        if !drawn, isPresented || stage != .closed || dragController.drag.isDragging {
          settleClosedImmediately()
        }
      }
      .onDisappear {
        settleClosedImmediately()
      }
      .onChange(of: isGestureActive) { _, active in
        if !active, dragController.drag.isDragging, stage == .panel {
          finishDrag(velocity: 0)
        }
      }
      .sheet(item: $store.scope(\.shellOutput, action: \.shellOutput)) { shellStore in
        ShellOutputView(store: shellStore)
      }
  }

  /// The capsule's frame, or while the panel is up or closing, where it last was.
  private func capsule(_ live: CGRect?) -> CGRect? {
    if let live { retained.capsule = live }
    return live ?? (stage == .closed && !capsuleMounted ? nil : retained.capsule)
  }

  private typealias TodoRoot = (pill: CGRect, rows: CGRect)

  private func todoRoot(_ live: CGRect?, rows liveRows: CGRect?) -> TodoRoot? {
    if let live { retained.todo = live }
    if let liveRows { retained.pillRows = liveRows }
    let kept = section == .todo && stage != .closed
    guard let pill = live ?? (kept ? retained.todo : nil), let rows = liveRows ?? retained.pillRows else { return nil }
    return (pill, rows)
  }

  private typealias ActiveRows = (agents: [OpenCodeSession], shells: [OpenCodeShell], scripts: [BackgroundScript])

  @ViewBuilder
  private func surface(
    live: CGRect?, todo liveTodo: CGRect?, pillRows: CGRect?, active: ActiveRows, hasWork: Bool, drag: BackgroundWorkDrag, in proxy: GeometryProxy
  ) -> some View {
    let capsule = capsule(live)
    let todo = todoRoot(liveTodo, rows: pillRows)
    let isPanel = stage == .panel
    let dims = isPanel && section == .work
    if capsule != nil || capsuleMounted || todo != nil {
    ZStack(alignment: .topLeading) {
      Color.black.opacity(colorScheme == .dark ? 0.32 : 0.1)
        .opacity(dims ? 1 : 0)
        .animation(Motion.dim.animation(dims ? .enter : .exit, reduceMotion: reducedMotion), value: dims)
        .ignoresSafeArea()
        .contentShape(.rect)
        .onTapGesture { isPresented = false }
        .allowsHitTesting(dims && isPresented)
        .accessibilityHidden(true)
      if section == .todo, let todo {
        Color.clear
          .frame(width: proxy.size.width, height: max(0, todo.pill.maxY + proxy.safeAreaInsets.top))
          .contentShape(.rect)
          .offset(y: -proxy.safeAreaInsets.top)
          .onTapGesture { isPresented = false }
          .allowsHitTesting(isPanel && isPresented)
          .accessibilityHidden(true)
      }
      // Kept while the capsule's glass leaves with the work, so it goes
      // inside the container, never with it.
      GlassEffectContainer {
        ZStack(alignment: .topLeading) {
          glass(
            capsule: capsule, live: live != nil, todo: todo, todoLive: liveTodo != nil,
            active: active, hasWork: hasWork, isPanel: isPanel, drag: drag, in: proxy
          )
        }
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
      }
      // Like the pills it grows from, it hides under a panel grown out of
      // the composer.
      .hiddenUnderComposerPanel(isCovered)
    }
    .frame(width: proxy.size.width, height: proxy.size.height)
    .background { DrawnProbe { isDrawn = $0 } }
    }
  }

  private struct PanelFrames {
    let pill: CGRect
    let panel: CGRect
    let maxHeight: CGFloat
  }

  private var sectionHeight: CGFloat? {
    section == .todo ? todoContentHeight : contentHeight
  }

  private func panelFrames(
    capsule: CGRect?, todo: TodoRoot?, agents: [OpenCodeSession], shells: [OpenCodeShell], scripts: [BackgroundScript],
    todos: [TodoProgressItem], in proxy: GeometryProxy
  ) -> PanelFrames? {
    guard let root = section == .todo ? todo?.pill : capsule else { return nil }
    let pill = root.insetBy(dx: 0, dy: BackgroundWorkMotion.capsuleInset)
    let maxHeight = max(160, pill.maxY - proxy.safeAreaInsets.top - 72)
    let estimate = section == .todo
      ? BackgroundWorkPanel.estimatedHeight(agents: [], shells: [], todos: todos)
      : BackgroundWorkPanel.estimatedHeight(agents: agents, shells: shells, scripts: scripts)
    let height = max(pill.height, min(sectionHeight ?? estimate, maxHeight))
    // Rooted on the capsule: its bottom and leading edges are the
    // capsule's, and it widens across the composer's column and up. From
    // the todo pill, it spans the pill rows.
    let leading = section == .todo ? todo?.rows.minX ?? pill.minX : pill.minX
    let width = section == .todo ? todo?.rows.width ?? pill.width : proxy.size.width - 2 * pill.minX
    let panel = CGRect(x: leading, y: pill.maxY - height, width: max(pill.width, width), height: height)
    return PanelFrames(pill: pill, panel: panel, maxHeight: maxHeight)
  }

  @ViewBuilder
  private func glass(
    capsule: CGRect?, live: Bool, todo: TodoRoot?, todoLive: Bool, active: ActiveRows, hasWork: Bool, isPanel: Bool,
    drag: BackgroundWorkDrag, in proxy: GeometryProxy
  ) -> some View {
    let (agents, shells, scripts) = rows(active)
    let todos = todoRows()
    let origin = proxy.frame(in: .global).origin
    if let frames = panelFrames(capsule: capsule, todo: todo, agents: agents, shells: shells, scripts: scripts, todos: todos, in: proxy) {
      let showsTodos = section == .todo
      #if DEBUG
      let _ = (traced.pill = frames.pill.offsetBy(dx: origin.x, dy: origin.y), traced.panel = frames.panel.offsetBy(dx: origin.x, dy: origin.y))
      #endif
      // The panel's own gate stays mounted: a closing panel's leaving copy
      // can outlive the close (a fling holds off its removal), and with its
      // drag gesture it took every drag over the transcript (p547). Gated
      // here, live, it takes nothing from the moment any close begins.
      ZStack(alignment: .topLeading) {
        if isPanel {
          panelGlass(
            agents: showsTodos ? [] : agents, shells: showsTodos ? [] : shells, scripts: showsTodos ? [] : scripts,
            todos: showsTodos ? todos : [], panel: frames.panel, pill: frames.pill,
            maxHeight: frames.maxHeight, drag: drag, origin: origin
          )
        }
      }
      .allowsHitTesting(isPanel && isPresented)
    }
    if !isPanel, capsuleShown, let capsule {
      capsuleButton(capsule: capsule, agents: agents, shells: shells, scripts: scripts, hasWork: hasWork, in: proxy)
    }
    if !isPanel, live, let capsule {
      // Measured while the capsule shows, out of sight and touch, so
      // opening lays the panel out at its real height at once.
      rowsView(agents: agents, shells: shells, scripts: scripts, todos: [], maxHeight: 0, isLive: false, isScrollable: false)
        .frame(width: max(capsule.width, proxy.size.width - 2 * capsule.minX))
        .fixedSize(horizontal: false, vertical: true)
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    if !isPanel, todoLive, let todo {
      rowsView(agents: [], shells: [], scripts: [], todos: todos, maxHeight: 0, isLive: false, isScrollable: false)
        .frame(width: todo.rows.width)
        .fixedSize(horizontal: false, vertical: true)
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  /// The capsule: its glass shares the panel's identity, so tapping it
  /// morphs this glass into the panel.
  private func capsuleButton(
    capsule: CGRect, agents: [OpenCodeSession], shells: [OpenCodeShell], scripts: [BackgroundScript], hasWork: Bool, in proxy: GeometryProxy
  ) -> some View {
    let summary = BackgroundWorkPanel.summary(agents: agents.count, shells: shells.count, scripts: scripts.count)
    let height = max(0, capsule.height - 2 * BackgroundWorkMotion.capsuleInset)
    // Keep the panel's shape type and glass identity, but give interactive
    // glass the actual end-cap radius instead of relying on path clamping.
    let shape = RoundedRectangle(cornerRadius: GlassGeometry.radius(BackgroundWorkMotion.panelRadius, height: height), style: .continuous)
    // From the capsule's leading edge to the trailing one: the glass sizes
    // to its own words inside it, so its width, its words and its glyph
    // change in one transaction rather than waiting on the pill row's.
    let room = max(capsule.width, proxy.size.width - capsule.minX)
    return Button {
      onToggle()
      section = .work
      isPresented.toggle()
    } label: {
      BackgroundWorkCapsuleLabel(agents: agents.count, shells: shells.count, scripts: scripts.count) {
        BackgroundWorkGlyph(
          agents: agents, shells: shells, hasScripts: !scripts.isEmpty, waiting: store.waitingSessionIDs, probe: store.shellGlyphProbe, isPaused: !isDrawn
        )
          #if DEBUG
          .environment(\.glyphStepTrace, GlassMorphTrace.isEnabled ? "capsule" : nil)
          #endif
      }
      .frame(height: height)
      // A word leaving fades where it stood; never past the glass.
      .clipShape(shape)
      .glassEffect(.regular.interactive(), in: shape)
      .glassEffectID("background-work", in: glassNamespace)
      // Arriving or leaving with the work, or under the todo list's panel,
      // it materializes in place.
      .glassEffectTransition(reducedMotion || !hasWork || section == .todo ? .materialize : .matchedGeometry)
      .padding(.vertical, BackgroundWorkMotion.capsuleInset)
      // Touches only: a VoiceOver shape here left the capsule unhittable
      // once a call's captions closed over it.
      .openCodeTapTarget(accessibility: false)
    }
    .buttonStyle(.plain)
    // VoiceOver's frame is the button's whole 44 pt target, not the glass.
    .openCodeAccessibilityTarget()
    .modifier(CapsuleDragsTranscript(bridge: transcript))
    .accessibilityIdentifier("background-activity")
    .accessibilityLabel(summary)
    // Open, the panel replaces it, so it only ever reads collapsed.
    .accessibilityValue("Collapsed")
    .accessibilityHint("Shows running subagents, shells and scripts")
    // Counts changing: the glass resizes as the words change, on one spring
    // that a change arriving mid-flight retargets.
    .animation(Motion.layout.animation(reduceMotion: reducedMotion), value: [agents.count, shells.count, scripts.count])
    .frame(width: room, height: capsule.height, alignment: .leading)
    .position(x: capsule.minX + room / 2, y: capsule.midY)
  }

  private func panelGlass(
    agents: [OpenCodeSession],
    shells: [OpenCodeShell],
    scripts: [BackgroundScript],
    todos: [TodoProgressItem],
    panel: CGRect,
    pill: CGRect,
    maxHeight: CGFloat,
    drag: BackgroundWorkDrag,
    origin: CGPoint
  ) -> some View {
    let (placed, scale) = drag.placed(panel: panel, pill: pill, reduceMotion: reducedMotion)
    let shape = RoundedRectangle(cornerRadius: GlassGeometry.radius(BackgroundWorkMotion.panelRadius, height: placed.height), style: .continuous)
    let isScrollable = (sectionHeight ?? 0) > maxHeight + 0.5
    #if DEBUG
    let _ = (traced.placed = placed.offsetBy(dx: origin.x, dy: origin.y))
    #endif
    let gesture = DragGesture(minimumDistance: 6, coordinateSpace: .global)
      .updating($isGestureActive) { _, active, _ in
        active = true
      }
      .onChanged { value in
        handleDragChanged(value, panel: panel, pill: pill, isScrollable: isScrollable)
      }
      .onEnded { value in
        handleDragEnded(value, panel: panel, pill: pill)
      }
    // The orbs and shell glyphs run from the morph's first frame, both ways:
    // only accessibility waits for the glass to land.
    return rowsView(agents: agents, shells: shells, scripts: scripts, todos: todos, maxHeight: maxHeight, isLive: isDrawn, isScrollable: isScrollable)
      #if DEBUG
      .environment(\.glyphStepTrace, GlassMorphTrace.isEnabled ? "rows" : nil)
      #endif
      .frame(width: panel.width, height: panel.height, alignment: .bottom)
      .scaleEffect(scale, anchor: .topLeading)
      .frame(width: placed.width, height: placed.height, alignment: .topLeading)
      .clipShape(shape)
      .glassEffect(.regular, in: shape)
      .glassEffectID("background-work", in: glassNamespace)
      // With no capsule left to land in, or grown out of the todo pill,
      // the panel's glass comes and goes in place.
      .glassEffectTransition(reducedMotion || section == .todo || !store.hasBackgroundWork || isCovered ? .materialize : .matchedGeometry)
      .contentShape(shape)
      // High priority when not scrolling so a drag that starts on a row
      // never also opens it; simultaneous when scrollable so a scrolled list
      // scrolls to its top before the panel takes over.
      .highPriorityGesture(gesture, including: isScrollable ? .subviews : .all)
      .simultaneousGesture(gesture, including: isScrollable ? .all : .subviews)
      // Accessibility meets the panel once it has landed: a moving element
      // posts its frames every frame, and that work lands on the main
      // thread mid-morph.
      .accessibilityElement(children: .contain)
      .accessibilityAddTraits(settled && section == .work ? .isModal : [])
      .accessibilityAction(.escape) { isPresented = false }
      .accessibilityIdentifier(settled ? "background-work-panel" : "")
      .accessibilityHidden(!settled || isCovered)
      .position(x: placed.midX, y: placed.midY)
  }

  private func handleDragChanged(_ value: DragGesture.Value, panel: CGRect, pill: CGRect, isScrollable: Bool) {
    let wasDragging = dragController.drag.isDragging
    dragController.update(
      translation: value.translation.height,
      velocity: value.velocity.height,
      scrollOffset: scrollOffset,
      isScrollable: isScrollable
    )
    #if DEBUG
    if !wasDragging, dragController.drag.isDragging {
      let startRect = traced.placed != .zero ? traced.placed : traced.panel
      dragTrace.begin("drag", from: startRect, region: traced.pill.union(traced.panel).insetBy(dx: -40, dy: -80))
    }
    #endif
  }

  private func handleDragEnded(_ value: DragGesture.Value, panel: CGRect, pill: CGRect) {
    let (placed, _) = dragController.drag.placed(panel: panel, pill: pill, reduceMotion: reducedMotion)
    finishDrag(velocity: value.velocity.height, remainingDistance: max(40, pill.minY - placed.minY))
  }

  private func finishDrag(velocity: CGFloat, remainingDistance: CGFloat? = nil) {
    dragController.end(velocity: velocity) { releaseVelocity in
      let remaining = remainingDistance ?? max(40, (sectionHeight ?? 180) - dragController.drag.offset)
      #if DEBUG
      let startRect = traced.placed != .zero ? traced.placed : traced.panel
      trace.begin(
        "close", from: startRect, region: traced.pill.union(traced.panel).union(startRect),
        followingGlyphs: true
      )
      #endif
      close(releaseVelocity: releaseVelocity, remainingDistance: remaining)
      isPresented = false
    }
  }

  private func rowsView(
    agents: [OpenCodeSession],
    shells: [OpenCodeShell],
    scripts: [BackgroundScript],
    todos: [TodoProgressItem],
    maxHeight: CGFloat,
    isLive: Bool,
    isScrollable: Bool
  ) -> BackgroundWorkPanel {
    BackgroundWorkPanel(
      agents: agents,
      waitingSessionIDs: store.waitingSessionIDs,
      shells: shells,
      scripts: scripts,
      todos: todos,
      probe: store.shellGlyphProbe,
      maxHeight: maxHeight,
      isLive: isLive,
      isScrollable: isScrollable,
      onScrollOffset: { offset in
        scrollOffset = offset
      },
      onContentHeight: { height in
        measured(height, todo: !todos.isEmpty)
      },
      onOpenSubagent: { id in
        guard !dragController.drag.isDragging else { return }
        isPresented = false
        store.send(.subagentTapped(id))
      },
      onOpenShell: { id in
        guard !dragController.drag.isDragging else { return }
        isPresented = false
        store.send(.shellOutputTapped(id))
      },
      onStopSubagent: { id in
        guard !dragController.drag.isDragging else { return }
        store.send(.stopSubagentTapped(id))
      },
      onStopScript: { id in
        guard !dragController.drag.isDragging else { return }
        store.send(.stopScriptTapped(id))
      },
      stoppingIDs: store.stoppingIDs
    )
  }

  /// The rows' height. Open, a change (work starting or ending) moves the
  /// panel's top on the glass's spring.
  private func measured(_ height: CGFloat, todo: Bool) {
    let current = todo ? todoContentHeight : contentHeight
    guard height != current else { return }
    let apply = { if todo { todoContentHeight = height } else { contentHeight = height } }
    if stage == .panel, todo == (section == .todo) {
      withAnimation(Motion.layout.animation(height > (current ?? 0) ? .enter : .exit, reduceMotion: reducedMotion)) { apply() }
    } else {
      apply()
    }
  }

  /// The capsule's glass becomes the panel's: the stage flips inside one
  /// animation and the container morphs the shape. Mid-close, it turns back.
  private func open() {
    glassSession = store.session?.id
    motion += 1
    let current = motion
    settled = false
    scrollOffset = 0
    dragController.reset()
    withAnimation(BackgroundWorkMotion.morph(opening: true, reduceMotion: reducedMotion), completionCriteria: .logicallyComplete) {
      stage = .panel
    } completion: {
      guard current == motion, isPresented, stage == .panel else { return }
      settled = true
    }
  }

  /// The drawer swaps sessions in place: nothing of the last session's
  /// glass, mid-morph or measured, carries over to the next.
  private func settleClosedImmediately() {
    let wasClosingUnderPanel = stage != .closed && isCovered
    motion += 1
    dragController.reset()
    scrollOffset = 0
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      isPresented = false
      stage = .closed
      settled = false
      capsuleShown = !wasClosingUnderPanel && store.hasBackgroundWork
      capsuleMounted = store.hasBackgroundWork
    }
  }

  private func reset() {
    #if DEBUG
    if GlassMorphTrace.isEnabled, stage != .closed { stageLog.append("reset") }
    #endif
    contentHeight = nil
    todoContentHeight = nil
    settleClosedImmediately()
    retained = Retained()
    glassSession = nil
  }

  /// The rows the work has, or once it has ended, the rows it last had.
  private func rows(_ active: ActiveRows) -> ([OpenCodeSession], [OpenCodeShell], [BackgroundScript]) {
    let (agents, shells, scripts) = active
    guard agents.isEmpty, shells.isEmpty, scripts.isEmpty else {
      retained.agents = agents
      retained.shells = shells
      retained.scripts = scripts
      return (agents, shells, scripts)
    }
    return stage == .closed && !capsuleMounted ? ([], [], []) : (retained.agents, retained.shells, retained.scripts)
  }

  private func todoRows() -> [TodoProgressItem] {
    let items = store.todoProgress
    guard items.isEmpty else {
      retained.todos = items
      return items
    }
    return section == .todo && stage != .closed ? retained.todos : []
  }

  /// The work ended with the capsule at rest: its glass dematerializes in
  /// the container, which leaves once it has.
  private func dismissCapsule() {
    motion += 1
    let current = motion
    withAnimation(Motion.microOut.animation(reduceMotion: reducedMotion), completionCriteria: .removed) {
      capsuleShown = false
    } completion: {
      guard current == motion, !store.hasBackgroundWork else { return }
      capsuleMounted = false
    }
  }

  /// The panel's glass morphs back into the capsule's on the spring it
  /// opened on. Without a capsule to land in, it leaves where it is.
  private func close(releaseVelocity: CGFloat = 0, remainingDistance: CGFloat = 180) {
    guard stage != .closed else { return }
    // Opening a subagent swaps the session before the close begins.
    guard store.session?.id == glassSession else { return reset() }
    dragController.stopReturn()
    settled = false
    motion += 1
    let current = motion
    guard section == .todo ? store.showsTodoProgress : store.hasBackgroundWork else {
      #if DEBUG
      if GlassMorphTrace.isEnabled { stageLog.append("fade") }
      #endif
      // The panel's frame and rows are kept (stage `.capsule`) until its
      // glass has left. Logically complete, not removed: the glyphs keep
      // running in the leaving views, which can hold off their removal.
      withAnimation(Motion.microOut.animation(reduceMotion: reducedMotion), completionCriteria: .logicallyComplete) {
        stage = .capsule
        if section == .work { capsuleShown = false }
      } completion: {
        guard current == motion, !isPresented, stage == .capsule else { return }
        stage = .closed
        dragController.reset()
        if !store.hasBackgroundWork { capsuleMounted = false }
      }
      return
    }
    #if DEBUG
    LabMarks.mark("background_work_close")
    #endif
    let animation = BackgroundWorkMotion.closeAnimation(
      releaseVelocity: releaseVelocity,
      remainingDistance: remainingDistance,
      reduceMotion: reducedMotion
    )
    withAnimation(animation, completionCriteria: .logicallyComplete) {
      stage = .capsule
      if isCovered { capsuleShown = false }
    } completion: {
      guard current == motion, !isPresented, stage == .capsule else { return }
      stage = .closed
      dragController.reset()
      if !isCovered, store.hasBackgroundWork { capsuleShown = true }
    }
  }
}


/// Running subagents and background shells, full width so titles never wrap.
/// The presentation supplies its glass and frame.
struct BackgroundWorkPanel: View {
  let agents: [OpenCodeSession]
  var waitingSessionIDs: Set<String> = []
  let shells: [OpenCodeShell]
  var scripts: [BackgroundScript] = []
  var todos: [TodoProgressItem] = []
  var probe: ShellGlyphProbe? = nil
  let maxHeight: CGFloat
  /// The orbs, shell glyphs and clocks run. The hidden copy measured while
  /// the capsule shows holds still.
  var isLive = true
  var isScrollable = false
  var onScrollOffset: (CGFloat) -> Void = { _ in }
  let onContentHeight: (CGFloat) -> Void
  let onOpenSubagent: (String) -> Void
  let onOpenShell: (String) -> Void
  var onStopSubagent: ((String) -> Void)? = nil
  var onStopScript: ((String) -> Void)? = nil
  /// Scripts and subagents whose Stop is on its way.
  var stoppingIDs: Set<String> = []
  @State private var scrollOffset: CGFloat = 0

  /// A script's glyph: the desktop's `code` icon (`</>`).
  static let scriptSymbol = "chevron.left.forwardslash.chevron.right"

  /// “1 subagent · 1 script · 2 shells”, as the capsule reads.
  static func summary(agents: Int, shells: Int, scripts: Int = 0) -> String {
    [
      agents == 0 ? nil : (agents == 1 ? "1 subagent" : "\(agents) subagents"),
      scripts == 0 ? nil : (scripts == 1 ? "1 script" : "\(scripts) scripts"),
      shells == 0 ? nil : (shells == 1 ? "1 shell" : "\(shells) shells"),
    ].compactMap { $0 }.joined(separator: " · ")
  }

  /// Before the first measurement: rows, headers, and padding.
  static func estimatedHeight(
    agents: [OpenCodeSession], shells: [OpenCodeShell], scripts: [BackgroundScript] = [], todos: [TodoProgressItem] = []
  ) -> CGFloat {
    CGFloat(agents.count + shells.count + scripts.count) * 48
      + (agents.isEmpty ? 0 : 30) + (shells.isEmpty ? 0 : 30) + (scripts.isEmpty ? 0 : 30) + 20
      + (todos.isEmpty ? 0 : 30 + TodoProgressSection.estimatedHeight(todos))
  }

  var body: some View {
    if !isLive && !isScrollable {
      rows
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
    } else {
      ScrollView {
        rows
          .offset(y: scrollOffset < 0 ? scrollOffset : 0)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
      }
      .scrollDisabled(!isScrollable)
      .scrollBounceBehavior(.basedOnSize)
      .onScrollGeometryChange(for: CGFloat.self) {
        $0.contentOffset.y + $0.contentInsets.top
      } action: { _, offset in
        scrollOffset = offset
        if isLive { onScrollOffset(offset) }
      }
    }
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !agents.isEmpty {
        sectionHeader("Subagents")
        ForEach(agents) { agent in
          BackgroundWorkRow(
            title: agent.title,
            identifier: "background-subagent-\(agent.id)",
            accessibilityHint: "Opens the subagent’s session",
            onTap: { onOpenSubagent(agent.id) },
            stopLabel: "Stop Subagent",
            stopIdentifier: "background-subagent-stop-\(agent.id)",
            isStopping: stoppingIDs.contains(agent.id),
            onStop: onStopSubagent.map { stop in { stop(agent.id) } }
          ) {
            AgentActivityGlyph(source: .subagent(SubagentActivity(
              sessionID: agent.id, phase: .running, needsInput: waitingSessionIDs.contains(agent.id)
            )), isPaused: !isLive)
          }
        }
      }
      if !agents.isEmpty && !scripts.isEmpty {
        Divider().padding(.horizontal, 20).padding(.vertical, 6)
      }
      if !scripts.isEmpty {
        sectionHeader("Scripts")
        // A script has nowhere to open; its row only stops it.
        ForEach(scripts) { script in
          BackgroundWorkRow(
            title: script.title,
            identifier: "background-script-\(script.id)",
            isCommand: true,
            truncatesTail: true,
            startedAt: script.startedAt,
            isLive: isLive,
            accessibilityHint: "",
            onTap: nil,
            stopLabel: "Stop Script",
            stopIdentifier: "background-script-stop-\(script.id)",
            isStopping: stoppingIDs.contains(script.id),
            onStop: onStopScript.map { stop in { stop(script.id) } }
          ) {
            Image(systemName: Self.scriptSymbol)
          }
        }
      }
      if !shells.isEmpty && !(agents.isEmpty && scripts.isEmpty) {
        Divider().padding(.horizontal, 20).padding(.vertical, 6)
      }
      if !shells.isEmpty {
        sectionHeader("Shells")
        ForEach(shells) { shell in
          BackgroundWorkRow(
            title: shell.title,
            identifier: "background-shell-\(shell.id)",
            isCommand: true,
            startedAt: shell.startedAt,
            isLive: isLive,
            accessibilityHint: "Shows the shell’s output",
            onTap: { onOpenShell(shell.id) }
          ) {
            ShellGlyph(shellIDs: [shell.id], probe: probe, isPaused: !isLive)
          }
        }
      }
      if !todos.isEmpty && !(agents.isEmpty && scripts.isEmpty && shells.isEmpty) {
        Divider().padding(.horizontal, 20).padding(.vertical, 6)
      }
      if !todos.isEmpty {
        sectionHeader(TodoProgressSection.title(todos))
        TodoProgressSection(items: todos)
      }
    }
    .padding(.vertical, 10)
  }

  private func sectionHeader(_ title: String) -> some View {
    Text(title)
      .font(.footnote.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 20)
      .padding(.top, 6)
      .padding(.bottom, 2)
      .accessibilityAddTraits(.isHeader)
  }
}

struct BackgroundWorkRow<Leading: View>: View {
  let title: String
  /// The row's own identifier, on its open button (or its content).
  let identifier: String
  var isCommand = false
  /// A script's first line reads from its start; a command keeps both ends.
  var truncatesTail = false
  var startedAt: Date? = nil
  var isLive = true
  var isDimmed = false
  var isStruck = false
  var accessibilityValue = ""
  let accessibilityHint: String
  /// Nil: the row has nowhere to open.
  let onTap: (() -> Void)?
  /// “Stop Script”: VoiceOver adds the row's title.
  var stopLabel = ""
  var stopIdentifier = ""
  var isStopping = false
  /// A separate button at the row's end, so a tap on it never opens the row.
  var onStop: (() -> Void)? = nil
  @ViewBuilder let leading: Leading

  var body: some View {
    HStack(spacing: 0) {
      if let onTap {
        Button(action: onTap) { content }
          .buttonStyle(BackgroundWorkRowStyle(trailingInset: onStop == nil ? 8 : -Self.stopWidth + 8))
          .accessibilityLabel(title)
          .accessibilityHint(accessibilityHint)
          .modifier(StopAction(onStop: isStopping ? nil : onStop))
          .accessibilityIdentifier(identifier)
      } else {
        content
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(title)
          .accessibilityValue(accessibilityValue)
          .modifier(StopAction(onStop: isStopping ? nil : onStop))
          .accessibilityIdentifier(identifier)
      }
      if let onStop {
        Button(action: onStop) {
          Group {
            if isStopping {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "stop.circle")
                .font(.body)
                .foregroundStyle(.secondary)
            }
          }
          .openCodeTapTarget()
        }
        .buttonStyle(.plain)
        .disabled(isStopping)
        .padding(.trailing, 8)
        .accessibilityLabel("\(stopLabel), \(title)")
        .accessibilityValue(isStopping ? "Stopping…" : "")
        .accessibilityIdentifier(stopIdentifier)
      }
    }
  }

  /// The Stop button and its trailing margin.
  static var stopWidth: CGFloat { 44 + 8 }

  private var content: some View {
    HStack(spacing: 12) {
      leading
        .font(.subheadline)
        // A concrete color: the glyph's Canvas can't resolve hierarchical styles.
        .foregroundStyle(Color.secondary)
        .frame(width: 20)
        .accessibilityHidden(true)
      Text(title)
        .font(isCommand ? TranscriptMetrics.codeFont : .body)
        .foregroundStyle(isDimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.foreground))
        .strikethrough(isStruck)
        .lineLimit(1)
        .truncationMode(isCommand && !truncatesTail ? .middle : .tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let startedAt {
        ShellElapsedTime(since: startedAt, isPaused: !isLive)
          .font(.subheadline.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      if onTap != nil {
        Image(systemName: "chevron.right")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
    }
    .padding(.leading, 20)
    .padding(.trailing, onStop == nil ? 20 : 4)
    .frame(minHeight: 48)
    .contentShape(.rect)
  }
}

/// A pressed row lifts a soft highlight inset from the panel's edges.
/// `trailingInset`: negative reaches under the row's Stop to the same inset.
private struct BackgroundWorkRowStyle: ButtonStyle {
  var trailingInset: CGFloat = 8

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
          .padding(.leading, 8)
          .padding(.trailing, trailingInset)
      }
  }
}

/// VoiceOver's Stop on a row, beside its own button.
private struct StopAction: ViewModifier {
  let onStop: (() -> Void)?

  func body(content: Content) -> some View {
    if let onStop {
      content.accessibilityAction(named: "Stop", onStop)
    } else {
      content
    }
  }
}

/// Reports whether UIKit draws this spot with no screen over it, as the
/// transcript's `TranscriptTimelineGate` does for its cells: false once the
/// page stack hides a covered page at rest, Catch Up fades the live card
/// out, or Settings covers Home (`ScreenCoveredTrait`). True again the moment
/// it's uncovered, so a back swipe sees it moving.
struct DrawnProbe: UIViewRepresentable {
  let onChange: (Bool) -> Void

  func makeUIView(context: Context) -> ProbeView {
    let view = ProbeView()
    view.onChange = onChange
    return view
  }

  func updateUIView(_ view: ProbeView, context: Context) {
    view.onChange = onChange
  }

  final class ProbeView: UIView {
    nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
    var onChange: ((Bool) -> Void)?
    private(set) var isDrawn: Bool?
    private lazy var visibility = ViewVisibilityObserver { [weak self] in self?.report() }

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      isAccessibilityElement = false
      registerForTraitChanges([ScreenCoveredTrait.self]) { (self: Self, _) in self.report() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      moved()
    }

    override func didMoveToSuperview() {
      super.didMoveToSuperview()
      moved()
    }

    /// Watches its new ancestors, and reports where it landed: never inside
    /// SwiftUI's update, on the main actor's next turn.
    private func moved() {
      visibility.observe(self)
      Task { @MainActor [weak self] in self?.report() }
    }

    private func report() {
      let drawn = ViewVisibilityObserver.isShown(self) && !traitCollection.isScreenCovered
      guard drawn != isDrawn else { return }
      isDrawn = drawn
      onChange?(drawn)
    }
  }
}

/// Running time as a clock (`0:42`, `12:03`, `1:02:03`), ticking each second.
struct ShellElapsedTime: View {
  let since: Date
  var until: Date? = nil
  /// Hidden or moving: shows the time once instead of ticking.
  var isPaused = false

  var body: some View {
    if let until {
      label(at: until)
    } else if isPaused {
      label(at: .now)
    } else {
      TimelineView(.periodic(from: since, by: 1)) { context in
        label(at: context.date)
      }
    }
  }

  private func label(at date: Date) -> some View {
    let seconds = max(0, Int(date.timeIntervalSince(since)))
    let duration = Duration.seconds(seconds)
    return Text(duration.formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond)))
      .accessibilityLabel(duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))
  }
}
