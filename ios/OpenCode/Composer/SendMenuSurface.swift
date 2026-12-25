import SwiftUI
import UIKit

struct SendMenuOverlay: View {
  let menu: SendMenu
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    GeometryReader { proxy in
      SendMenuBridge(
        menu: menu,
        layout: menu.isOpen ? menu.layout : nil,
        highlighted: menu.highlighted,
        origin: proxy.frame(in: .named(AttachmentMenuAnchors.space)).origin,
        reduceMotion: reduceMotion, colorScheme: colorScheme, dynamicTypeSize: dynamicTypeSize
      )
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

private struct SendMenuBridge: UIViewRepresentable {
  let menu: SendMenu
  let layout: SendMenuLayout?
  let highlighted: SendOption?
  let origin: CGPoint
  let reduceMotion: Bool
  let colorScheme: ColorScheme
  let dynamicTypeSize: DynamicTypeSize

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    context.coordinator.update(self, from: view)
  }

  static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
    coordinator.dismiss()
  }

  final class Coordinator {
    private weak var menu: SendMenu?
    private var layout: SendMenuLayout?
    private var window: PlusMenuWindowBridge.Window?
    private var host: PlusMenuWindowBridge.Host?
    private var keyboardHides: NSObjectProtocol?
    private let lifetime = KeyboardBandLifetime()

    init() {
      lifetime.retire = { [weak self] in self?.dismiss() }
      keyboardHides = NotificationCenter.default.addObserver(
        forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.host != nil, self.window == nil else { return }
          self.dismiss()
        }
      }
    }

    isolated deinit {
      if let keyboardHides { NotificationCenter.default.removeObserver(keyboardHides) }
    }

    func update(_ latest: SendMenuBridge, from source: UIView) {
      menu = latest.menu
      let isOpen = latest.layout != nil
      host?.view.isUserInteractionEnabled = isOpen
      window?.isUserInteractionEnabled = isOpen
      if let layout = latest.layout { self.layout = layout }
      guard isOpen || host != nil, let layout else { return }
      guard let scene = source.window?.windowScene else {
        DispatchQueue.main.async { [weak self] in self?.dismiss() }
        return
      }
      lifetime.scene = scene
      if let stale = host, stale.view.window == nil {
        retire()
        guard isOpen else { return }
        self.layout = layout
      }
      let shown = host ?? install(on: scene)
      shown.overrideUserInterfaceStyle = latest.colorScheme == .dark ? .dark : .light
      shown.traitOverrides.appTheme = source.traitCollection.appTheme
      if window == nil { shown.view.superview?.bringSubviewToFront(shown.view) }
      let space = CGPoint(x: -latest.origin.x, y: -latest.origin.y)
      let model = latest.menu
      let content = SendMenuContent(
        layout: layout, options: model.options, highlighted: latest.highlighted,
        systemImage: model.systemImage, text: model.text,
        textFrame: textFrame(model.input, in: source, space: space),
        offset: source.convert(space, to: shown.view),
        isOpen: isOpen, isChosen: model.isChosen, reduceMotion: latest.reduceMotion,
        onChoose: { model.choose($0) }, onDismiss: { model.close() },
        onRetired: { [weak self] in
          guard self?.menu?.isOpen != true else { return }
          self?.retire()
        }
      )
      shown.rootView = AnyView(content.environment(\.dynamicTypeSize, latest.dynamicTypeSize))
    }

    private func textFrame(_ input: UITextView?, in source: UIView, space: CGPoint) -> CGRect {
      guard let input, input.window != nil else { return .zero }
      let inset = input.textContainerInset
      let shown = input.bounds.inset(by: UIEdgeInsets(
        top: inset.top, left: inset.left + input.textContainer.lineFragmentPadding,
        bottom: inset.bottom, right: inset.right
      ))
      return input.convert(shown, to: source).offsetBy(dx: -space.x, dy: -space.y)
    }

