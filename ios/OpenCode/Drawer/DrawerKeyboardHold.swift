import SwiftUI
import Synchronization
import UIKit

@MainActor
final class DrawerKeyboardHold {
  var excludeKeyboard: (Bool) -> Void = { _ in }
  private(set) static var excludesKeyboard = false {
    didSet {
      if excludesKeyboard != oldValue { NotificationCenter.default.post(name: excludesKeyboardChanged, object: nil) }
    }
  }
  static let excludesKeyboardChanged = Notification.Name("ai.opencode.drawer.excludes-keyboard")
  private let keyboardObserver = Observers()
  private weak var drawerView: UIView?
  private weak var cardView: UIView?
  private static var isDrawerSearching = false
  private var drawerOwnsKeyboard = false
  private var isExcludingKeyboard = false
  private var isKeyboardVisible = false
  private var searchRestoreGeneration = 0
  private let searchRestoreObserver = Observers()
  private static weak var current: DrawerKeyboardHold?

  init() {
    let beginNames = [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification]
    let endNames = [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification]
    var tokens: [NSObjectProtocol] = [
      NotificationCenter.default.addObserver(
        forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main
      ) { [weak self] notification in
        let responder = (notification.object as? UIView) ?? (UIResponder.current as? UIView)
        MainActor.assumeIsolated {
          guard let self else { return }
          self.isKeyboardVisible = true
          self.checkActiveResponder(responder)
        }
      },
      NotificationCenter.default.addObserver(
        forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.checkActiveResponder(UIResponder.current as? UIView)
        }
      },
      NotificationCenter.default.addObserver(
        forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.isKeyboardVisible = false
          if !Self.isDrawerSearching, !self.isDrawerResponderFirstResponder {
            self.searchRestoreGeneration += 1
            self.searchRestoreObserver.removeAll()
            self.drawerOwnsKeyboard = false
            self.syncExclusion()
          }
        }
      },
    ]
    tokens += beginNames.map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        let view = notification.object as? UIView
        MainActor.assumeIsolated { self?.checkActiveResponder(view) }
      }
    }
    tokens += endNames.map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        let view = notification.object as? UIView
        MainActor.assumeIsolated {
          guard let self, let view, let drawerView = self.drawerView,
                view.isDescendant(of: drawerView), !Self.isDrawerSearching else { return }
          self.releaseDrawerKeyboardWhenHidden()
        }
      }
    }
    keyboardObserver.tokens = tokens
  }

  func connect(drawer: UIView, card: UIView) {
    drawerView = drawer
    cardView = card
    Self.current = self
    drawerOwnsKeyboard = Self.isDrawerSearching
    syncExclusion()
  }

  /// Ends drawer-owned keyboard exclusion once the session card takes over.
  func endDrawerSearch() {
    searchRestoreGeneration += 1
    searchRestoreObserver.removeAll()
    Self.isDrawerSearching = false
    drawerOwnsKeyboard = false
    syncExclusion()
  }

  /// Drawer search's keyboard belongs to the drawer, never the peeking
  /// session card: while search is open or its keyboard is still leaving,
  /// the card and transcript ignore keyboard safe-area and frame changes.
  static func setDrawerSearching(_ searching: Bool) {
    isDrawerSearching = searching
    if let current {
      current.updateDrawerSearching(searching)
    } else {
      excludesKeyboard = searching
    }
  }

  private var shouldExcludeKeyboard: Bool {
    drawerOwnsKeyboard || (Self.current === self && Self.isDrawerSearching)
  }

  private var isDrawerResponderFirstResponder: Bool {
    guard let drawerView, let responder = UIResponder.current as? UIView else { return false }
    return responder.isDescendant(of: drawerView)
  }

  private func syncExclusion() {
    let excluded = shouldExcludeKeyboard
    let changed = isExcludingKeyboard != excluded
    if changed {
      isExcludingKeyboard = excluded
      excludeKeyboard(excluded)
    }
    if changed || Self.current === self {
      Self.excludesKeyboard = excluded
    }
  }

  private func checkActiveResponder(_ responderView: UIView?) {
    guard let responderView else { return }
    if let drawerView, responderView.isDescendant(of: drawerView) {
      Self.current = self
      searchRestoreGeneration += 1
      searchRestoreObserver.removeAll()
      drawerOwnsKeyboard = true
      syncExclusion()
    } else if let cardView, responderView.isDescendant(of: cardView) {
      Self.current = self
      searchRestoreGeneration += 1
      searchRestoreObserver.removeAll()
      Self.isDrawerSearching = false
      drawerOwnsKeyboard = false
      syncExclusion()
    }
  }

  private func updateDrawerSearching(_ searching: Bool) {
    if searching {
      searchRestoreGeneration += 1
      searchRestoreObserver.removeAll()
      drawerOwnsKeyboard = true
      syncExclusion()
    } else {
      releaseDrawerKeyboardWhenHidden()
    }
  }

  private func releaseDrawerKeyboardWhenHidden() {
    guard drawerOwnsKeyboard else {
      syncExclusion()
      return
    }
    guard isKeyboardVisible || isDrawerResponderFirstResponder else {
      searchRestoreGeneration += 1
      searchRestoreObserver.removeAll()
      drawerOwnsKeyboard = false
      syncExclusion()
      return
    }
    searchRestoreGeneration += 1
    let generation = searchRestoreGeneration
    searchRestoreObserver.removeAll()
    let restore: @MainActor () -> Void = { [weak self] in
      guard let self, self.searchRestoreGeneration == generation else { return }
      self.searchRestoreObserver.removeAll()
      guard !Self.isDrawerSearching, !self.isDrawerResponderFirstResponder else { return }
      self.drawerOwnsKeyboard = false
      self.syncExclusion()
    }
    searchRestoreObserver.tokens = [
      NotificationCenter.default.addObserver(
        forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main
      ) { _ in
        MainActor.assumeIsolated { restore() }
      }
    ]
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { restore() }
  }

  func release() {
    searchRestoreGeneration += 1
    searchRestoreObserver.removeAll()
    drawerOwnsKeyboard = false
    if Self.current === self {
      Self.current = nil
      Self.isDrawerSearching = false
      Self.excludesKeyboard = false
    }
    if isExcludingKeyboard {
      isExcludingKeyboard = false
      excludeKeyboard(false)
    }
  }

  nonisolated private final class Observers: @unchecked Sendable {
    var tokens: [NSObjectProtocol] = []

    func removeAll() {
      for token in tokens { NotificationCenter.default.removeObserver(token) }
      tokens.removeAll()
    }

    deinit { removeAll() }
  }
}

