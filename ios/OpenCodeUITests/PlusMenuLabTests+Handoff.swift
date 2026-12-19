import XCTest

extension PlusMenuLabTests {
  /// The UIKit pill's Add must keep the picks, not let the sheet's backdrop
  /// dismiss first and clear them (phone, Oct 21).
  func addTwoPhotosWithThePill() async throws {
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    try await openMenu()
    try await openPhotoSheet(timeout: 3)
    tapPickerItem(2)
    tapPickerItem(3)
    XCTAssertTrue(attachment(1).waitForExistence(timeout: 8), "Picks attach as they're made")
    let add = app.buttons["plus-photo-add"]
    try await waitUntil(timeout: 3) { add.exists && add.label == "Add 2 Photos" }
    try await waitUntilStill([add])
    tap(add)
    try await waitUntil(timeout: 4) { !self.grid.exists }
    XCTAssertTrue(attachment(1).exists, "Add left no attachments")
  }

  /// Continuation of the interaction recording with two attachments already in
  /// the composer: one more pick, then Add.
  func recordAddWithExistingAttachments(
    capture: (String) -> Void,
    settle: () async throws -> Void
  ) async throws {
    try await openMenu()
    try await openPhotoSheet()
    try await settle()
    tapPickerItem(3)
    XCTAssertTrue(attachment(2).waitForExistence(timeout: 8))
    try await settle()
    capture("add-existing")
    try await markSyncPoint()
    tap(app.buttons["plus-photo-add"])
    try await Task.sleep(for: .seconds(3 / LabCompare.configuredTimeScale))
    capture("stop")
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(attachment(2).exists)
  }

  /// Kit's Oct 23 capture: Photos and Back, twice, with no keyboard. Back's
  /// hand-off stacked the sheet's glass under the menu's (a brighter flash).
  func testComparePhotoBackToggle() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Manual comparison capture") }
    try await start(appearance: LabCompare.appearance ?? "dark")
    try await waitUntilStill([composer])
    try await openMenu()
    try await waitUntilStill([menu])
    for _ in 0..<2 {
      try await markSyncPoint()
      tap(app.buttons["Photos"])
      XCTAssertTrue(grid.waitForExistence(timeout: 5))
      try await waitUntilStill([grid])
      try await markSyncPoint()
      tap(app.buttons["plus-photo-back"])
      XCTAssertTrue(menu.waitForExistence(timeout: 5))
      try await waitUntilStill([menu])
    }
    try await markSyncEnd()
  }
}
