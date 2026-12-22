import ComposableArchitecture
import SwiftUI

struct DictationLiveWords: ViewModifier {
  let store: StoreOf<SessionFeature>
  let reducedMotion: Bool

  func body(content: Content) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      DictationWordsView(words: store.dictation.liveWords, press: store.dictation.press, reducedMotion: reducedMotion)
        .zIndex(1)
      content
    }
  }
}

private struct DictationWordsView: View {
  let words: String
  let press: Int
  let reducedMotion: Bool

  @State private var drawn = ""
  @State private var revealed: Double = 0
  @State private var textHeight: CGFloat = 0
  @ScaledMetric(relativeTo: .body) private var maxTextHeight: CGFloat = 132

  private static let topGap: CGFloat = 12
  private static let bottomGap: CGFloat = 4
  private static let sideGap: CGFloat = 10

  private var isShown: Bool { !words.isEmpty }
  private var shownTextHeight: CGFloat { min(textHeight, maxTextHeight) }
  private var overflow: CGFloat { max(0, textHeight - maxTextHeight) }
  private var height: CGFloat { isShown && textHeight > 0 ? shownTextHeight + Self.topGap + Self.bottomGap : 0 }

  var body: some View {
    Color.clear
      .frame(height: height)
      .frame(maxWidth: .infinity)
      .overlay(alignment: .topLeading) { text }
      .clipped()
      .animation(Motion.layout.animation(reduceMotion: reducedMotion), value: height)
      .animation(Motion.layout.animation(reduceMotion: reducedMotion), value: overflow)
      .contentShape(.rect)
      .allowsHitTesting(isShown)
      .onTapGesture {}
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(words)
      .accessibilityIdentifier("dictation-live-words")
      .accessibilityHidden(!isShown)
      .onChange(of: press) { _, _ in
        drawn = ""
        revealed = 0
      }
      .onChange(of: words, initial: true) { _, words in
        guard !words.isEmpty else { return }
        drawn = words
        withAnimation(Motion.dim.animation(reduceMotion: reducedMotion)) {
          revealed = Double(words.unicodeScalars.count) + DictationWordsRenderer.feather
        }
      }
  }

  private var text: some View {
    Text(drawn)
      .font(ComposerTunables.textStyle.value.font)
      .foregroundStyle(.primary)
      .textRenderer(DictationWordsRenderer(revealed: revealed))
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
      .offset(y: -overflow)
      .mask(alignment: .top) {
        LinearGradient(
          stops: [
            .init(color: .black.opacity(overflow > 0 ? 0 : 1), location: 0),
            .init(color: .black, location: 0.2),
          ],
          startPoint: .top,
          endPoint: .bottom
        )
        .frame(height: max(shownTextHeight, 1))
      }
      .padding(.horizontal, Self.sideGap)
      .padding(.top, Self.topGap)
      .opacity(isShown ? 1 : 0)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .animation(Motion.swap.animation(isShown ? .enter : .exit, reduceMotion: reducedMotion), value: isShown)
  }
}

nonisolated struct DictationWordsRenderer: TextRenderer {
  static let feather: Double = 6

  var revealed: Double

  var animatableData: Double {
    get { revealed }
    set { revealed = newValue }
  }

  static func opacity(index: Int, revealed: Double) -> Double {
    min(1, max(0, (revealed - Double(index)) / feather))
  }

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    var index = 0
    for line in layout {
      for run in line {
        if Self.opacity(index: index + run.count, revealed: revealed) >= 1 {
          context.draw(run)
          index += run.count
          continue
        }
        for slice in run {
          let opacity = Self.opacity(index: index, revealed: revealed)
          index += 1
          guard opacity > 0 else { continue }
          var glyph = context
          glyph.opacity = opacity
          glyph.draw(slice)
        }
      }
    }
  }
}