    private func install(on scene: UIWindowScene) -> PlusMenuWindowBridge.Host {
      let host = PlusMenuWindowBridge.Host(rootView: AnyView(EmptyView()))
      host.safeAreaRegions = []
      host.view.backgroundColor = .clear
      self.host = host
      if let keys = DockedKeyboard.frameInScreen, keys.height > 0, keys.minY < scene.screen.bounds.maxY - 1,
         let keyboard = PrivateAPI.remoteKeyboardWindow(on: scene.screen) {
        host.view.frame = keyboard.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        keyboard.addSubview(host.view)
      } else {
        let window = PlusMenuWindowBridge.Window(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        self.window = window
      }
      return host
    }

    func dismiss() {
      retire()
      menu?.close()
    }

    private func retire() {
      host?.view.isUserInteractionEnabled = false
      host?.view.removeFromSuperview()
      window?.isHidden = true
      window?.rootViewController = nil
      host = nil
      window = nil
      layout = nil
    }
  }
}

private struct SendMenuContent: View {
  let layout: SendMenuLayout
  let options: [SendOption]
  let highlighted: SendOption?
  let systemImage: String
  let text: String
  let textFrame: CGRect
  let offset: CGPoint
  let isOpen: Bool
  let isChosen: Bool
  let reduceMotion: Bool
  let onChoose: (SendOption) -> Void
  let onDismiss: () -> Void
  let onRetired: () -> Void

  @State private var isBlurred = false
  @State private var isShown = false
  @State private var hasMoved = false
  @State private var hasGrown = false
  @State private var hasCrossed = false
  @State private var isLabeled = false
  @State private var generation = 0