#if DEBUG
/// `cardShort`, how far the card's bottom stood above the window's (a host
/// shrinking it for the keyboard). Each time the drawer opens from shut (OC-528): `openGap`, how far the gap between
/// the transcript's last row and the composer strayed in any frame from its
/// size as the card began to move; `openInset`, the card's bottom safe area
/// resting open against `openRest`, the window's; `opens`, how many openings
/// were measured; `openGapStep`, the gap's largest change in one frame. The
/// latest drag (`dragBegan`) until the card rests: `dragJump`, how far the
/// card was drawn from where the finger took it on its first frame;
/// `dragStep`, its largest move in one frame; `dragFrames`, how many frames
/// it moved (a snap rather than the finger or the spring: a large step in
/// few frames); `drags`, how many drags. The latest settle without a finger
/// (a row, the button, the scrim; `settleBegan`): `settles`, `settleFrames`
/// and `settleStep` likewise. The text selection being made: `selection`,
/// its length in characters; `selectionEndX` and `selectionEndY`, the middle
/// of its end caret in the window, where the end handle is dragged
/// (`selectionStartX` and `selectionStartY` likewise for its start).
@MainActor
enum DrawerKeyboardTrace {
  static let isEnabled = ProcessInfo.processInfo.arguments.contains("-lab-drawer-keyboard-trace")

  private static var cardShort: CGFloat = 0
  private static var isRestingOpen = false
  private static var restCardFrame: CGRect?
  private static var searchCard: CGFloat = 0
  private static var searchInset: CGFloat = 0
  private static var searchRest: CGFloat = 0
  private static var searchComposerRange: ClosedRange<CGFloat>?
  private static var searchTranscriptRange: ClosedRange<CGFloat>?
  private static var openGap: CGFloat = 0
  private static var openGapStart: CGFloat?
  private static var openInset: CGFloat = 0
  private static var openRest: CGFloat = 0
  private static var opens = 0
  private static var openGapStep: CGFloat = 0
  private static var openComposerStep: CGFloat = 0
  private static var openRowStep: CGFloat = 0
  private static var lastEdges: (row: CGFloat, composer: CGFloat, card: CGFloat)?
  private static var lastSampleTime: CFTimeInterval = 0
  private static var openHitch: CGFloat = 0
  private static var openGapRate: CGFloat = 0
  private static var lastGap: CGFloat?
  private static var dragStart: CGFloat?
  private static var dragJump: CGFloat = 0
  private static var dragStep: CGFloat = 0
  private static var dragFrames = 0
  private static var drags = 0
  private static var settling = false
  private static var settles = 0
  private static var settleFrames = 0
  private static var settleStep: CGFloat = 0

