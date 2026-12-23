import XCTest

/// The session list at rest with tuning off, for `scripts/lab-compare.sh`'s
/// two builds: each side's result bundle keeps a still (`shipped-<appearance>`),
/// so the shipped build and this one can be compared pixel for pixel. The
/// baseline is D-66's Sidebar Grey: a change that isn't a new sidebar look
/// leaves this still identical to the base build's.
@MainActor
final class DrawerStyleCompareTests: SessionLabUITestCase {
  override func setUp() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Recorded by scripts/lab-compare.sh") }
    try await super.setUp()
  }

  func testShippedListAtRest() async throws {
    try await start(mode: "intro")
    _ = try await fixture(path: "/lab/other-session", body: ["action": "unread", "count": 7])
    _ = try await fixture(path: "/lab/other-session", body: ["action": "unread", "count": 3])
    _ = try await fixture(path: "/lab/other-session", body: ["action": "input"])
    try await markSyncPoint()
    tap(button("Open sessions"))
    let catchUp = app.buttons["drawer-catch-up"]
    XCTAssertTrue(catchUp.waitForExistence(timeout: 8))
    let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'drawer-session-row-' AND label BEGINSWITH %@", "Background check 5")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    // Pinned as well as Recents.
    row.press(forDuration: 1.0)
    let pin = app.buttons["Pin"]
    XCTAssertTrue(pin.waitForExistence(timeout: 4))
    tap(pin)
    XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout: 4))
    try await waitUntilStill([catchUp, row])
    try await Task.sleep(for: .seconds(1.5))
    // Each side's result bundle keeps its own still.
    let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
    attachment.name = "shipped-\(LabCompare.appearance ?? "dark")"
    attachment.lifetime = .keepAlways
    add(attachment)
    try await Task.sleep(for: .seconds(1))
    try await markSyncEnd()
  }
}
