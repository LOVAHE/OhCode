import ComposableArchitecture
import SwiftUI
import UIKit

enum SendOption: Hashable {
  case steer, queue, addToList, sendAll

  var title: String {
    switch self {
    case .steer: "Steer"
    case .queue: "Queue"
    case .addToList: "Add to List"
    case .sendAll: "Send All"
    }
  }

  var systemImage: String {
    switch self {
    case .steer: OpenCodeDelivery.steer.symbolName
    case .queue: OpenCodeDelivery.queue.symbolName
    case .addToList: "list.bullet"
    case .sendAll: "paperplane"
    }
  }
}

nonisolated struct SendMenuLayout: Equatable {
  static let width: CGFloat = 270
  static let rowHeight: CGFloat = 64
  static let minimumRowHeight: CGFloat = 36
  static let padding: CGFloat = 8
  static let cornerRadius: CGFloat = 32
  static let margin: CGFloat = 12
  static let overshoot: CGFloat = 40

  var button: CGRect
  var glyphOffset: CGFloat = 0
  var rows: Int

  var center: CGPoint { CGPoint(x: button.midX + glyphOffset, y: button.midY) }

  private var foot: CGFloat { center.y - 34 }

  var rowHeight: CGFloat {
    let room = (foot - Self.margin - Self.padding * 2) / CGFloat(max(rows, 1))
    return min(Self.rowHeight, max(room, Self.minimumRowHeight))
  }

  var panel: CGRect {
    let trailing = center.x + 28
    let width = min(Self.width, max(trailing - Self.margin, 0))
    let height = rowHeight * CGFloat(rows) + Self.padding * 2
    return CGRect(x: trailing - width, y: foot - height, width: width, height: height)
  }

  func row(at point: CGPoint) -> Int? {
    let list = panel
    guard rows > 0, point.x >= list.minX - Self.overshoot,
          point.y >= list.minY - Self.overshoot, point.y <= center.y - 20 else { return nil }
    return min(max(Int((point.y - list.minY - Self.padding) / rowHeight), 0), rows - 1)
  }
}

@MainActor @Observable
final class SendMenu {
  nonisolated deinit {}

  private static let slideDistance: CGFloat = 20

  private(set) var isPressed = false
  private(set) var isOpen = false
  private(set) var options: [SendOption] = []
  private(set) var highlighted: SendOption?
  private var glyphOffset: CGFloat = 0
  var button: CGRect = .zero

  @ObservationIgnored @Dependency(\.haptics) private var haptics
  @ObservationIgnored private var onChoose: ((SendOption) -> Void)?
  @ObservationIgnored private var isQuiet = false

  var layout: SendMenuLayout {
    SendMenuLayout(button: button, glyphOffset: glyphOffset, rows: options.count)
  }

  func touch() {
    isPressed = true
    haptics.prepare(.press)
  }

  func lift() {
    if isPressed { isPressed = false }
    if highlighted != nil { highlighted = nil }
  }

  func open(_ options: [SendOption], bySliding: Bool, glyphOffset: CGFloat, onChoose: @escaping (SendOption) -> Void) {
    guard !isOpen, !options.isEmpty else { return }
    self.options = options
    self.glyphOffset = glyphOffset
    self.onChoose = onChoose
    highlighted = nil
    isQuiet = bySliding
    haptics.play(.press)
    isPressed = false
    withAnimation(Motion.microIn.animation(reduceMotion: MotionReduce.isEnabled)) { isOpen = true }
  }

  func slide(to point: CGPoint, from start: CGPoint) {
    guard isOpen else { return }
    let hasLeft = hypot(point.x - start.x, point.y - start.y) > Self.slideDistance
    let reached = hasLeft ? layout.row(at: point).map { options[$0] } : nil
    guard reached != highlighted else { return }
    highlighted = reached
    guard reached != nil else { return }
    if !isQuiet { haptics.play(.selection) }
    isQuiet = false
  }