  /// The card is about to settle open or shut on its own, from `offset`.
  static func settleBegan(at offset: CGFloat) {
    guard isEnabled else { return }
    settles += 1
    settling = true
    settleFrames = 0
    settleStep = 0
    lastCardOffset = offset
  }
  private static var lastCardOffset: CGFloat = 0

  /// A drag on the drawer began with the card drawn at `offset`.
  static func dragBegan(at offset: CGFloat) {
    guard isEnabled else { return }
    drags += 1
    dragStart = offset
    dragJump = 0
    dragStep = 0
    dragFrames = 0
    lastCardOffset = offset
  }
  private static var wasShut = true
  private static weak var openComposer: UIView?
  private static weak var openScroll: UIScrollView?
  private static var trace = LabTraceWindow(identifier: "drawer-keyboard-trace", label: "Drawer keyboard trace")
  private static weak var card: UIView?
  private static weak var content: UIView?
  private static var link: CADisplayLink?
  private static var selection = 0
  private static var selectionFrame = 0
  private static weak var selectionInput: (UIView & UITextInput)?
  private static var selectionEnd = CGPoint.zero
  private static var selectionStart = CGPoint.zero

  static func sample(card: UIView, content: UIView, isRestingOpen: Bool = false) {
    guard isEnabled, let appWindow = card.window else { return }
    trace.install(in: appWindow)
    self.card = card
    self.content = content
    self.isRestingOpen = isRestingOpen
    if link == nil {
      // Every frame, not only the card's: the keyboard goes on leaving after
      // the card has come to rest.
      let link = DisplayLinkTarget.link { _ in
        guard let card = Self.card, let content = Self.content else { return }
        sample(card: card, content: content, isRestingOpen: Self.isRestingOpen)
      }
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
      self.link = link
    }
    sampleSelection(window: appWindow, content: content)
    sampleOpening(card: card, content: content, window: appWindow, isRestingOpen: isRestingOpen)
    sampleCardShort(card: card, window: appWindow)
    if isRestingOpen {
      if restCardFrame == nil {
        restCardFrame = card.frame
        searchCard = 0
        searchInset = 0
        searchRest = 0
        searchComposerRange = nil
        searchTranscriptRange = nil
      }
      let base = restCardFrame ?? card.frame
      searchCard = max(
        searchCard,
        abs(card.frame.minX - base.minX),
        abs(card.frame.minY - base.minY),
        abs(card.frame.width - base.width),
        abs(card.frame.height - base.height)
      )
      searchInset = max(searchInset, content.safeAreaInsets.bottom)
      searchRest = appWindow.safeAreaInsets.bottom
      if let composerView = openComposer ?? find(UITextView.self, in: content) {
        openComposer = composerView
        let top = composerView.convert(composerView.bounds, to: card).minY
        searchComposerRange = searchComposerRange.map { min($0.lowerBound, top)...max($0.upperBound, top) } ?? top...top
      }
      if let scrollView = openScroll ?? find(UICollectionView.self, in: content) {
        openScroll = scrollView
        let bottom = scrollView.contentOffset.y + scrollView.contentInset.bottom
        searchTranscriptRange = searchTranscriptRange.map { min($0.lowerBound, bottom)...max($0.upperBound, bottom) } ?? bottom...bottom
      }
    } else {
      restCardFrame = nil
      openComposer = nil
      openScroll = nil
    }
    publish()
  }

  private static func sampleCardShort(card: UIView, window: UIWindow) {
    let drawn = card.layer.presentation() ?? card.layer
    guard let windowLayer = window.layer.presentation() else { return }
    let frame = drawn.convert(drawn.bounds, to: windowLayer)
    guard frame.minX > 0.5 else { return }
    cardShort = max(cardShort, window.bounds.height - frame.maxY)
  }

