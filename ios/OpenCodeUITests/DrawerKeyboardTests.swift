import UIKit
import XCTest

@MainActor
final class DrawerKeyboardTests: GauntletUITestCase {
  override var serverURL: String {
    "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["GAUNTLET_PORT"] ?? "4120")
  }
  override var additionalLaunchArguments: [String] {
    interfaceStyleArguments(ProcessInfo.processInfo.environment["DRAWER_KEYBOARD_APPEARANCE"] ?? "dark")
      + (reducesMotion ? ["-lab-reduce-motion", "YES"] : [])
  }
  private var reducesMotion = false

  private var keyboard: XCUIElement { app.keyboards.firstMatch }
  private var title: XCUIElement { app.descendants(matching: .any)["session-title"] }

  /// The card's left edge, dragged most of the way across: the drawer opens
  /// under the finger, as a reader swipes it.
  private func swipeDrawerOpen() async throws {
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.4))
    start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.42)), withVelocity: .default, thenHoldForDuration: 0)
    try await waitUntil(timeout: 5) { self.drawerRow(self.id(2)).isHittable }
  }

  private func focusComposer() async throws {
    let message = answerField(named: "Message")
    XCTAssertTrue(message.waitForExistence(timeout: 10))
    tap(message)
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "The composer takes the keyboard")
    try await Task.sleep(for: .milliseconds(900))
  }

  func testTheKeysSlideWithTheCard() async throws {
    try await connect(mode: "scenario", waitFor: "Investigate slow startup")
    tap(drawerRow(id(1)))
    XCTAssertTrue(button("Open sessions").waitForExistence(timeout: 5))
    try await Task.sleep(for: .milliseconds(800))
    try await focusComposer()
    let keys = keyboard.frame
    let before = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)

    point(0.06, 0.4).press(forDuration: 0.05, thenDragTo: point(0.85, 0.42), withVelocity: 180, thenHoldForDuration: 0.2)
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertFalse(app.buttons["Close session list"].exists, "Swiping does not open the drawer while the keyboard is visible")
    XCTAssertFalse(drawerRow(id(2)).isHittable, "The drawer stays shut while the keyboard is visible")
    XCTAssertTrue(keyboard.exists, "Blocked swipe leaves the keyboard visible")
    let blocked = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
    attach(blocked, "blocked-swipe-keys")
    let unmoved = try keysShift(from: before, to: blocked, keys: keys)
    XCTAssertEqual(unmoved.shift, 0, accuracy: 2, "Blocked swipe leaves the keys in place")

    button("Open sessions").tap()
    try await waitUntil(timeout: 5) { self.drawerRow(self.id(2)).isHittable }
    try await waitUntil(timeout: 5) { !self.keyboard.exists }
    XCTAssertTrue(app.buttons["Close session list"].exists)
    XCTAssertTrue(app.buttons["New Session"].isHittable, "Drawer controls stay hittable once the keyboard dismisses")
    attach(try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage), "open-keyboard-dismissed")

    tap(app.buttons["Close session list"])
    try await waitUntil(timeout: 5) { !self.app.buttons["Close session list"].exists && self.button("Open sessions").exists }
    try await Task.sleep(for: .milliseconds(800))
    XCTAssertFalse(keyboard.exists, "Closing the drawer does not automatically restore the keyboard")

    try await swipeDrawerOpen()
    XCTAssertFalse(keyboard.exists)
    point(0.95, 0.3).press(forDuration: 0.02, thenDragTo: point(0.25, 0.32), withVelocity: 180, thenHoldForDuration: 0)
    try await waitUntil(timeout: 5) { !self.app.buttons["Close session list"].exists && self.button("Open sessions").exists }
    XCTAssertFalse(keyboard.exists)

    try await focusComposer()
    let back = try keysShift(from: before, to: XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage), keys: keys)
    XCTAssertEqual(back.shift, 0, accuracy: 2, "Manually focusing the composer brings the keys up in place")

    button("Open sessions").tap()
    try await waitUntil(timeout: 5) { self.drawerRow(self.id(2)).isHittable && !self.keyboard.exists }
    let newSession = app.buttons["New Session"]
    tap(newSession)
    try await waitUntil(timeout: 5) { !self.app.buttons["Close session list"].exists }
    try await Task.sleep(for: .milliseconds(1_000))
    XCTAssertFalse(keyboard.exists, "A new session opens with the keyboard down")
  }

  private func attach(_ image: CGImage, _ name: String) {
    let attachment = XCTAttachment(image: UIImage(cgImage: image))
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// How far right the keys moved between two screenshots: the shift (in
  /// points) at which a band across the top rows of keys matches best, and
  /// how far apart they are there: the mean difference of their luminance,
  /// each side normalized, so the keys still match under the card's dim.
  private func keysShift(from first: CGImage, to second: CGImage, keys: CGRect) throws -> (shift: CGFloat, difference: Double) {
    let band = CGRect(x: keys.minX, y: keys.minY + keys.height * 0.18, width: keys.width, height: keys.height * 0.3).integral
    let width = Int(band.width), height = Int(band.height)
    let a = try luminance(first, in: band), b = try luminance(second, in: band)
    var best = (shift: CGFloat(0), difference: Double.infinity)
    for shift in 0...(width - 60) {
      let columns = width - shift
      var left: [Double] = [], right: [Double] = []
      left.reserveCapacity(columns * height)
      right.reserveCapacity(columns * height)
      for row in 0..<height {
        for column in 0..<columns {
          left.append(a[row * width + column])
          right.append(b[row * width + column + shift])
        }
      }
      let difference = zip(normalized(left), normalized(right)).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(left.count)
      if difference < best.difference { best = (CGFloat(shift), difference) }
    }
    return best
  }

  private func normalized(_ values: [Double]) -> [Double] {
    let mean = values.reduce(0, +) / Double(values.count)
    let deviation = max(spread(values), 1e-6)
    return values.map { ($0 - mean) / deviation }
  }

  /// The standard deviation of `values`: how much contrast a region has.
  private func spread(_ values: [Double]) -> Double {
    let mean = values.reduce(0, +) / Double(values.count)
    return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
  }

  /// Luminance (0–255) of `rect` (points), one value per point.
  private func luminance(_ image: CGImage, in rect: CGRect, resolution: CGFloat = 1) throws -> [Double] {
    let rect = rect.integral
    let width = Int(rect.width * resolution), height = Int(max(1, rect.height * resolution))
    let scale = CGFloat(image.width) / app.frame.width
    let crop = try XCTUnwrap(image.cropping(to: CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral))
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { buffer in
      CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )?.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return stride(from: 0, to: bytes.count, by: 4).map {
      0.2126 * Double(bytes[$0]) + 0.7152 * Double(bytes[$0 + 1]) + 0.0722 * Double(bytes[$0 + 2])
    }
  }

  private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
    app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
  }

  func testSettingsOverTheSwipedOpenDrawerHidesTheKeyboard() async throws {
    try await connect(mode: "scenario", waitFor: "Investigate slow startup")
    tap(drawerRow(id(1)))
    XCTAssertTrue(button("Open sessions").waitForExistence(timeout: 5))
    try await Task.sleep(for: .milliseconds(800))

    for flick in [false, true] {
      let what = flick ? "Flicked" : "Dragged"
      try await focusComposer()
      try await markSyncPoint()
      let start = point(0.06, 0.4), end = point(flick ? 0.5 : 0.85, 0.42)
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: flick ? .fast : 220, thenHoldForDuration: 0)
      try await Task.sleep(for: .milliseconds(400))
      if !LabCompare.isRecording {
        XCTAssertFalse(app.buttons["Close session list"].exists, "\(what), swiping stays blocked while the keyboard is up")
        XCTAssertTrue(keyboard.exists, "\(what), blocked swipe keeps the keyboard up")
      }
      if !app.buttons["Close session list"].exists {
        button("Open sessions").tap()
      }
      try await waitUntil(timeout: 5) { self.drawerRow(self.id(2)).isHittable }
      if !LabCompare.isRecording {
        try await waitUntil(timeout: 5) { !self.keyboard.exists }
      }
      try await Task.sleep(for: .milliseconds(400))

      try await markSyncPoint()
      let settings = app.buttons["Settings"]
      XCTAssertTrue(settings.waitForExistence(timeout: 5))
      if !LabCompare.isRecording {
        XCTAssertTrue(settings.isHittable, "\(what), Settings is directly hittable once the keyboard dismisses")
      }
      settings.tapDrawn()
      XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5), "Settings opens")
      try await Task.sleep(for: .milliseconds(1_200))
      capture("settings-keyboard-\(flick ? "flick" : "drag")")
      if !LabCompare.isRecording {
        XCTAssertEqual(app.keyboards.count, 0, "\(what), Settings shows no keyboard")
      }

      try await markSyncPoint()
      tap(app.buttons["Back"])
      try await waitUntil(timeout: 5) { self.drawerRow(self.id(2)).isHittable }
      try await Task.sleep(for: .milliseconds(800))
      if !LabCompare.isRecording {
        XCTAssertEqual(app.keyboards.count, 0, "\(what), back on the drawer the keyboard stays down")
      }
      tap(app.buttons["Close session list"])
      try await Task.sleep(for: .milliseconds(1_000))
      if !LabCompare.isRecording {
        XCTAssertEqual(app.keyboards.count, 0, "\(what), after Settings the keyboard waits for the composer")
      }
    }
    try await markSyncEnd()
  }

  func testSwitchingSessionsFromTheDrawerLeavesTheKeyboardDown() async throws {
    try await switchingSessionsLeavesTheKeyboardDown()
  }

  /// Under Reduce Motion the drawer opens and closes without its spring,
  /// and an uncached session's card arrives after the drawer has closed.
  func testSwitchingSessionsUnderReduceMotionLeavesTheKeyboardDown() async throws {
    reducesMotion = true
    try await switchingSessionsLeavesTheKeyboardDown()
  }

  private func switchingSessionsLeavesTheKeyboardDown() async throws {
    try await connect(mode: "scenario", waitFor: "Investigate slow startup")
    tap(drawerRow(id(1)))
    XCTAssertTrue(button("Open sessions").waitForExistence(timeout: 5))
    try await Task.sleep(for: .milliseconds(800))

    try await focusComposer()
    let keys = keyboard.frame
    let before = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
    point(0.06, 0.4).press(forDuration: 0.05, thenDragTo: point(0.85, 0.42), withVelocity: .default, thenHoldForDuration: 0)
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertFalse(app.buttons["Close session list"].exists, "Swiping stays blocked while the keyboard is up")
    XCTAssertTrue(keyboard.exists)

    button("Open sessions").tap()
    try await waitUntil(timeout: 5) { self.drawerRow(self.id(2)).isHittable }
    try await waitUntil(timeout: 5) { !self.keyboard.exists }
    tap(app.buttons["Close session list"])
    try await waitUntil(timeout: 5) { !self.app.buttons["Close session list"].exists && self.button("Open sessions").exists }
    try await Task.sleep(for: .milliseconds(900))
    XCTAssertFalse(keyboard.exists, "Closing onto the same session leaves the keyboard down")

    try await swipeDrawerOpen()
    XCTAssertFalse(keyboard.exists)
    tap(drawerRow(id(2)))
    try await waitUntil(timeout: 5) { self.title.label.contains(Self.gauntletTitles[1]) }
    try await Task.sleep(for: .milliseconds(1_500))
    XCTAssertFalse(keyboard.exists, "Another session opens with the keyboard down")
    capture("switch-keyboard-down\(reducesMotion ? "-reduced-motion" : "")")
    try await focusComposer()
    let shown = try keysShift(from: before, to: XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage), keys: keys)
    XCTAssertEqual(shown.shift, 0, accuracy: 2, "The next keyboard comes up in its place")
  }
}
