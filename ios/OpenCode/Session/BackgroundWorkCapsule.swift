import SwiftUI

/// What a background-work capsule counts: running work, or the todo list's
/// progress. Each opens its own section of the same panel.
enum BackgroundWorkCapsuleContent: Equatable {
  case work(agents: Int, shells: Int, scripts: Int)
  case todo(settled: Int, total: Int)

  static func todoProgress(_ items: [TodoProgressItem]) -> Self {
    .todo(settled: items.filter(\.isSettled).count, total: items.count)
  }
}

/// A background-work capsule's place in the composer pill row: its size,
/// invisible. The capsule itself is drawn, and tapped, in the presentation's
/// glass container above, where its glass can morph into the panel's.
struct BackgroundWorkCapsuleSpace: View {
  let content: BackgroundWorkCapsuleContent

  init(content: BackgroundWorkCapsuleContent) {
    self.content = content
  }

  init(agents: Int, shells: Int, scripts: Int = 0) {
    content = .work(agents: agents, shells: shells, scripts: scripts)
  }

  var body: some View {
    BackgroundWorkCapsuleLabel(content: content) { Color.clear.frame(height: 18) }
      .environment(\.isRollingNumberSizingOnly, true)
      .padding(.vertical, BackgroundWorkMotion.capsuleInset)
      .hidden()
      .accessibilityHidden(true)
  }
}

/// The capsule's glyph and counts, laid out like a composer pill's.
struct BackgroundWorkCapsuleLabel<Leading: View>: View {
  let content: BackgroundWorkCapsuleContent
  @ViewBuilder let leading: Leading

  init(content: BackgroundWorkCapsuleContent, @ViewBuilder leading: () -> Leading) {
    self.content = content
    self.leading = leading()
  }

  init(agents: Int, shells: Int, scripts: Int = 0, @ViewBuilder leading: () -> Leading) {
    self.init(content: .work(agents: agents, shells: shells, scripts: scripts), leading: leading)
  }

  var body: some View {
    HStack(spacing: ComposerTunables.pillGlyphGap.value) {
      leading
        .font(.subheadline)
        .frame(width: Self.glyphWidth(content))
        .accessibilityHidden(true)
      counts
    }
    // The glyph's ink as far from the glass's leading edge as from its top
    // and bottom, concentric with the capsule's end (OC-477).
    .padding(.leading, Self.glyphLeading(content))
    .padding(.trailing, ComposerTunables.pillTrailing.value)
    .frame(minHeight: 34)
  }

  @ViewBuilder private var counts: some View {
    switch content {
    case let .work(agents, shells, scripts):
      BackgroundWorkCounts(agents: agents, shells: shells, scripts: scripts)
        .offset(y: BackgroundWorkTunables.countNudge.value)
    case let .todo(settled, total):
      RollingNumber(
        text: "\(settled)/\(total)",
        font: .textStyle(.subheadline, weight: .medium, monospacedDigits: true)
      )
    }
  }

  /// One 18 pt disc, or the orb and the shell disc side by side.
  static func glyphWidth(agents: Int, shells: Int) -> CGFloat {
    agents > 0 && shells > 0 ? 36 + BackgroundWorkTunables.pairGap.value : 18
  }

  static func glyphWidth(_ content: BackgroundWorkCapsuleContent) -> CGFloat {
    switch content {
    case let .work(agents, shells, _): glyphWidth(agents: agents, shells: shells)
    case .todo: 18
    }
  }

  static func glyphLeading(_ content: BackgroundWorkCapsuleContent) -> CGFloat {
    switch content {
    case .work: BackgroundWorkTunables.glyphLeading.value
    case .todo: ComposerTunables.pillGlyphLeading.value
    }
  }
}

/// “1 subagent · 2 shells”, animated where it stands as the counts change:
/// digits roll, a plural’s “s”, a group, or the dot between groups opens or
/// closes its own width on the glass’s spring while it fades and blurs, and
/// the rest slides over with the glass. Nothing is inserted or removed, so
/// nothing appears ahead of the words around it or slides across another.
/// Under Reduce Motion the words cross-fade. Never compressed.
struct BackgroundWorkCounts: View {
  let agents: Int
  let shells: Int
  let scripts: Int
  /// What a group last counted, shown while it closes.
  @State private var lastAgents: Int
  @State private var lastShells: Int
  @State private var lastScripts: Int
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  init(agents: Int, shells: Int, scripts: Int = 0) {
    self.agents = agents
    self.shells = shells
    self.scripts = scripts
    _lastAgents = State(initialValue: max(1, agents))
    _lastShells = State(initialValue: max(1, shells))
    _lastScripts = State(initialValue: max(1, scripts))
  }