  var body: some View {
    ZStack(alignment: .topLeading) {
      SendMenuBackdrop(isShown: isBlurred, duration: isBlurred ? SendMenuTiming.travel : SendMenuTiming.close)
        .accessibilityHidden(true)
      Color.clear
        .contentShape(.rect)
        .onTapGesture(perform: onDismiss)
        .allowsHitTesting(isOpen)
        .accessibilityHidden(true)
      ZStack(alignment: .topLeading) {
        pill
        labels
        if layout.bubble != .zero { bubble }
        control
        rows
      }
      .offset(x: offset.x, y: offset.y)
      .opacity(isShown ? 1 : 0)
      .allowsHitTesting(isOpen)
      .accessibilityHidden(!isOpen)
    }
    .ignoresSafeArea()
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape, onDismiss)
    .onAppear { animate(isOpen) }
    .onChange(of: isOpen) { _, open in animate(open) }
  }

  private var pill: some View {
    let isPlaced = hasGrown || reduceMotion
    let rect = isPlaced ? layout.pill : layout.seed
    let shape = RoundedRectangle(cornerRadius: SendMenuLayout.pillWidth / 2, style: .continuous)
    return shape
      .fill(Color(.secondarySystemGroupedBackground))
      .overlay(alignment: .top) {
        VStack(spacing: 0) {
          ForEach(options, id: \.self) { option in
            Image(systemName: option.systemImage)
              .font(.body.weight(.medium))
              .foregroundStyle(highlighted == option ? .primary : .secondary)
              .scaleEffect(highlighted == option && !reduceMotion ? 1.25 : 1)
              .frame(width: SendMenuLayout.pillWidth, height: layout.spacing)
          }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .fixedSize()
        .padding(.top, (SendMenuLayout.pillWidth - layout.spacing) / 2)
        .animation(Motion.press.animation(reduceMotion: reduceMotion), value: highlighted)
      }
      .clipShape(shape)
      .frame(width: rect.width, height: rect.height)
      .offset(x: rect.minX, y: rect.minY)
      .opacity(hasCrossed ? 1 : 0)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var labels: some View {
    let drop = hasGrown || reduceMotion ? 0 : layout.seed.minY - layout.pill.minY
    return ForEach(Array(options.enumerated()), id: \.element) { index, option in
      Text(option.title)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(highlighted == option ? .primary : .secondary)
        .lineLimit(1)
        .fixedSize()
        .scaleEffect(highlighted == option && !reduceMotion ? 1.12 : 1, anchor: .trailing)
        .animation(Motion.press.animation(reduceMotion: reduceMotion), value: highlighted)
        .frame(width: max(layout.pill.minX - SendMenuLayout.labelGap, 0), height: layout.spacing, alignment: .trailing)
        .offset(y: layout.row(index).minY + drop)
    }
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .opacity(isLabeled ? 1 : 0)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private var bubble: some View {
    let inset = SendMenuLayout.bubbleInset
    let size = layout.bubble
    let isPlaced = hasMoved || reduceMotion
    let start = CGPoint(x: textFrame.minX - inset.width, y: textFrame.maxY + inset.height - size.height)
    let origin = isPlaced ? layout.bubbleFrame.origin : start
    return Text(text)
      .font(.body)
      .foregroundStyle(isPlaced ? ThemePalette.sendButtonForeground : Color.primary)
      .lineLimit(SendMenuLayout.bubbleLines)
      .fixedSize(horizontal: false, vertical: true)
      .frame(width: size.width - inset.width * 2, height: size.height - inset.height * 2, alignment: .leading)
      .padding(.horizontal, inset.width)
      .padding(.vertical, inset.height)
      .background(
        ThemePalette.sendButtonBackground.opacity(isPlaced ? 1 : 0),
        in: .rect(cornerRadius: TranscriptMetrics.bubbleCornerRadius)
      )
      .offset(x: origin.x, y: origin.y)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var control: some View {
    ZStack {
      ComposerSendLabel(systemImage: systemImage, enabled: true, showsProgress: false, reducedMotion: true, visualOffsetX: 0)
        .opacity(hasCrossed ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      ComposerControlLabel(
        systemImage: "xmark", showsProgress: false, font: .subheadline.weight(.bold),
        foreground: .white, background: AnyShapeStyle(Color(white: 0.455)), reducedMotion: true
      )
      .opacity(hasCrossed ? 1 : 0)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
    .frame(width: 44, height: 44)
    .offset(x: layout.center.x - 22, y: layout.center.y - 22)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private var rows: some View {
    ForEach(Array(options.enumerated()), id: \.element) { index, option in
      let row = layout.row(index)
      Button { onChoose(option) } label: {
        Color.clear.contentShape(.rect)
      }
      .buttonStyle(.plain)
      .frame(width: row.width, height: row.height)
      .offset(x: row.minX, y: row.minY)
      .accessibilityLabel(option.title)
    }
  }

  private func animate(_ open: Bool) {
    generation += 1
    let current = generation
    guard open else {
      let closes = MotionCurve.easeOut(duration: SendMenuTiming.close).animation
      withAnimation(closes, completionCriteria: .logicallyComplete) {
        isBlurred = false
        isShown = false
        if !isChosen {
          hasMoved = false
          hasGrown = false
          hasCrossed = false
          isLabeled = false
        }
      } completion: {
        if current == generation { onRetired() }
      }
      return
    }
    isShown = true
    withAnimation(MotionCurve.easeOut(duration: SendMenuTiming.travel).animation) {
      isBlurred = true
      hasMoved = true
    }
    withAnimation(MotionCurve.easeInOut(duration: SendMenuTiming.growth).animation.delay(SendMenuTiming.growthDelay)) {
      hasGrown = true
    }
    withAnimation(MotionCurve.easeInOut(duration: SendMenuTiming.crossfade).animation.delay(SendMenuTiming.growthDelay)) {
      hasCrossed = true
    }
    withAnimation(MotionCurve.easeInOut(duration: SendMenuTiming.travel).animation.delay(SendMenuTiming.labelDelay)) {
      isLabeled = true
    }
  }
}

private struct SendMenuBackdrop: UIViewRepresentable {
  let isShown: Bool
  let duration: Double

  final class Coordinator { var isShown = false }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIVisualEffectView {
    let view = UIVisualEffectView(effect: nil)
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ view: UIVisualEffectView, context: Context) {
    guard context.coordinator.isShown != isShown else { return }
    context.coordinator.isShown = isShown
    UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
      view.effect = isShown ? UIBlurEffect(style: .regular) : nil
    }
  }
}
