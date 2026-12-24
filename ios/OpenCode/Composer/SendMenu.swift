import ComposableArchitecture
import SwiftUI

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

@MainActor @Observable
final class SendMenu {
  nonisolated deinit {}

  nonisolated static let baseRowHeight: CGFloat = 48
  private static let slideDistance: CGFloat = 12

  private(set) var isOpen = false
  private(set) var options: [SendOption] = []
  private(set) var highlighted: SendOption?
  private(set) var rowHeight: CGFloat = SendMenu.baseRowHeight
  var button: CGRect = .zero

  @ObservationIgnored @Dependency(\.haptics) private var haptics
  @ObservationIgnored private var onChoose: ((SendOption) -> Void)?

  var scale: CGFloat { rowHeight / Self.baseRowHeight }

  var frame: CGRect {
    let gap = AttachmentMenuMetrics.composerGap
    let width = min(AttachmentMenuMetrics.minimumWidth * scale, max(button.maxX - gap, 0))
    let height = rowHeight * CGFloat(options.count) + AttachmentMenuMetrics.padding * 2
    return CGRect(x: button.maxX - width, y: max(button.minY - gap - height, gap), width: width, height: height)
  }

  func open(_ options: [SendOption], rowHeight: CGFloat, onChoose: @escaping (SendOption) -> Void) {
    guard !isOpen, !options.isEmpty else { return }
    self.options = options
    self.rowHeight = rowHeight
    self.onChoose = onChoose
    highlighted = nil
    haptics.play(.tap)
    withAnimation(AttachmentMenuMotion.open(reduceMotion: MotionReduce.isEnabled)) { isOpen = true }
  }

  func slide(to point: CGPoint, from start: CGPoint) {
    let hasLeft = hypot(point.x - start.x, point.y - start.y) > Self.slideDistance
    let reached = hasLeft ? option(at: point) : nil
    guard reached != highlighted else { return }
    highlighted = reached
    if reached != nil { haptics.play(.selection) }
  }

  func release(at point: CGPoint, from start: CGPoint) {
    slide(to: point, from: start)
    if let highlighted { choose(highlighted) }
  }

  func cancelSlide() {
    if highlighted != nil { highlighted = nil }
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
    withAnimation(AttachmentMenuMotion.close(reduceMotion: MotionReduce.isEnabled)) {
      isOpen = false
      highlighted = nil
    }
  }

  private func option(at point: CGPoint) -> SendOption? {
    let rows = frame.insetBy(dx: 0, dy: AttachmentMenuMetrics.padding)
    guard isOpen, rows.contains(point) else { return nil }
    let index = Int((point.y - rows.minY) / rowHeight)
    return options.indices.contains(index) ? options[index] : nil
  }
}

struct SendButton<Label: View>: View {
  let menu: SendMenu
  let options: [SendOption]
  let onSend: () -> Void
  let onChoose: (SendOption) -> Void
  @ViewBuilder let label: Label

  private static var holdDuration: Duration { .milliseconds(300) }
  private static var slop: CGFloat { 24 }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled
  @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = SendMenu.baseRowHeight
  @State private var hold: Task<Void, Never>?
  @State private var isTouching = false
  @GestureState private var isPressing = false

  var body: some View {
    let isDown = hold != nil
    label
      .animation(Motion.press.animation(isDown ? .enter : .exit, reduceMotion: reduceMotion)) {
        $0.scaleEffect(isDown && !reduceMotion ? Motion.microInScale.value : 1)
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

  private var gesture: some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .named(AttachmentMenuAnchors.space))
      .updating($isPressing) { _, pressing, _ in pressing = true }
      .onChanged { value in
        if !isTouching {
          isTouching = true
          hold = Task { @MainActor in
            // motion-allow: sleep-visual-timer -- the press-and-hold threshold before the menu opens under the finger
            try? await Task.sleep(for: Self.holdDuration)
            guard !Task.isCancelled else { return }
            hold = nil
            menu.open(options, rowHeight: rowHeight, onChoose: onChoose)
          }
        } else if menu.isOpen {
          menu.slide(to: value.location, from: value.startLocation)
        } else if !reaches(value.location) {
          cancelHold()
        }
      }
      .onEnded { value in
        let isTap = hold != nil && reaches(value.location)
        if menu.isOpen { menu.release(at: value.location, from: value.startLocation) }
        endTouch()
        if isTap { onSend() }
      }
  }

  private func reaches(_ point: CGPoint) -> Bool {
    menu.button.insetBy(dx: -Self.slop, dy: -Self.slop).contains(point)
  }

  private func cancelHold() {
    hold?.cancel()
    hold = nil
  }

  private func endTouch() {
    cancelHold()
    isTouching = false
    menu.cancelSlide()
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
          Color.clear
            .contentShape(.rect)
            .onTapGesture { menu.close() }
            .excludedFromDrawerPan()
            .accessibilityHidden(true)
          rows
            .padding(.leading, max(menu.frame.minX - origin.x, 0))
            .padding(.top, max(menu.frame.minY - origin.y, 0))
            .transition(
              reduceMotion ? AnyTransition.opacity : .scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity)
            )
        }
      }
    }
    .ignoresSafeArea()
    .allowsHitTesting(menu.isOpen)
  }

  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(menu.options, id: \.self) { option in
        Button { menu.choose(option) } label: {
          AttachmentMenuRowLabel(
            title: option.title, systemImage: option.systemImage,
            iconWidth: 26 * menu.scale, inset: 10, height: menu.rowHeight
          )
        }
        .buttonStyle(AttachmentMenuRowStyle(isHighlighted: menu.highlighted == option))
      }
    }
    .padding(AttachmentMenuMetrics.padding)
    .frame(width: menu.frame.width, height: menu.frame.height)
    .openCodeGlass(in: .rect(cornerRadius: AttachmentMenuMetrics.cornerRadius))
    .accessibilityAction(.escape) { menu.close() }
  }
}
