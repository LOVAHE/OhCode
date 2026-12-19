import UIKit

nonisolated struct MagicKeyword: Equatable, Sendable {
  let word: String
  let hueFrom: Double
  let hueTo: Double
  let lightnessFrom: Double
  let lightnessTo: Double

  static let all: [MagicKeyword] = [
    .init(word: "ultrathink", hueFrom: 0, hueTo: 330, lightnessFrom: 62, lightnessTo: 62),
    .init(word: "chillax", hueFrom: 180, hueTo: 235, lightnessFrom: 62, lightnessTo: 45),
    .init(word: "orchestrate", hueFrom: 150, hueTo: 280, lightnessFrom: 62, lightnessTo: 62),
    .init(word: "workflowz", hueFrom: 30, hueTo: 150, lightnessFrom: 62, lightnessTo: 62),
    .init(word: "jevify", hueFrom: 300, hueTo: 420, lightnessFrom: 62, lightnessTo: 62),
  ]

  static let stopCount = 14
  static let sweepDuration: CFTimeInterval = 1.8
  static let saturation = 0.9
  static let minimumPrefix = 3

  func stops(dark: Bool) -> [UIColor] {
    (0..<Self.stopCount).map { index in
      let t = Double(index) / Double(Self.stopCount)
      let hue = (hueFrom + t * (hueTo - hueFrom)).truncatingRemainder(dividingBy: 360)
      let lightness = lightnessFrom + t * (lightnessTo - lightnessFrom)
      return Self.color(hue: hue, lightness: dark ? lightness : max(30, lightness - 18))
    }
  }

  private static func color(hue: Double, lightness: Double) -> UIColor {
    let l = lightness / 100
    let value = l + saturation * min(l, 1 - l)
    let hsvSaturation = value == 0 ? 0 : 2 * (1 - l / value)
    return UIColor(hue: hue / 360, saturation: hsvSaturation, brightness: value, alpha: 1)
  }
}

nonisolated struct MagicKeywordMatch: Equatable, Sendable {
  let range: NSRange
  let keyword: MagicKeyword
}

nonisolated struct MagicKeywordCompletion: Equatable, Sendable {
  let keyword: MagicKeyword
  let caret: Int
  let suffix: String
}

nonisolated enum MagicKeywordScanner {
  static let maximumLength = 20_000

  static func matches(in prose: [UInt16]) -> [MagicKeywordMatch] {
    var found: [MagicKeywordMatch] = []
    for keyword in MagicKeyword.all {
      let word = Array(keyword.word.utf16)
      guard word.count <= prose.count else { continue }
      var index = 0
      while index <= prose.count - word.count {
        if prose[index] == word[0], prose[index..<(index + word.count)].elementsEqual(word),
           standsAlone(prose, from: index, to: index + word.count) {
          found.append(.init(range: NSRange(location: index, length: word.count), keyword: keyword))
          index += word.count
        } else {
          index += 1
        }
      }
    }
    return found.sorted { $0.range.location < $1.range.location }
  }

  static func completion(in prose: [UInt16], caret: Int) -> MagicKeywordCompletion? {
    guard caret > 0, caret <= prose.count else { return nil }
    if caret < prose.count, continuesWord(scalar(at: caret, in: prose)) { return nil }
    var start = caret
    while start > 0, isLowercaseASCII(prose[start - 1]) { start -= 1 }
    let length = caret - start
    guard length >= MagicKeyword.minimumPrefix, leftBoundary(prose, at: start) else { return nil }
    let prefix = String(decoding: prose[start..<caret], as: UTF16.self)
    guard let keyword = MagicKeyword.all.first(where: { $0.word.hasPrefix(prefix) && $0.word != prefix }) else { return nil }
    return .init(keyword: keyword, caret: caret, suffix: String(keyword.word.dropFirst(prefix.count)))
  }

  private static func standsAlone(_ text: [UInt16], from start: Int, to end: Int) -> Bool {
    guard leftBoundary(text, at: start) else { return false }
    guard end < text.count else { return true }
    let next = scalar(at: end, in: text)
    if continuesWord(next) || next == "(" { return false }
    if next == ".", end + 1 < text.count {
      let after = scalar(at: end + 1, in: text)
      if isLetterOrNumber(after) || after == "_" || after == "-" { return false }
    }
    return true
  }

  private static func leftBoundary(_ text: [UInt16], at start: Int) -> Bool {
    guard start > 0 else { return true }
    let previous = scalar(before: start, in: text)
    if isLetterOrNumber(previous) || "_./\\-".unicodeScalars.contains(previous) { return false }
    if start >= 2, text[start - 1] == 0x3A, text[start - 2] == 0x3A { return false }
    return true
  }

  private static func continuesWord(_ scalar: Unicode.Scalar) -> Bool {
    isLetterOrNumber(scalar) || "_/\\-".unicodeScalars.contains(scalar)
  }

  private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.isAlphabetic || scalar.properties.numericType != nil
  }

  private static func isLowercaseASCII(_ unit: UInt16) -> Bool { unit >= 0x61 && unit <= 0x7A }

  private static func scalar(at index: Int, in text: [UInt16]) -> Unicode.Scalar {
    let unit = text[index]
    if UTF16.isLeadSurrogate(unit), index + 1 < text.count, UTF16.isTrailSurrogate(text[index + 1]) {
      return Unicode.Scalar(UInt32(0x10000) + (UInt32(unit - 0xD800) << 10) + UInt32(text[index + 1] - 0xDC00)) ?? " "
    }
    return Unicode.Scalar(unit) ?? " "
  }

  private static func scalar(before index: Int, in text: [UInt16]) -> Unicode.Scalar {
    let unit = text[index - 1]
    if UTF16.isTrailSurrogate(unit), index >= 2, UTF16.isLeadSurrogate(text[index - 2]) {
      return scalar(at: index - 2, in: text)
    }
    return Unicode.Scalar(unit) ?? " "
  }
}

