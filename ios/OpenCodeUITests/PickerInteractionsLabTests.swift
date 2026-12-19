import Foundation
import XCTest

/// Picker Interactions Lab: the New Plus Menu's photo sheet and the model
/// picker's sheet together. Kit: the photo picker "opens behind" or
/// "doesn't even open". Each path ends with the photo sheet in front,
/// painted and hittable, with no keyboard or model sheet over it.
/// Screenshots land in `.lab-output/picker-interactions/`.
@MainActor
final class PickerInteractionsLabTests: SessionLabUITestCase {

  private var title: XCUIElement { app.buttons["session-title"] }
  private var plus: XCUIElement { app.buttons["attachment-menu-button"] }
  private var menu: XCUIElement { app.descendants(matching: .any)["attachment-menu"] }
  private var grid: XCUIElement { app.descendants(matching: .any)["plus-photo-grid"] }
  private var composer: XCUIElement { app.descendants(matching: .any)["session-composer"] }
  private var modelChip: XCUIElement { app.buttons["composer-model"] }
  private var modelSheet: XCUIElement { app.descendants(matching: .any)["model-list"] }

  /// A tap above the model list, on the dimmed transcript, puts it away.
  private func closeModelList() {
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: 120)).tap()
  }
  private var keyboard: XCUIElement { app.keyboards.firstMatch }
  private var camera: XCUIElement { app.buttons["plus-photo-camera"] }

  private func save(_ name: String) { saveScreen(name, into: "picker-interactions") }

  private func start(appearance: String = "dark") async throws {
    continueAfterFailure = false
    app.terminate()
    try await reset(mode: "markdown")
    _ = try await fixture(path: "/lab/models", body: ["catalog": "picker"])
    launch(arguments: interfaceStyleArguments(appearance) + ["-lab-photo-fixture", "-lab-glass-trace", "-lab-reset-model-preferences"])
    XCTAssertTrue(button("Open sessions").waitForExistence(timeout: 20))
    if !(title.waitForExistence(timeout: 3) && title.label.hasPrefix("Session rendering lab")) {
      let row = drawerRow("ses_approval_root")
      if !row.waitForExistence(timeout: 2) || !row.isHittable {
        try await openDrawer()
      }
      tap(row)
    }
    try await waitUntil(timeout: 10) { self.title.label.hasPrefix("Session rendering lab") }
  }

  private func raiseKeyboard() async throws {
    tap(answerField(named: "Message"))
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
  }

  private func openMenu() async throws {
    tap(plus)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    try await waitUntilStill([menu])
  }

  /// The photo sheet is up, in front, and takes taps.
  private func assertPhotoSheetInFront(_ label: String, file: StaticString = #filePath, line: UInt = #line) async throws {
    XCTAssertTrue(grid.waitForExistence(timeout: 3), "The grid opened (\(label))", file: file, line: line)
    try await waitUntilStill([grid])
    save(label)
    assertSheetRestsOnAnyKeyboard(label, file: file, line: line)
    XCTAssertFalse(modelSheet.exists, "No model sheet over it (\(label))", file: file, line: line)
    XCTAssertTrue(camera.waitForExistence(timeout: 2), "The camera (\(label))", file: file, line: line)
    XCTAssertTrue(camera.isHittable, "The camera takes taps (\(label))", file: file, line: line)
    XCTAssertGreaterThan(try app.inkFraction(in: grid.frame), 0.005, "Painted in front (\(label))", file: file, line: line)
  }

  private func takeCameraPhoto() async throws {
    tap(camera)
    let shutter = app.buttons["Take photo"]
    XCTAssertTrue(shutter.waitForExistence(timeout: 5))
    try await waitUntil(timeout: 5) { shutter.isEnabled }
    tap(shutter)
  }

  private func closePhotoSheet() async throws {
    // A tap above the sheet, on the transcript, puts it away.
    let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    point.tap()
    try await waitUntil(timeout: 3) { !self.grid.exists }
    try await Task.sleep(for: .milliseconds(600))
  }

  /// The model list opened from the chip, then closed with a tap above it.
  private func roundTripModelSheet() async throws {
    XCTAssertTrue(modelChip.waitForExistence(timeout: 5))
    tap(modelChip)
    XCTAssertTrue(modelSheet.waitForExistence(timeout: 5))
    try await Task.sleep(for: .milliseconds(500))
    closeModelList()
    try await waitUntil(timeout: 5) { !self.modelSheet.exists }
  }

  func testPhotosWithTheKeyboardUp() async throws {
    try await start()
    try await raiseKeyboard()
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("keyboard-up")
  }

  func testAllPhotosPresentsSystemPickerAndCancelReturnsToSheet() async throws {
    try await start()
    try await openMenu()
    tap(app.buttons["Photos"])
    XCTAssertTrue(grid.waitForExistence(timeout: 5))
    try await waitUntilStill([grid])
    let before = grid.frame
    tap(app.buttons["plus-photo-all-photos"])
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 8), "Apple’s modal picker presents")
    let collections = app.buttons["Collections"].firstMatch
    XCTAssertTrue(collections.waitForExistence(timeout: 30), "The system picker finishes loading its library and collections")
    save("all-photos-system-picker")
    tap(cancel)
    XCTAssertTrue(app.buttons["plus-photo-all-photos"].waitForExistence(timeout: 5))
    try await waitUntilStill([grid])
    XCTAssertEqual(grid.frame.minY, before.minY, accuracy: 2)
    tap(app.buttons["plus-photo-all-photos"])
    XCTAssertTrue(collections.waitForExistence(timeout: 15))
    let systemPhoto = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
    XCTAssertTrue(systemPhoto.waitForExistence(timeout: 10))
    tap(systemPhoto)
    tap(app.buttons["Add"].firstMatch)
    XCTAssertTrue(app.descendants(matching: .any)["pending-attachment-0"].waitForExistence(timeout: 8))
  }

  func testPhotoSheetRestoresKeyboardAfterTapDragAndAdd() async throws {
    try await start()
    for path in ["tap", "drag", "camera", "system"] {
      try await raiseKeyboard()
      try await openMenu()
      tap(app.buttons["Photos"])
      XCTAssertTrue(grid.waitForExistence(timeout: 5))
      try await waitUntilStill([grid])
      XCTAssertTrue(keyboard.exists, "Photos keep the keyboard (\(path))")
      if path == "system" {
        tap(app.buttons["plus-photo-all-photos"])
        XCTAssertTrue(app.buttons["Collections"].firstMatch.waitForExistence(timeout: 30))
        let systemPhoto = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
        XCTAssertTrue(systemPhoto.waitForExistence(timeout: 10))
        tap(systemPhoto)
        tap(app.buttons["Add"].firstMatch)
      } else if path == "camera" {
        try await takeCameraPhoto()
      } else if path == "drag" {
        let grabber = app.buttons["plus-photo-grabber"]
        let from = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 180)))
      } else {
        // Just above the sheet, which stands taller on the keyboard.
        let top = app.buttons["plus-photo-grabber"].frame.minY
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: grid.frame.midX, dy: top - 16)).tap()
      }
      try await waitUntil(timeout: 5) { !self.grid.exists }
      if path == "tap" {
        // An outside tap dismisses modally and leaves typing as it was
        // (testOutsideDismissalSwallowsHeaderTranscriptAndComposerTaps).
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(keyboard.exists, "The keyboard stays after an outside tap")
        continue
      }
      XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Keyboard returns after \(path)")
    }
    XCTAssertTrue(app.descendants(matching: .any)["pending-attachment-1"].waitForExistence(timeout: 10))
    let remove = app.buttons["remove-pending-attachment-0"]
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    tap(remove)
    // Removing the first of two keeps the second mounted and reindexes its
    // accessibility ID; the next removal retires the whole attachment row.
    try await waitUntil(timeout: 5) { !self.app.descendants(matching: .any)["pending-attachment-1"].exists }
    XCTAssertTrue(app.descendants(matching: .any)["pending-attachment-0"].exists)
    tap(remove)
    try await waitUntil(timeout: 5) { !self.app.descendants(matching: .any)["pending-attachment-0"].exists }
  }

  func testPhotosWithTheKeyboardDown() async throws {
    try await start()
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("keyboard-down")
  }

  func testPhotosAgainAfterClosingIt() async throws {
    try await start()
    try await raiseKeyboard()
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("reopen-1")
    try await closePhotoSheet()
    if !keyboard.exists { try await raiseKeyboard() }
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("reopen-2")
  }

  func testPhotosAfterTheModelSheetWithTheKeyboardUp() async throws {
    try await start()
    try await raiseKeyboard()
    try await roundTripModelSheet()
    try await waitUntil(timeout: 3) { self.keyboard.exists }
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("after-model-sheet-keyboard-up")
  }

  func testPhotosRightAfterTheModelSheet() async throws {
    try await start()
    try await raiseKeyboard()
    XCTAssertTrue(modelChip.waitForExistence(timeout: 5))
    tap(modelChip)
    XCTAssertTrue(modelSheet.waitForExistence(timeout: 5))
    try await Task.sleep(for: .milliseconds(500))
    closeModelList()
    // Straight to +, as the list is still going and the keyboard coming back.
    try await waitUntil(timeout: 3) { self.plus.isHittable }
    tap(plus)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    try await waitUntilStill([menu])
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("right-after-model-sheet")
  }

  func testPhotosInANewSessionDraft() async throws {
    try await start(mode: "markdown", launchArguments: interfaceStyleArguments("dark") + ["-lab-photo-fixture"])
    try await openDrawer()
    tap(button("New Session"))
    let allProjects = app.buttons["All Projects"]
    _ = allProjects.waitForExistence(timeout: 8)
    try await Task.sleep(for: .seconds(1))
    save("draft-start")
    try await openMenu()
    save("draft-menu")
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("draft-keyboard-down")
    try await closePhotoSheet()
    try await raiseKeyboard()
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("draft-keyboard-up")
  }

  /// Photos keep the keyboard (Kit: “Why would it do that?”): the sheet rests on it.
  /// With the keyboard down it runs down to the screen's foot.
  private func assertSheetRestsOnAnyKeyboard(_ label: String, file: StaticString, line: UInt) {
    let back = app.buttons["plus-photo-back"]
    let screen = app.windows.firstMatch.frame
    if keyboard.exists, keyboard.frame.minY < screen.maxY - 120 {
      XCTAssertLessThanOrEqual(back.frame.maxY, keyboard.frame.minY + 2, "The sheet rests on the keys (\(label))", file: file, line: line)
    } else {
      XCTAssertGreaterThan(back.frame.maxY, screen.maxY - 50, "The sheet reaches the foot (\(label))", file: file, line: line)
    }
  }

  func testPhotosAfterBackAndAfterAdding() async throws {
    try await start()
    try await raiseKeyboard()
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("back-1")
    tap(app.buttons["plus-photo-back"])
    try await waitUntil(timeout: 3) { !self.grid.exists }
    try await waitUntil(timeout: 3) { self.menu.isHittable }
    try await waitUntilStill([menu])
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("back-2")
    try await takeCameraPhoto()
    try await waitUntil(timeout: 3) { !self.grid.exists && !self.menu.exists }
    try await waitUntilStill([composer], timeout: 6)
    try await openMenu()
    tap(app.buttons["Photos"])
    try await assertPhotoSheetInFront("after-add")
  }
}
