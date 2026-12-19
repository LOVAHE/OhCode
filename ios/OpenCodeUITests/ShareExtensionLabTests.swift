import XCTest

/// Lab-only: publishes share targets from the app, shares the newest Photos
/// screenshot through the OpenCode share extension, which opens the app with
/// it in the New Session composer, then opens Send to.
/// Needs `scripts/session-lab.py serve`, a screenshot added with
/// `simctl addmedia`, and an ad-hoc signed build so the App Group entitlement
/// is present. See README.md.
@MainActor
final class ShareExtensionLabTests: XCTestCase {
  private let environment = ProcessInfo.processInfo.environment
  private var output: String { environment["SHARE_LAB_OUTPUT"] ?? NSTemporaryDirectory() }
  private var style: String { environment["SHARE_LAB_STYLE"] ?? "light" }

  private func capture(_ name: String) {
    let data = XCUIScreen.main.screenshot().pngRepresentation
    try? data.write(to: URL(fileURLWithPath: "\(output)/\(style)-\(name).png"))
  }

  func testShareScreenshotIntoNewSessionComposer() throws {
    guard let serverURL = environment["SHARE_LAB_SERVER_URL"] else {
      throw XCTSkip("Set SHARE_LAB_SERVER_URL to a running session lab")
    }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment = ["OPENCODE_PASSWORD": "", "OPENCODE_LAB_SERVER_URL": serverURL]
    app.launch()
    XCTAssertTrue(app.buttons["Open sessions"].waitForExistence(timeout: 20))
    sleep(2)
    // Leaving the app publishes the sessions the share sheet offers.
    XCUIDevice.shared.press(.home)
    sleep(1)

    let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
    photos.launch()
    for label in ["Continue", "Not Now", "OK"] where photos.buttons[label].waitForExistence(timeout: 2) {
      photos.buttons[label].tap()
    }
    let share = photos.buttons["Share"]
    if !share.waitForExistence(timeout: 2) {
      let photo = photos.images.matching(NSPredicate(format: "label BEGINSWITH 'Screenshot'")).firstMatch
      XCTAssertTrue(photo.waitForExistence(timeout: 5))
      photo.tapDrawn()
    }
    XCTAssertTrue(share.waitForExistence(timeout: 5))
    share.tap()
    let openCode = photos.cells["OpenCode"].exists ? photos.cells["OpenCode"] : photos.buttons["OpenCode"]
    XCTAssertTrue(openCode.waitForExistence(timeout: 8))
    openCode.tap()

    sleep(1)
    capture("01-extension")

    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "OpenCode opens on the share")
    sleep(2)
    capture("02-app-composer")
    XCTAssertTrue(app.buttons["send-to"].waitForExistence(timeout: 5))
    app.buttons["send-to"].tapDrawn()
    XCTAssertTrue(app.descendants(matching: .any)["send-to-sheet"].waitForExistence(timeout: 5))
    sleep(1)
    capture("03-send-to")
  }
}