  func release(at point: CGPoint, from start: CGPoint) {
    slide(to: point, from: start)
    if let highlighted { choose(highlighted) }
  }

  func choose(_ option: SendOption) {
    guard isOpen else { return }
    let action = onChoose
    close()
    action?(option)
  }

  func close() {
    guard isOpen else { return }
    onChoose = nil
    withAnimation(Motion.microOut.animation(reduceMotion: MotionReduce.isEnabled)) { isOpen = false }
  }
}

struct SendButton<Label: View>: View {
  let menu: SendMenu
  let options: [SendOption]
  var glyphOffset: CGFloat = 0
  let onSend: () -> Void
  let onChoose: (SendOption) -> Void
  @ViewBuilder let label: Label

  private static var holdDuration: TimeInterval { 0.25 }
  private static var slop: CGFloat { 24 }
  private static var slideDistance: CGFloat { 12 }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled
  @State private var hold: Task<Void, Never>?
  @State private var start: CGPoint?

  var body: some View {
    let isPressed = menu.isPressed
    Button {} label: {
      label
        .animation(isPressed ? nil : Motion.press.animation(reduceMotion: reduceMotion)) {
          $0.opacity(isPressed ? 0.3 : 1)
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
        .gesture(SendPressGesture(isEnabled: isEnabled, onBegan: began, onMoved: moved, onEnded: ended, onCancelled: endTouch))
    }
    .buttonStyle(ClaimsTouch())
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(AttachmentMenuAnchors.space))
    } action: {
      menu.button = $0
    }
    .onDisappear {
      endTouch()
      menu.close()
      menu.button = .zero
    }
    .excludedFromDrawerPan(isEnabled: isEnabled)
    .accessibilityElement()
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { onSend() }
    .accessibilityActions {
      ForEach(options, id: \.self) { option in
        Button(option.title) { onChoose(option) }
      }
    }
  }

  private func began(at point: CGPoint, elapsed: TimeInterval) {
    start = position(point)
    menu.touch()
    hold = Task { @MainActor in
      // motion-allow: sleep-visual-timer -- the press-and-hold threshold before the menu opens under the finger
      try? await Task.sleep(for: .seconds(max(Self.holdDuration - elapsed, 0)), tolerance: .zero)
      guard !Task.isCancelled else { return }
      openMenu(bySliding: false)
    }
  }

  private func moved(to point: CGPoint) {
    guard let start else { return }
    let location = position(point)
    if menu.isOpen {
      menu.slide(to: location, from: start)
    } else if hold != nil, slidesUp(CGSize(width: location.x - start.x, height: location.y - start.y)) {
      openMenu(bySliding: true)
      menu.slide(to: location, from: start)
    } else if !reaches(location) {
      cancelHold()
      menu.lift()
    }
  }

  private func ended(at point: CGPoint) {
    guard let start else { return }
    let location = position(point)
    let isTap = hold != nil && reaches(location)
    if menu.isOpen { menu.release(at: location, from: start) }
    endTouch()
    if isTap { onSend() }
  }

  private func position(_ point: CGPoint) -> CGPoint {
    CGPoint(x: menu.button.minX + point.x, y: menu.button.minY + point.y)
  }

  private func slidesUp(_ translation: CGSize) -> Bool {
    -translation.height > Self.slideDistance && -translation.height > abs(translation.width)
  }

  private func reaches(_ point: CGPoint) -> Bool {
    menu.button.insetBy(dx: -Self.slop, dy: -Self.slop).contains(point)
  }

  private func openMenu(bySliding: Bool) {
    cancelHold()
    menu.open(options, bySliding: bySliding, glyphOffset: glyphOffset, onChoose: onChoose)
  }

  private func cancelHold() {
    hold?.cancel()
    hold = nil
  }

  private func endTouch() {
    cancelHold()
    start = nil
    menu.lift()
  }
}