  var body: some View {
    Group {
      if reducedMotion {
        Text(BackgroundWorkPanel.summary(agents: agents, shells: shells, scripts: scripts))
          .contentTransition(.opacity)
      } else {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          group(agents > 0 ? agents : lastAgents, "subagent").opens(agents > 0)
          Text(verbatim: " · ").opens(agents > 0 && scripts > 0)
          group(scripts > 0 ? scripts : lastScripts, "script").opens(scripts > 0)
          Text(verbatim: " · ").opens(shells > 0 && (agents > 0 || scripts > 0))
          group(shells > 0 ? shells : lastShells, "shell").opens(shells > 0)
        }
      }
    }
    // Tabular digits: a rolling count keeps its width, so its noun holds still.
    .font(.subheadline.weight(.medium).monospacedDigit())
    .lineLimit(1)
    .fixedSize()
    .onChange(of: agents) { _, count in if count > 0 { lastAgents = count } }
    .onChange(of: shells) { _, count in if count > 0 { lastShells = count } }
    .onChange(of: scripts) { _, count in if count > 0 { lastScripts = count } }
  }

  private func group(_ count: Int, _ noun: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      RollingNumber(
        count,
        font: .textStyle(.subheadline, weight: .medium, monospacedDigits: true)
      )
      Text(verbatim: " " + noun)
      Text(verbatim: "s").opens(count != 1)
    }
    // Moves as one, its digit included: a view whose content transitions
    // otherwise draws at its new place at once.
    .geometryGroup()
  }
}

/// Opens to its own width or closes to none, clipped to it, fading and
/// blurring as it goes: quickly out, so what the clip crosses is already
/// faint, and in a little behind the opening.
private struct Opening: ViewModifier {
  let isOpen: Bool

  func body(content: Content) -> some View {
    content
      .fixedSize()
      .animation(Motion.swap.animation(isOpen ? .enter : .exit, reduceMotion: false)) {
        $0.blur(radius: isOpen ? 0 : 3).opacity(isOpen ? 1 : 0)
      }
      .frame(width: isOpen ? nil : 0, alignment: .leading)
      // Only the width clips, never the line's blur or descenders, and on
      // the move its edge is soft; at rest, open, nothing fades.
      .mask(alignment: .leading) {
        HStack(spacing: 0) {
          Rectangle()
          LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: isOpen ? 0 : 12)
        }
        .padding(.vertical, -10)
      }
      .accessibilityHidden(!isOpen)
  }
}

extension View {
  fileprivate func opens(_ isOpen: Bool) -> some View {
    modifier(Opening(isOpen: isOpen))
  }
}

/// The capsule's glyph: one orb for its subagents (the most telling one's
/// state, their hues spread round its dots, their turns fused), the shell
/// glyph driven by its shells' combined output, or both side by side. Both are the
/// same disc, placed alike (Kit, Oct 19: "so they're both circles"). Scripts
/// alone show the plain busy orb, as the desktop's chip does; their rows keep `</>`.
struct BackgroundWorkGlyph: View {
  let agents: [OpenCodeSession]
  let shells: [OpenCodeShell]
  var hasScripts = false
  let waiting: Set<String>
  let probe: ShellGlyphProbe?
  /// The session isn't drawn (`DrawnProbe`): both hold still and the shell probe stops.
  var isPaused = false

  var body: some View {
    // Swapped in place as subagents come and go, like the words beside it.
    HStack(spacing: BackgroundWorkTunables.pairGap.value) {
      if !agents.isEmpty {
        AgentActivityGlyph(source: .summary(agents: agents, shells: [], waiting: waiting), isPaused: isPaused)
          .motionSwapTransition()
      } else if shells.isEmpty, hasScripts {
        AgentActivityGlyph(source: .running, isPaused: isPaused)
          .motionSwapTransition()
      }
      if !shells.isEmpty {
        ShellGlyph(
          shellIDs: shells.map(\.id), key: "capsule|" + shells.map(\.id).joined(separator: ","),
          probe: probe, isPaused: isPaused
        )
        .motionSwapTransition()
      }
    }
    // The disc's dot field sits a little high in its frame: dropped, it is
    // concentric with the capsule's end (OC-477).
    .offset(y: BackgroundWorkTunables.orbGlyphNudgeY.value)
  }

}