nonisolated enum MagicKeywordProse {
  private static let space: UInt16 = 0x20
  private static let newline: UInt16 = 0x0A
  private static let backtick: UInt16 = 0x60
  private static let tilde: UInt16 = 0x7E
  private static let less: UInt16 = 0x3C
  private static let greater: UInt16 = 0x3E
  private static let slash: UInt16 = 0x2F

  static func mask(_ text: [UInt16]) -> [UInt16] {
    guard text.contains(backtick) || text.contains(less) || text.contains(tilde) else { return text }
    let n = text.count
    var masked = [Bool](repeating: false, count: n)

    var fence: (char: UInt16, length: Int)?
    var lineStart = 0
    while lineStart <= n {
      var lineEnd = lineStart
      while lineEnd < n, text[lineEnd] != newline { lineEnd += 1 }
      if let open = fence {
        for p in lineStart..<lineEnd { masked[p] = true }
        if closesFence(text, lineStart, lineEnd, open.char, open.length) { fence = nil }
      } else if let open = openingFence(text, lineStart, lineEnd) {
        fence = open
        for p in lineStart..<lineEnd { masked[p] = true }
      }
      if lineEnd == n { break }
      lineStart = lineEnd + 1
    }

    var i = 0
    while i < n {
      if masked[i] { i += 1; continue }
      if text[i] == backtick {
        let runEnd = backtickRunEnd(text, i)
        if let close = backtickClose(text, from: runEnd, length: runEnd - i, masked: masked) {
          for p in i..<close { masked[p] = true }
          i = close
        } else {
          i = runEnd
        }
        continue
      }
      if text[i] == less {
        let end = maskTag(text, at: i, masked: &masked)
        i = end > i ? end : i + 1
        continue
      }
      i += 1
    }

    var prose = text
    for p in 0..<n where masked[p] && prose[p] != newline { prose[p] = space }
    return prose
  }

  private static func fenceMarker(_ text: [UInt16], _ start: Int, _ end: Int) -> (indent: Int, char: UInt16, length: Int)? {
    var p = start
    while p < end, p - start < 3, text[p] == space { p += 1 }
    guard p < end, text[p] == backtick || text[p] == tilde else { return nil }
    let char = text[p]
    var q = p
    while q < end, text[q] == char { q += 1 }
    guard q - p >= 3 else { return nil }
    return (p - start, char, q - p)
  }

  private static func openingFence(_ text: [UInt16], _ start: Int, _ end: Int) -> (char: UInt16, length: Int)? {
    guard let marker = fenceMarker(text, start, end) else { return nil }
    let rest = start + marker.indent + marker.length
    if marker.char == backtick, text[rest..<end].contains(backtick) { return nil }
    return (marker.char, marker.length)
  }

  private static func closesFence(_ text: [UInt16], _ start: Int, _ end: Int, _ char: UInt16, _ length: Int) -> Bool {
    guard let marker = fenceMarker(text, start, end), marker.char == char, marker.length >= length else { return false }
    let rest = start + marker.indent + marker.length
    return text[rest..<end].allSatisfy { $0 == space || $0 == 0x09 || $0 == 0x0D }
  }

  private static func backtickRunEnd(_ text: [UInt16], _ start: Int) -> Int {
    var j = start
    while j < text.count, text[j] == backtick { j += 1 }
    return j
  }

  private static func backtickClose(_ text: [UInt16], from: Int, length: Int, masked: [Bool]) -> Int? {
    var k = from
    while k < text.count {
      if masked[k] { k += 1; continue }
      if text[k] == backtick {
        let end = backtickRunEnd(text, k)
        if end - k == length { return end }
        k = end
        continue
      }
      k += 1
    }
    return nil
  }

  private static func isTagStart(_ unit: UInt16) -> Bool {
    (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
  }

  private static func isTagChar(_ unit: UInt16) -> Bool {
    isTagStart(unit) || (unit >= 0x30 && unit <= 0x39) || unit == 0x2D
  }

  private static func tagName(_ text: [UInt16], at start: Int) -> Range<Int>? {
    guard start < text.count, isTagStart(text[start]) else { return nil }
    var end = start + 1
    while end < text.count, isTagChar(text[end]) { end += 1 }
    return start..<end
  }

  private static func tagEnd(_ text: [UInt16], from start: Int) -> Int? {
    var quote: UInt16?
    var k = start
    while k < text.count {
      let unit = text[k]
      if let open = quote {
        if unit == open { quote = nil }
      } else if unit == 0x22 || unit == 0x27 {
        quote = unit
      } else if unit == greater {
        return k
      } else if unit == less {
        return nil
      }
      k += 1
    }
    return nil
  }

  private static func lowered(_ text: [UInt16], _ range: Range<Int>) -> [UInt16] {
    text[range].map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }
  }

  private static func matchingClose(_ text: [UInt16], from start: Int, name: [UInt16], masked: [Bool]) -> Int? {
    var depth = 1
    var k = start
    while k < text.count {
      if masked[k] || text[k] != less { k += 1; continue }
      var m = k + 1
      var isClose = false
      if m < text.count, text[m] == slash { isClose = true; m += 1 }
      guard let nameRange = tagName(text, at: m), let gt = tagEnd(text, from: nameRange.upperBound) else {
        k += 1
        continue
      }
      if lowered(text, nameRange) == name {
        if isClose {
          depth -= 1
          if depth == 0 { return gt + 1 }
        } else if text[gt - 1] != slash {
          depth += 1
        }
      }
      k = gt + 1
    }
    return nil
  }

  private static func maskTag(_ text: [UInt16], at i: Int, masked: inout [Bool]) -> Int {
    let n = text.count
    let comment = Array("<!--".utf16)
    if i + comment.count <= n, text[i..<(i + comment.count)].elementsEqual(comment) {
      var stop = n
      var k = i + comment.count
      while k + 2 < n {
        if text[k] == 0x2D, text[k + 1] == 0x2D, text[k + 2] == greater { stop = k + 3; break }
        k += 1
      }
      for p in i..<stop { masked[p] = true }
      return stop
    }
    var j = i + 1
    var closing = false
    if j < n, text[j] == slash { closing = true; j += 1 }
    guard let nameRange = tagName(text, at: j), let gt = tagEnd(text, from: nameRange.upperBound) else { return i }
    let end = gt + 1
    for p in i..<end { masked[p] = true }
    if closing || text[gt - 1] == slash { return end }
    guard let close = matchingClose(text, from: end, name: lowered(text, nameRange), masked: masked) else { return end }
    for p in end..<close { masked[p] = true }
    return close
  }
}