  private static func sampleSelection(window: UIWindow, content: UIView) {
    func selecting(_ view: UIView?) -> (UIView & UITextInput)? {
      guard let input = view as? (UIView & UITextInput), input.window === window,
            let range = input.selectedTextRange, !range.isEmpty else { return nil }
      return input
    }
    func find(in root: UIView) -> (UIView & UITextInput)? {
      if let input = selecting(root) { return input }
      for child in root.subviews where !child.isHidden {
        if let input = find(in: child) { return input }
      }
      return nil
    }
    selectionFrame += 1
    // SwiftUI's selectable text needn't be first responder; the tree walk
    // runs every tenth frame.
    let found = selecting(UIResponder.current as? UIView) ?? (selectionFrame % 10 == 0 ? find(in: content) : selectionInput)
    selectionInput = found
    guard let input = selecting(found), let range = input.selectedTextRange else {
      selection = 0
      return
    }
    selection = input.offset(from: range.start, to: range.end)
    // A caret off screen (a reply leaf scrolled away) has no place: zero.
    let caret = input.caretRect(for: range.end)
    selectionEnd = caret.isNull ? .zero : input.convert(CGPoint(x: caret.midX, y: caret.midY), to: window)
    let startCaret = input.caretRect(for: range.start)
    selectionStart = startCaret.isNull ? .zero : input.convert(CGPoint(x: startCaret.midX, y: startCaret.midY), to: window)
  }

  /// From the frame the card leaves shut: the transcript's last row against
  /// the composer, as drawn.
  private static func sampleOpening(card: UIView, content: UIView, window: UIWindow, isRestingOpen: Bool) {
    let cardOffset = card.transform.tx
    let shut = cardOffset <= 0.5
    defer {
      wasShut = shut
      lastCardOffset = cardOffset
    }
    if settling {
      let step = abs(cardOffset - lastCardOffset)
      settleStep = max(settleStep, step)
      if step > 0.01 { settleFrames += 1 }
      if settleFrames > 0, isRestingOpen || shut { settling = false }
    }
    if let start = dragStart {
      if dragFrames == 0 { dragJump = abs(cardOffset - start) }
      dragStep = max(dragStep, abs(cardOffset - lastCardOffset))
      if abs(cardOffset - lastCardOffset) > 0.01 { dragFrames += 1 }
      if isRestingOpen || (shut && dragFrames > 0) { dragStart = nil }
    }
    if shut {
      openGapStart = nil
      return
    }
    if wasShut {
      opens += 1
      openGapStart = nil
      lastGap = nil
      lastEdges = nil
    }
    if isRestingOpen {
      openInset = content.safeAreaInsets.bottom
      openRest = window.safeAreaInsets.bottom
    }
    guard let edges = drawnEdges(in: content, window: window) else { return }
    let gap = edges.composer - edges.row
    let cardX = card.layer.presentation()?.frame.minX ?? card.frame.minX
    if let last = lastEdges, abs(cardX - last.card) < 400 {
      openComposerStep = max(openComposerStep, abs(edges.composer - last.composer))
      openRowStep = max(openRowStep, abs(edges.row - last.row))
    }
    lastEdges = (edges.row, edges.composer, cardX)
    let now = CACurrentMediaTime()
    let frames = max(1, (now - lastSampleTime) * 60)
    defer {
      lastGap = gap
      lastSampleTime = now
    }
    if let lastGap {
      openGapStep = max(openGapStep, abs(gap - lastGap))
      openGapRate = max(openGapRate, abs(gap - lastGap) / frames)
      openHitch = max(openHitch, (now - lastSampleTime) * 1000)
    }
    guard let start = openGapStart else {
      openGapStart = gap
      return
    }
    openGap = max(openGap, abs(gap - start))
  }

  /// The composer's top less the transcript's last row's bottom, both as
  /// drawn this frame.
  private static func drawnEdges(in content: UIView, window: UIWindow) -> (row: CGFloat, composer: CGFloat)? {
    guard let list = find(UICollectionView.self, in: content), let windowLayer = window.layer.presentation() else { return nil }
    let section = list.numberOfSections - 1
    guard section >= 0, list.numberOfItems(inSection: section) > 0,
          let last = list.cellForItem(at: IndexPath(item: list.numberOfItems(inSection: section) - 1, section: section)),
          let row = last.layer.presentation(),
          let composer = find(ImagePasteTextView.self, in: content)?.layer.presentation()
    else { return nil }
    let rowBottom = row.convert(row.bounds, to: windowLayer).maxY
    let composerTop = composer.convert(composer.bounds, to: windowLayer).minY
    return (rowBottom, composerTop)
  }

