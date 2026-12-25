import ComposableArchitecture
import SwiftUI
import UIKit

enum SendOption: Hashable {
  case steer, queue, sendNow, addToList, sendAll

  var title: String {
    switch self {
    case .steer: "Steer"
    case .queue: "Queue"
    case .sendNow: "Send Now"
    case .addToList: "Add to List"
    case .sendAll: "Send All"
    }
  }

  var systemImage: String {
    switch self {
    case .steer: OpenCodeDelivery.steer.symbolName
    case .queue: OpenCodeDelivery.queue.symbolName
    case .sendNow: "arrow.up"
    case .addToList: "list.bullet"
    case .sendAll: "paperplane"
    }
  }
}

nonisolated enum SendMenuTiming {
  static let armDelay = 0.4
  static let openDelay = 0.43
  static let refill = 0.23
  static let swell = 0.2
  static let travel = 0.33
  static let growth = 0.3
  static let growthDelay = 0.05
  static let crossfade = 0.25
  static let labelDelay = 0.15
  static let close = 0.22
}

nonisolated struct SendMenuLayout: Equatable {
  static let pillWidth: CGFloat = 54
  static let rowSpacing: CGFloat = 57
  static let minimumRowSpacing: CGFloat = 24
  static let labelGap: CGFloat = 23
  static let margin: CGFloat = 16
  static let reach: CGFloat = 160
  static let bubbleInset = CGSize(width: 16, height: 10)
  static let bubbleLines = 3

  var button: CGRect
  var glyphOffset: CGFloat = 0
  var rows: Int
  var bubble: CGSize = .zero

  var center: CGPoint { CGPoint(x: button.midX + glyphOffset, y: button.midY) }

  var bubbleFrame: CGRect {
    let trailing = center.x - Self.pillWidth / 2 - Self.labelGap
    return CGRect(origin: CGPoint(x: trailing - bubble.width, y: center.y + 6 - bubble.height), size: bubble)
  }

  private var foot: CGFloat {
    bubble == .zero ? center.y - 40 : min(center.y - 40, bubbleFrame.minY - 5)
  }

  var spacing: CGFloat {
    guard rows > 1 else { return Self.rowSpacing }
    let room = (foot - Self.pillWidth - Self.margin) / CGFloat(rows - 1)
    return min(Self.rowSpacing, max(room, Self.minimumRowSpacing))
  }

  var pill: CGRect {
    let height = spacing * CGFloat(max(rows - 1, 0)) + Self.pillWidth
    return CGRect(x: center.x - Self.pillWidth / 2, y: foot - height, width: Self.pillWidth, height: height)
  }

  var seed: CGRect {
    CGRect(x: center.x - Self.pillWidth / 2, y: center.y - 23, width: Self.pillWidth, height: 46)
  }

  func row(_ index: Int) -> CGRect {
    let column = pill
    let leading = max(column.minX - Self.reach, Self.margin)
    let middle = column.minY + Self.pillWidth / 2 + spacing * CGFloat(index)
    return CGRect(x: leading, y: middle - spacing / 2, width: column.maxX - leading, height: spacing)
  }

  func row(at point: CGPoint) -> Int? {
    guard rows > 0, point.x >= row(0).minX, point.y >= pill.minY, point.y <= pill.maxY else { return nil }
    return min(max(Int((point.y - row(0).minY) / spacing), 0), rows - 1)
  }

  static func bubbleSize(_ text: String, buttonCenterX: CGFloat, font: UIFont) -> CGSize {
    let shown = String(text.prefix(400))
    let widest = buttonCenterX - pillWidth / 2 - labelGap - margin - bubbleInset.width * 2
    guard !shown.isEmpty, widest > 0 else { return .zero }
    let bounds = (shown as NSString).boundingRect(
      with: CGSize(width: widest, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil
    )
    let tallest = (font.lineHeight + 4) * CGFloat(bubbleLines)
    return CGSize(
      width: min(ceil(bounds.width) + 1, widest) + bubbleInset.width * 2,
      height: ceil(min(max(bounds.height, font.lineHeight), tallest)) + bubbleInset.height * 2
    )
  }
}

@MainActor @Observable
final class SendMenu {
  nonisolated deinit {}

  enum Press { case none, touched, armed }

  private static let slideDistance: CGFloat = 12

  private(set) var press = Press.none
  private(set) var isOpen = false
  private(set) var isChosen = false
  private(set) var options: [SendOption] = []
  private(set) var highlighted: SendOption?
  private(set) var systemImage = "arrow.up"
  private(set) var text = ""
  private var bubble: CGSize = .zero
  private var glyphOffset: CGFloat = 0
  var button: CGRect = .zero

  @ObservationIgnored private(set) weak var input: UITextView?
  @ObservationIgnored @Dependency(\.haptics) private var haptics
  @ObservationIgnored private var onChoose: ((SendOption) -> Void)?

  var layout: SendMenuLayout {
    SendMenuLayout(button: button, glyphOffset: glyphOffset, rows: options.count, bubble: bubble)
  }

  func touch() {
    press = .touched
    haptics.press(.began)
  }

  func arm() {
    guard press == .touched else { return }
    press = .armed
    haptics.press(.down)
  }

  func lift() {
    guard press != .none else { return }
    press = .none
    highlighted = nil
    haptics.press(.ended)
  }

  func open(
    _ options: [SendOption], systemImage: String, glyphOffset: CGFloat,
    text: String, input: UITextView?, onChoose: @escaping (SendOption) -> Void
  ) {
    guard !isOpen, !options.isEmpty, button != .zero else { return }
    self.options = options
    self.systemImage = systemImage
    self.glyphOffset = glyphOffset
    self.input = input
    self.text = input == nil ? "" : text.trimmingCharacters(in: .whitespacesAndNewlines)
    self.onChoose = onChoose
    bubble = SendMenuLayout.bubbleSize(
      self.text, buttonCenterX: button.midX + glyphOffset,
      font: .preferredFont(forTextStyle: .body, compatibleWith: input?.traitCollection)
    )
    highlighted = nil
    isChosen = false
    isOpen = true
    haptics.press(.up)
  }

  func slide(to point: CGPoint, from start: CGPoint) {
    guard isOpen else { return }
    let hasLeft = hypot(point.x - start.x, point.y - start.y) > Self.slideDistance
    let reached = hasLeft ? layout.row(at: point).map { options[$0] } : nil
    guard reached != highlighted else { return }
    highlighted = reached
    if reached != nil { haptics.play(.selection) }
  }

  func release(at point: CGPoint, from start: CGPoint) {
    slide(to: point, from: start)
    if let highlighted { choose(highlighted) }
  }

  func choose(_ option: SendOption) {
    guard isOpen else { return }
    let action = onChoose
    isChosen = true
    close()
    action?(option)
  }

  func close() {
    guard isOpen else { return }
    onChoose = nil
    isOpen = false
  }
}

struct SendButton<Label: View>: View {
  let menu: SendMenu
  let options: [SendOption]
  let systemImage: String
  var glyphOffset: CGFloat = 0
  var draft: () -> (text: String, input: UITextView?) = { ("", nil) }
  let onSend: () -> Void
  let onChoose: (SendOption) -> Void
  @ViewBuilder let label: Label

  private static var slop: CGFloat { 24 }
  private static var dragDistance: CGFloat { 10 }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled
  @State private var hold: Task<Void, Never>?
  @State private var isTouching = false
  @GestureState private var isPressing = false

  var body: some View {
    label
      .animation(fade) { $0.opacity(menu.press == .touched ? 0.2 : 1) }
      .animation(MotionCurve.easeOut(duration: SendMenuTiming.swell).animation) {
        $0.scaleEffect(menu.press == .none || menu.isOpen || reduceMotion ? 1 : 1.06)
      }
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(.rect)
      .highPriorityGesture(isEnabled ? gesture : nil)
      .onChange(of: isPressing) { _, pressing in
        if !pressing { endTouch() }
      }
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

  private var fade: Animation? {
    switch menu.press {
    case .touched: nil
    case .armed: MotionCurve.easeInOut(duration: SendMenuTiming.refill).animation
    case .none: Motion.swap.animation(.exit, reduceMotion: reduceMotion)
    }
  }

  private var gesture: some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .named(AttachmentMenuAnchors.space))
      .updating($isPressing) { _, pressing, _ in pressing = true }
      .onChanged { value in
        if !isTouching {
          beginTouch()
        } else if menu.isOpen {
          menu.slide(to: value.location, from: value.startLocation)
        } else if menu.press == .armed, hypot(value.translation.width, value.translation.height) > Self.dragDistance {
          openMenu()
          menu.slide(to: value.location, from: value.startLocation)
        } else if !reaches(value.location) {
          cancelHold()
          menu.lift()
        }
      }
      .onEnded { value in
        guard isTouching else { return }
        let isTap = menu.press == .touched && hold != nil && reaches(value.location)
        if menu.isOpen {
          menu.release(at: value.location, from: value.startLocation)
        } else if menu.press == .armed {
          openMenu()
        }
        endTouch()
        if isTap { onSend() }
      }
  }

  private func reaches(_ point: CGPoint) -> Bool {
    menu.button.insetBy(dx: -Self.slop, dy: -Self.slop).contains(point)
  }

  private func beginTouch() {
    isTouching = true
    menu.touch()
    hold = Task { @MainActor in
      // motion-allow: sleep-visual-timer -- how long the finger rests before the press clicks down
      try? await Task.sleep(for: .seconds(SendMenuTiming.armDelay))
      guard !Task.isCancelled else { return }
      menu.arm()
      // motion-allow: sleep-visual-timer -- how long the pressed button is held before the menu opens
      try? await Task.sleep(for: .seconds(SendMenuTiming.openDelay))
      guard !Task.isCancelled else { return }
      openMenu()
    }
  }

  private func openMenu() {
    cancelHold()
    let written = draft()
    menu.open(
      options, systemImage: systemImage, glyphOffset: glyphOffset,
      text: written.text, input: written.input, onChoose: onChoose
    )
  }

  private func cancelHold() {
    hold?.cancel()
    hold = nil
  }

  private func endTouch() {
    cancelHold()
    isTouching = false
    menu.lift()
  }
}