final class MagicKeywordInputController: NSObject {
  private weak var textView: UITextView?
  private var prose: [UInt16] = []
  private var scannedText: String?
  private var matches: [MagicKeywordMatch] = []
  private var paintedRanges: [NSRange] = []
  private var palettes: [String: [UIColor]] = [:]
  private var paletteIsDark: Bool?
  private var displayLink: CADisplayLink?
  private var paintedFrame: [Int] = []
  private var glowOnScreen = false
  private weak var observedWindow: UIWindow?
  private var visibility: ViewVisibilityObserver?
  private var sceneIsActive = false
  private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
  private var completion: MagicKeywordCompletion?
  private let ghost = MagicKeywordGhostButton(type: .custom)
  private let center: NotificationCenter = .default
  private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

  init(textView: UITextView) {
    self.textView = textView
    super.init()
    ghost.alpha = 0
    ghost.isHidden = true
    ghost.addTarget(self, action: #selector(acceptCompletion), for: .touchUpInside)
    observe()
  }

  nonisolated deinit {
    for observer in observers { center.removeObserver(observer) }
  }

  private func observe() {
    observers = [UIScene.willDeactivateNotification, UIScene.didActivateNotification].map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        let object = (note.object as AnyObject?).map(ObjectIdentifier.init)
        MainActor.assumeIsolated {
          self?.sceneActivationChanged(object: object, active: name == UIScene.didActivateNotification)
        }
      }
    }
    observers += [UIAccessibility.reduceMotionStatusDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange].map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.motionPreferenceChanged() }
      }
    }
  }

  private func sceneActivationChanged(object: ObjectIdentifier?, active: Bool) {
    guard let scene = textView?.window?.windowScene, object == ObjectIdentifier(scene), sceneIsActive != active else { return }
    sceneIsActive = active
    updateAnimation()
  }

  private func motionPreferenceChanged() {
    lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    let wasAnimating = displayLink != nil
    updateAnimation()
    if !wasAnimating, displayLink == nil, !matches.isEmpty { paint(phase: currentPhase()) }
  }

  func refresh() {
    guard let textView else { return }
    let text = textView.text ?? ""
    if text.utf16.count > MagicKeywordScanner.maximumLength {
      scannedText = nil
      matches = []
      clearPaint()
      updateAnimation()
      hideGhost()
      return
    }
    if text != scannedText {
      scannedText = text
      prose = MagicKeywordProse.mask(Array(text.utf16))
      matches = MagicKeywordScanner.matches(in: prose)
    }
    paint(phase: currentPhase())
    updateAnimation()
    updateGhost()
  }

  func layout() {
    if let link = displayLink, link.isPaused, glowAnimates, let textView,
       isOnScreen(rects(for: visibleMatches(in: textView).map(\.range), in: textView), in: textView) {
      link.isPaused = false
    }
    guard completion != nil else { return }
    positionGhost()
  }

  private var motionAllowed: Bool {
    !lowPower && !UIAccessibility.isReduceMotionEnabled
  }

  private var glowAnimates: Bool {
    guard let textView, !matches.isEmpty, textView.window != nil, sceneIsActive, motionAllowed else { return false }
    return ViewVisibilityObserver.isShown(textView)
  }

  private func currentPhase() -> Double {
    guard motionAllowed else { return 0 }
    return (CACurrentMediaTime() / MagicKeyword.sweepDuration).truncatingRemainder(dividingBy: 1)
  }

  private func palette(for keyword: MagicKeyword, dark: Bool) -> [UIColor] {
    if paletteIsDark != dark {
      palettes = [:]
      paletteIsDark = dark
    }
    if let cached = palettes[keyword.word] { return cached }
    let stops = keyword.stops(dark: dark)
    palettes[keyword.word] = stops
    return stops
  }

  private func markedRange(in textView: UITextView) -> NSRange? {
    guard let marked = textView.markedTextRange else { return nil }
    let location = textView.offset(from: textView.beginningOfDocument, to: marked.start)
    return NSRange(location: location, length: textView.offset(from: marked.start, to: marked.end))
  }

  private func visibleMatches(in textView: UITextView) -> [MagicKeywordMatch] {
    let marked = markedRange(in: textView)
    return matches.filter { match in
      guard let marked else { return true }
      return NSIntersectionRange(match.range, marked).length == 0
    }
  }

  private func paint(phase: Double, skipsUnchanged: Bool = false) {
    guard let textView, let layoutManager = textView.textLayoutManager,
          let content = layoutManager.textContentManager else {
      glowOnScreen = false
      return
    }
    let visible = visibleMatches(in: textView)
    let dark = textView.traitCollection.userInterfaceStyle != .light
    var frame: [Int] = [dark ? 1 : 0]
    var indices: [[Int]] = []
    for match in visible {
      let length = match.range.length
      let stopCount = MagicKeyword.stopCount
      let letters = (0..<length).map { offset in
        let position = (Double(offset) / Double(length) + phase).truncatingRemainder(dividingBy: 1)
        return Int(position * Double(stopCount)) % stopCount
      }
      indices.append(letters)
      frame += [match.range.location, length] + letters
    }
    if skipsUnchanged, !visible.isEmpty, frame == paintedFrame { return }
    clearPaint()
    guard !visible.isEmpty else {
      glowOnScreen = false
      return
    }
    for (match, letters) in zip(visible, indices) {
      let stops = palette(for: match.keyword, dark: dark)
      for (offset, index) in letters.enumerated() {
        let color = stops[index % stops.count]
        guard let range = textRange(NSRange(location: match.range.location + offset, length: 1), in: content) else { continue }
        layoutManager.addRenderingAttribute(.foregroundColor, value: color, for: range)
      }
    }
    paintedRanges = visible.map(\.range)
    paintedFrame = frame
    let dirty = rects(for: paintedRanges, in: textView)
    glowOnScreen = isOnScreen(dirty, in: textView)
    guard !dirty.isEmpty else { return }
    markDirty(below: textView, in: textView, rects: dirty)
  }

  private func rects(for ranges: [NSRange], in textView: UITextView) -> [CGRect] {
    var found: [CGRect] = []
    for range in ranges {
      guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
            let end = textView.position(from: start, offset: range.length),
            let textRange = textView.textRange(from: start, to: end) else { continue }
      found += textView.selectionRects(for: textRange).map(\.rect).filter { !$0.isEmpty }
    }
    return found
  }

  private func isOnScreen(_ rects: [CGRect], in textView: UITextView) -> Bool {
    rects.isEmpty || rects.contains { $0.intersects(textView.bounds) }
  }

  private func markDirty(below root: UIView, in textView: UITextView, rects: [CGRect]) {
    for view in root.subviews where view !== ghost && !(view is UIImageView) && !view.isHidden {
      let frame = view.convert(view.bounds, to: textView)
      guard rects.contains(where: { $0.intersects(frame) }) else { continue }
      view.setNeedsDisplay()
      markDirty(below: view, in: textView, rects: rects)
    }
  }

  private func clearPaint() {
    paintedFrame = []
    guard !paintedRanges.isEmpty else { return }
    defer { paintedRanges = [] }
    guard let textView, let layoutManager = textView.textLayoutManager,
          let content = layoutManager.textContentManager else { return }
    let length = textView.textStorage.length
    for painted in paintedRanges {
      let clamped = NSIntersectionRange(painted, NSRange(location: 0, length: length))
      guard clamped.length > 0, let range = textRange(clamped, in: content) else { continue }
      layoutManager.removeRenderingAttribute(.foregroundColor, for: range)
    }
  }

  private func textRange(_ range: NSRange, in content: NSTextContentManager) -> NSTextRange? {
    guard let start = content.location(content.documentRange.location, offsetBy: range.location),
          let end = content.location(start, offsetBy: range.length) else { return nil }
    return NSTextRange(location: start, end: end)
  }

  private func trackHost() {
    guard let textView else { return }
    let window = textView.window
    let watches = !matches.isEmpty && window != nil && motionAllowed
    if window !== observedWindow {
      observedWindow = window
      sceneIsActive = window?.windowScene?.activationState == .foregroundActive
      if watches { visibility?.observe(textView) }
    }
    if !watches {
      visibility = nil
    } else if visibility == nil {
      let observer = ViewVisibilityObserver { [weak self] in self?.updateAnimation() }
      observer.observe(textView)
      visibility = observer
    }
  }

  private func updateAnimation() {
    trackHost()
    if glowAnimates {
      if displayLink == nil {
        let link = CADisplayLink(target: MagicKeywordDisplayLinkTarget(self), selector: #selector(MagicKeywordDisplayLinkTarget.step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
      }
      displayLink?.isPaused = !glowOnScreen
    } else if let link = displayLink {
      link.invalidate()
      displayLink = nil
      paint(phase: currentPhase())
    }
  }

  fileprivate func step() {
    guard glowAnimates else { return updateAnimation() }
    paint(phase: currentPhase(), skipsUnchanged: true)
    if !glowOnScreen { displayLink?.isPaused = true }
  }

  private func updateGhost() {
    guard let textView, textView.isFirstResponder, textView.markedTextRange == nil, textView.selectedRange.length == 0,
          let next = MagicKeywordScanner.completion(in: prose, caret: textView.selectedRange.location) else {
      return hideGhost()
    }
    let changed = next != completion
    completion = next
    if changed {
      let dark = textView.traitCollection.userInterfaceStyle != .light
      let color = palette(for: next.keyword, dark: dark)[MagicKeyword.stopCount / 2]
      ghost.configure(suffix: next.suffix, font: textView.font ?? .preferredFont(forTextStyle: .body), color: color)
      ghost.accessibilityLabel = next.keyword.word
    }
    if ghost.superview !== textView { textView.addSubview(ghost) }
    positionGhost()
  }

  private func positionGhost() {
    guard let textView, let next = completion,
          let caretPosition = textView.position(from: textView.beginningOfDocument, offset: next.caret) else {
      return hideGhost()
    }
    let caret = textView.caretRect(for: caretPosition)
    let size = ghost.intrinsicContentSize
    let frame = CGRect(x: caret.maxX + 1, y: caret.midY - size.height / 2, width: size.width, height: size.height)
    guard caret.width > 0 || caret.height > 0,
          frame.maxX <= textView.bounds.maxX - textView.textContainerInset.right else {
      return fadeGhost(visible: false)
    }
    ghost.frame = frame
    fadeGhost(visible: true)
  }

  private func hideGhost() {
    completion = nil
    fadeGhost(visible: false)
  }

  private func fadeGhost(visible: Bool) {
    let target: CGFloat = visible ? 1 : 0
    guard ghost.alpha != target || ghost.isHidden == visible else { return }
    if visible { ghost.isHidden = false }
    let duration = UIAccessibility.isReduceMotionEnabled ? 0 : 0.18
    UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
      self.ghost.alpha = target
    } completion: { _ in
      if self.ghost.alpha == 0 { self.ghost.isHidden = true }
    }
  }

  @objc private func acceptCompletion() {
    guard let textView, let pending = completion else { return }
    hideGhost()
    textView.selectedRange = NSRange(location: pending.caret, length: 0)
    textView.insertText(pending.suffix + " ")
  }
}

private final class MagicKeywordDisplayLinkTarget: NSObject {
  weak var controller: MagicKeywordInputController?

  init(_ controller: MagicKeywordInputController) {
    self.controller = controller
  }

  @objc func step(_ link: CADisplayLink) {
    guard let controller else { return link.invalidate() }
    if PerfRecording.isOn { PerfRecording.displayLinkTick(link, source: "MagicKeywords") }
    controller.step()
  }
}

final class MagicKeywordGhostButton: UIButton {
  func configure(suffix: String, font: UIFont, color: UIColor) {
    setAttributedTitle(
      NSAttributedString(string: suffix, attributes: [.font: font, .foregroundColor: color.withAlphaComponent(0.6)]),
      for: .normal
    )
    setAttributedTitle(
      NSAttributedString(string: suffix, attributes: [.font: font, .foregroundColor: color]),
      for: .highlighted
    )
    accessibilityHint = "Completes the keyword"
    invalidateIntrinsicContentSize()
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    bounds.insetBy(dx: -10, dy: -10).contains(point)
  }
}
