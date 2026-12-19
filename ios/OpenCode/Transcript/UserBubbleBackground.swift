import SwiftUI

/// Every user bubble's fill: an agent's reveal (`AgentMessageReveal`) lights
/// it on arrival.
struct UserBubbleBackground: ViewModifier {
  var isPending: Bool
  var reveal = AgentMessageReveal.Frame.rest
  var corners = UserSurfaceCorners.round
  var isAside = false
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  private var fill: Color { isAside ? ThemePalette.asideBubble : ThemePalette.userBubble }

  func body(content: Content) -> some View {
    let shape = corners.shape(radius: TranscriptMetrics.bubbleCornerRadius)
    // Matches `TranscriptUserBubble`, pending dimming included.
    content.background {
      if reveal == .rest {
        shape.fill(fill.opacity(isPending ? 0.55 : 1))
          // Only the shape: a run's corners tighten or round on their own,
          // even while the list morphs the row around them.
          .animation(PromotionMotion.animation(reduceMotion: reducedMotion), value: corners)
          .animation(Motion.swap.animation(reduceMotion: reducedMotion), value: isAside)
      } else {
        // One layer, so the body's fade-in doesn't let the fill show through the light.
        ZStack {
          shape.fill(fill.opacity(isPending ? 0.55 : 1))
          AgentMessageRevealLight(light: reveal.light, corners: corners)
        }
        .compositingGroup()
        .opacity(reveal.body)
      }
    }
  }
}