private struct SendPressGesture: UIGestureRecognizerRepresentable {
  let isEnabled: Bool
  let onBegan: (CGPoint, TimeInterval) -> Void
  let onMoved: (CGPoint) -> Void
  let onEnded: (CGPoint) -> Void
  let onCancelled: () -> Void

  func makeUIGestureRecognizer(context: Context) -> MicPressRecognizer {
    let recognizer = MicPressRecognizer(target: nil, action: nil)
    recognizer.isEnabled = isEnabled
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: MicPressRecognizer, context: Context) {
    if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
  }

  func handleUIGestureRecognizerAction(_ recognizer: MicPressRecognizer, context: Context) {
    let point = context.converter.localLocation
    switch recognizer.state {
    case .began: onBegan(point, ProcessInfo.processInfo.systemUptime - recognizer.touchDownTime)
    case .changed: onMoved(point)
    case .ended: onEnded(point)
    case .cancelled, .failed: onCancelled()
    default: break
    }
  }
}

struct SendMenuOverlay: View {
  let menu: SendMenu
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { proxy in
      let origin = proxy.frame(in: .named(AttachmentMenuAnchors.space)).origin
      ZStack(alignment: .topLeading) {
        if menu.isOpen {
          let layout = menu.layout
          Color.clear
            .contentShape(.rect)
            .onTapGesture { menu.close() }
            .excludedFromDrawerPan()
            .accessibilityHidden(true)
          list(layout)
            .padding(.leading, max(layout.panel.minX - origin.x, 0))
            .padding(.top, max(layout.panel.minY - origin.y, 0))
            .transition(
              reduceMotion ? AnyTransition.opacity : .scale(scale: 0.5, anchor: .bottomTrailing).combined(with: .opacity)
            )
        }
      }
    }
    .ignoresSafeArea()
    .allowsHitTesting(menu.isOpen)
  }

  private func list(_ layout: SendMenuLayout) -> some View {
    let shape = RoundedRectangle(cornerRadius: SendMenuLayout.cornerRadius, style: .continuous)
    return ZStack(alignment: .topLeading) {
      if let index = menu.options.firstIndex(where: { $0 == menu.highlighted }) {
        SendMenuRowStyle.shape
          .fill(ThemePalette.sendButtonBackground)
          .frame(height: layout.rowHeight)
          .offset(y: layout.rowHeight * CGFloat(index))
      }
      VStack(spacing: 0) {
        ForEach(menu.options, id: \.self) { option in
          Button { menu.choose(option) } label: {
            row(option, height: layout.rowHeight)
          }
          .buttonStyle(SendMenuRowStyle())
        }
      }
    }
    .animation(Motion.press.animation(reduceMotion: reduceMotion), value: menu.highlighted)
    .padding(SendMenuLayout.padding)
    .frame(width: layout.panel.width, height: layout.panel.height)
    .background(Color(.secondarySystemGroupedBackground), in: shape)
    .overlay { shape.strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5) }
    .shadow(color: .black.opacity(0.18), radius: 28, y: 10)
    .accessibilityElement(children: .contain)
    .accessibilityAction(.escape) { menu.close() }
  }

  private func row(_ option: SendOption, height: CGFloat) -> some View {
    HStack(spacing: 14) {
      Image(systemName: option.systemImage)
        .font(.title2.weight(.medium))
        .frame(width: 36)
        .accessibilityHidden(true)
      Text(option.title)
        .font(.title2.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
      Spacer(minLength: 0)
    }
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .foregroundStyle(menu.highlighted == option ? ThemePalette.sendButtonForeground : Color.primary)
    .padding(.horizontal, 16)
    .frame(maxWidth: .infinity)
    .frame(height: height)
    .contentShape(.rect)
  }
}

private struct SendMenuRowStyle: ButtonStyle {
  static let shape = RoundedRectangle(cornerRadius: SendMenuLayout.cornerRadius - SendMenuLayout.padding, style: .continuous)

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(Color(.tertiarySystemFill).opacity(configuration.isPressed ? 1 : 0), in: Self.shape)
  }
}