  private static func find<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
    if let match = root as? T { return match }
    for subview in root.subviews {
      if let match = find(type, in: subview) { return match }
    }
    return nil
  }

  private static func publish() {
    let format = { (value: CGFloat) in String(format: "%.1f", value) }
    trace.value = [
      "cardShort=\(format(cardShort))",
      "searchCard=\(format(searchCard))",
      "searchInset=\(format(searchInset))",
      "searchRest=\(format(searchRest))",
      "searchComposer=\(searchComposerRange.map { format($0.upperBound - $0.lowerBound) } ?? "none")",
      "searchTranscript=\(searchTranscriptRange.map { format($0.upperBound - $0.lowerBound) } ?? "none")",
      "openGap=\(format(openGap))",
      "openInset=\(format(openInset))",
      "openRest=\(format(openRest))",
      "opens=\(opens)",
      "selection=\(selection)",
      "selectionEndX=\(format(selectionEnd.x))",
      "selectionEndY=\(format(selectionEnd.y))",
      "selectionStartX=\(format(selectionStart.x))",
      "selectionStartY=\(format(selectionStart.y))",
      "openGapStep=\(format(openGapStep))",
      "openComposerStep=\(format(openComposerStep))",
      "openRowStep=\(format(openRowStep))",
      "openGapRate=\(format(openGapRate))",
      "openHitch=\(format(openHitch))",
      "dragJump=\(format(dragJump))",
      "dragStep=\(format(dragStep))",
      "dragFrames=\(dragFrames)",
      "drags=\(drags)",
      "settles=\(settles)",
      "settleFrames=\(settleFrames)",
      "settleStep=\(format(settleStep))",
    ].joined(separator: " ")
  }
}
#endif

extension UIResponder {
  private static weak var found: UIResponder?

