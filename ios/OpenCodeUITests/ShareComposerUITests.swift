import Foundation
import XCTest

/// The share sheet (OC-218), from Safari: share the lab's page to OpenCode,
/// which opens with it in the New Session composer, then Send to moves it
/// into a session's draft. Needs the App Group, so a simulator build that
/// keeps the entitlements (Xcode's default; not `CODE_SIGNING_ALLOWED=NO`).
@MainActor
final class ShareComposerUITests: SessionLabUITestCase {
  private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")

  private func attach(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Opens the lab's session (so the app publishes it to the share sheet),
  /// leaves the app, and shares the lab's article from Safari to OpenCode.
  private func shareArticleToOpenCode() async throws {
    try await start(mode: "browser")
    try await Task.sleep(for: .seconds(2))
    // Both recordings line up on a touch the app sees: a tap on the transcript.
    try await markSyncPoint()
    transcriptList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
    try await Task.sleep(for: .seconds(1.5))
    XCUIDevice.shared.press(.home)
    try await Task.sleep(for: .seconds(1))

    safari.open(URL(string: "\(serverURL)/lab/page/article")!)
    XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10))
    try await Task.sleep(for: .seconds(2))
    for label in ["Continue", "Not Now", "Close"] where safari.buttons[label].exists {
      safari.buttons[label].tap()
    }
    try await openShareSheet()
    let openCode = shareSheetApp("OpenCode")
    XCTAssertTrue(openCode.waitForExistence(timeout: 8), "OpenCode is in the share sheet")
    openCode.tap()
  }

  private func openShareSheet() async throws {
    let share = safari.buttons["Share"]
    if share.waitForExistence(timeout: 3), share.isHittable {
      share.tap()
      return
    }
    // iOS 26 Safari keeps Share in its … menu.
    for label in ["More", "Page Menu", "Show Page Menu", "TabBarItemMoreButton"] {
      let more = safari.buttons[label]
      if more.exists, more.isHittable {
        more.tap()
        break
      }
    }
    let menuShare = safari.buttons["Share"]
    if menuShare.waitForExistence(timeout: 3) {
      menuShare.tap()
    } else {
      attach("safari-no-share")
      XCTFail("Couldn’t find Safari’s Share")
    }
  }

  private func shareSheetApp(_ name: String) -> XCUIElement {
    safari.descendants(matching: .any).matching(NSPredicate(
      format: "label == %@ AND (elementType == %d OR elementType == %d)",
      name, XCUIElement.ElementType.cell.rawValue, XCUIElement.ElementType.button.rawValue
    )).firstMatch
  }

  private var composer: XCUIElement { app.textViews["Message"] }

  private func waitForSharedDraft() async throws {
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "OpenCode opened")
    try await waitUntil(timeout: 10) { (self.composer.value as? String)?.contains("/lab/page/article") == true }
  }

  /// Sharing opens the app straight away: the page's link waits in the New
  /// Session composer with the keyboard up and Send to above it; nothing is sent.
  func testShareOpensTheAppWithSendTo() async throws {
    try await shareArticleToOpenCode()
    try await waitForSharedDraft()
    try await waitUntil(timeout: 5) { self.composer.hasKeyboardFocus }
    let sendTo = app.buttons["send-to"]
    XCTAssertTrue(sendTo.waitForExistence(timeout: 5), "Send to shows above the composer")
    attach("01-new-session-draft")
    let state = try JSONSerialization.jsonObject(with: await fixture(path: "/lab/state")) as? [String: Any]
    XCTAssertEqual((state?["promptPosts"] as? [Any])?.count ?? 0, 0, "Sharing sends nothing")
  }

  /// Send to → a session: that session opens with the link joined to its own
  /// draft and the keyboard up; the New Session draft is left empty.
  func testSendToMovesTheShareIntoTheSessionsDraft() async throws {
    try await shareArticleToOpenCode()
    try await waitForSharedDraft()
    let sendTo = app.buttons["send-to"]
    XCTAssertTrue(sendTo.waitForExistence(timeout: 5))
    tap(sendTo)
    XCTAssertTrue(app.descendants(matching: .any)["send-to-sheet"].waitForExistence(timeout: 5), "The Send to sheet opens")
    XCTAssertTrue(app.descendants(matching: .any)["send-to-preview"].exists, "It shows what will move")
    attach("02-send-to-sheet")
    let row = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'send-to-row-'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5), "Sessions are listed")
    tap(row)
    try await waitUntil(timeout: 10) { !self.app.descendants(matching: .any)["send-to-sheet"].exists }
    try await waitUntil(timeout: 10) { (self.composer.value as? String)?.contains("/lab/page/article") == true }
    try await waitUntil(timeout: 5) { self.composer.hasKeyboardFocus }
    XCTAssertFalse(app.buttons["send-to"].exists, "A session's own draft offers no Send to")
    attach("03-session-draft")
    let state = try JSONSerialization.jsonObject(with: await fixture(path: "/lab/state")) as? [String: Any]
    XCTAssertEqual((state?["promptPosts"] as? [Any])?.count ?? 0, 0, "Send to sends nothing")
    try await markSyncEnd()
  }
}

private extension XCUIElement {
  var hasKeyboardFocus: Bool { (value(forKey: "hasKeyboardFocus") as? Bool) ?? false }
}