  /// The first responder, asked through the responder chain. A walk of
  /// the view tree would query SwiftUI's hosting views for focus, which
  /// re-enters their graph when the drawer settles inside a SwiftUI update.
  static var current: UIResponder? {
    found = nil
    UIApplication.shared.sendAction(#selector(recordAsFirstResponder), to: nil, from: nil, for: nil)
    defer { found = nil }
    return found
  }

  @objc private func recordAsFirstResponder() {
    UIResponder.found = self
  }
}

/// Single gate for private Core Animation and UIKit lookups: availability
/// check, runtime kill switch (`private-apis-disabled` in UserDefaults,
/// `-disable-private-apis` launch argument, `OPENCODE_DISABLE_PRIVATE_APIS=1`,
/// or `PrivateAPI.$disabledOverride`), and `AppLog.app` logging on use or
/// lookup failure. Callers keep their existing fallbacks when `nil` is returned.
#if APP_STORE
/// The App Store build compiles every private lookup out (docs/releasing.md):
/// no names, selectors or log strings reach its binary, and every caller takes
/// its public fallback.
nonisolated enum PrivateAPI {
  @TaskLocal static var disabledOverride: Bool?
  static var isDisabled: Bool { true }
  static var isVariableBlurAvailable: Bool { false }
  static func makeVariableBlurFilter() -> NSObject? { nil }
  @MainActor static var isRemoteKeyboardWindowAvailable: Bool { false }
  @MainActor static func remoteKeyboardWindow(on screen: UIScreen?) -> UIView? { nil }
  @MainActor static func makeClickFeedbackGenerator() -> NSObject? { nil }
}
#else
nonisolated enum PrivateAPI {
  static let defaultsKey = "private-apis-disabled"
  @TaskLocal static var disabledOverride: Bool?

  private static let launchDisabled: Bool = {
    let process = ProcessInfo.processInfo
    return process.arguments.contains("-disable-private-apis")
      || process.environment["OPENCODE_DISABLE_PRIVATE_APIS"] == "1"
  }()
  private static let loggedEvents = Mutex<Set<String>>([])
  private static let variableBlurSupported = instantiateVariableBlurFilter() != nil

  static var isDisabled: Bool {
    if let disabledOverride { return disabledOverride }
    return launchDisabled || UserDefaults.standard.bool(forKey: defaultsKey)
  }

  static var isVariableBlurAvailable: Bool {
    if isDisabled {
      logOnce("variableBlur:disabled", notice: false, "private_api name=variableBlur status=disabled")
      return false
    }
    guard variableBlurSupported else {
      logOnce("variableBlur:unavailable", notice: true, "private_api name=variableBlur status=unavailable")
      return false
    }
    return true
  }

  static func makeVariableBlurFilter() -> NSObject? {
    guard isVariableBlurAvailable else { return nil }
    guard let filter = instantiateVariableBlurFilter() else {
      logOnce("variableBlur:unavailable", notice: true, "private_api name=variableBlur status=unavailable")
      return nil
    }
    logOnce("variableBlur:used", notice: false, "private_api name=variableBlur status=used")
    return filter
  }

  @MainActor
  static var isRemoteKeyboardWindowAvailable: Bool {
    if isDisabled {
      logOnce("UIRemoteKeyboardWindow:disabled", notice: false, "private_api name=UIRemoteKeyboardWindow status=disabled")
      return false
    }
    let selector = NSSelectorFromString("allWindowsIncludingInternalWindows:onlyVisibleWindows:")
    guard UIWindow.responds(to: selector) else {
      logOnce("UIRemoteKeyboardWindow:unavailable", notice: true, "private_api name=UIRemoteKeyboardWindow status=unavailable")
      return false
    }
    return true
  }

  @MainActor
  static func remoteKeyboardWindow(on screen: UIScreen?) -> UIView? {
    guard isRemoteKeyboardWindowAvailable else { return nil }
    let selector = NSSelectorFromString("allWindowsIncludingInternalWindows:onlyVisibleWindows:")
    typealias AllWindows = @convention(c) (AnyClass, Selector, ObjCBool, ObjCBool) -> Unmanaged<AnyObject>?
    let allWindows = unsafeBitCast(UIWindow.method(for: selector), to: AllWindows.self)
    guard let windows = allWindows(UIWindow.self, selector, true, false)?.takeUnretainedValue() as? [UIWindow] else {
      logOnce("UIRemoteKeyboardWindow:unavailable", notice: true, "private_api name=UIRemoteKeyboardWindow status=unavailable")
      return nil
    }
    let keyboards = windows.filter { NSStringFromClass(type(of: $0)) == "UIRemoteKeyboardWindow" && !$0.isHidden }
    guard let window = keyboards.first(where: { $0.screen === screen }) ?? keyboards.first else {
      logOnce("UIRemoteKeyboardWindow:not_found", notice: false, "private_api name=UIRemoteKeyboardWindow status=not_found")
      return nil
    }
    logOnce("UIRemoteKeyboardWindow:used", notice: false, "private_api name=UIRemoteKeyboardWindow status=used")
    return window
  }

  @MainActor
  static func makeClickFeedbackGenerator() -> NSObject? {
    if isDisabled {
      logOnce("clickFeedback:disabled", notice: false, "private_api name=clickFeedback status=disabled")
      return nil
    }
    let events: [PressHapticEvent] = [.began, .down, .up, .ended]
    guard let type = NSClassFromString("_UIClickFeedbackGenerator") as? NSObject.Type,
          events.allSatisfy({ type.instancesRespond(to: $0.selector) }) else {
      logOnce("clickFeedback:unavailable", notice: true, "private_api name=clickFeedback status=unavailable")
      return nil
    }
    logOnce("clickFeedback:used", notice: false, "private_api name=clickFeedback status=used")
    return type.init()
  }

  private static func instantiateVariableBlurFilter() -> NSObject? {
    guard let type = NSClassFromString(["CA", "Filter"].joined()) as? NSObject.Type else { return nil }
    let selector = NSSelectorFromString(["filter", "With", "Type:"].joined())
    guard type.responds(to: selector) else { return nil }
    return type.perform(selector, with: "variableBlur")?.takeUnretainedValue() as? NSObject
  }

  private static func logOnce(_ key: String, notice: Bool, _ message: @autoclosure () -> String) {
    guard loggedEvents.withLock({ $0.insert(key).inserted }) else { return }
    if notice {
      AppLog.app.notice(message())
    } else {
      AppLog.app.info(message())
    }
  }
}
#endif

enum DrawerKeyboard {
  /// The session the drawer closes onto: one just chosen in it, which may
  /// still be loading behind the old session's card, else the one shown.
  static func closingSession(chosen: String?, shown: String?) -> String? {
    chosen ?? shown
  }

}
