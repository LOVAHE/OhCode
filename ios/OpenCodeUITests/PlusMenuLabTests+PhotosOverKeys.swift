import XCTest

/// Photos with the keyboard up (OC-354): the sheet grows from the + menu
/// into the keyboard's place as the keys go, and folds back onto the menu as
/// they come back.
extension PlusMenuLabTests {
  /// With private APIs off (`-disable-private-apis`) too, the keys go and
  /// the sheet stands on the screen's foot, four whole rows of the picker
  /// above its controls.
  func testPhotosWithTheKeyboardUpWithoutPrivateAPIsTakeItsPlace() async throws {
    try await start(appearance: "dark", arguments: ["-disable-private-apis"])
    let keyboard = app.keyboards.firstMatch
    tap(answerField(named: "Message"))
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    try await openMenu()
    tap(app.buttons["Photos"])
    XCTAssertTrue(grid.waitForExistence(timeout: 3), "The picker")
    try await waitUntilStill([grid])
    try await waitUntil(timeout: 4) { (self.trace.value as? String ?? "").contains("open: ") }
    let opened = trace.value as? String ?? ""
    let glass = try XCTUnwrap(GlassMotion.frames("open", in: opened)?.last?.rect, opened)
    let screen = app.windows.firstMatch.frame
    save("takes-the-keys-place")
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "The keys go")
    XCTAssertGreaterThan(glass.maxY, screen.maxY - 16, "On the screen's foot: \(glass) vs \(screen)")
    XCTAssertGreaterThanOrEqual(grid.frame.height / ((grid.frame.width - 4) / 3 + 2), 4, "Four whole rows: \(grid.frame)")
    XCTAssertTrue(app.buttons["plus-photo-camera"].isHittable, "The foot takes taps")
    tap(app.buttons["plus-photo-back"])
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    try await waitUntilStill([menu])
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "The keyboard comes back")
  }

  /// Kit's ask (OC-354), with ChatGPT's room: Photos grows the menu's bubble
  /// into a full-width sheet in the keyboard's place as the keys go; the rows
  /// blur out as the picker blurs in, Back folds it onto the menu as the keys
  /// come back, and nothing jumps.
  func testPhotosGrowsTheMenuIntoASheetAndBackWithoutAJump() async throws {
    for (appearance, reduceMotion) in [("dark", false), ("light", false), ("dark", true)] {
      try await start(appearance: appearance, arguments: reduceMotion ? ["-lab-reduce-motion", "YES"] : [])
      let label = "\(appearance)\(reduceMotion ? " reduce motion" : "")"
      let keyboard = app.keyboards.firstMatch
      tap(answerField(named: "Message"))
      XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
      try await waitUntilStill([composer])
      let screen = app.windows.firstMatch.frame

      try await openMenu()
      let menuRest = menu.frame
      tap(app.buttons["Photos"])
      XCTAssertTrue(grid.waitForExistence(timeout: 3), "The picker (\(label))")
      try await waitUntilStill([grid])
      save("sheet-\(appearance)\(reduceMotion ? "-reduced" : "")")
      XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "Photos put the keyboard away (\(label))")
      XCTAssertGreaterThan(grid.frame.width, screen.width - 40, "As wide as the screen (\(label)): \(grid.frame)")
      XCTAssertGreaterThanOrEqual(grid.frame.height / ((grid.frame.width - 4) / 3 + 2), 4, "Four whole rows (\(label)): \(grid.frame)")
      XCTAssertFalse(menu.isHittable, "The menu gave way to the sheet (\(label))")
      let back = app.buttons["plus-photo-back"]
      let camera = app.buttons["plus-photo-camera"]
      XCTAssertTrue(camera.isHittable, "The camera on the foot (\(label))")
      XCTAssertGreaterThanOrEqual(camera.frame.minY, grid.frame.maxY - 1, "The foot sits below the picker (\(label))")
      XCTAssertGreaterThan(camera.frame.minX, back.frame.maxX, "The camera follows Back (\(label))")
      let grabber = app.buttons["plus-photo-grabber"]
      XCTAssertTrue(grabber.exists, "Sheet grabber at top of photo sheet (\(label))")
      XCTAssertEqual(grabber.frame.midX, grid.frame.midX, accuracy: 4, "Grabber is centred over the picker (\(label))")
      XCTAssertLessThanOrEqual(grabber.frame.maxY, grid.frame.minY + 1, "Grabber band sits above the picker (\(label))")
      let allPhotos = app.buttons["plus-photo-all-photos"]
      XCTAssertTrue(allPhotos.waitForExistence(timeout: 2), "Bottom-right All Photos pill (\(label))")
      let allPhotosFrame = allPhotos.frame
      XCTAssertGreaterThan(allPhotosFrame.maxX, screen.maxX - 40, "All Photos sits at the bottom right (\(label)): \(allPhotosFrame) vs \(screen)")

      try await waitUntil(timeout: 4) { (self.trace.value as? String ?? "").contains("open: ") }
      let opened = trace.value as? String ?? ""
      print("PHOTOSHEET open \(label) \(opened)")
      let open = try XCTUnwrap(GlassMotion.frames("open", in: opened), opened)
      if reduceMotion {
        XCTAssertEqual(Set(open.map { "\($0.rect)" }).count, 1, "Under Reduce Motion it fades where it rests (\(label))")
      } else {
        // It starts on the menu's glass, exactly, with the Photos row at full opacity.
        let first = try XCTUnwrap(open.first?.rect)
        XCTAssertEqual(first.minX, menuRest.minX, accuracy: 3, "Grows from the menu (\(label)): \(first) vs \(menuRest)")
        XCTAssertEqual(first.maxY, menuRest.maxY, accuracy: 3, "Grows from the menu (\(label)): \(first) vs \(menuRest)")
        let openOutgoing = GlassMotion.shares("open-outgoing", in: opened)
        let firstOutgoing = try XCTUnwrap(openOutgoing.first?.share, "Outgoing menu rows traced (\(label)): \(opened)")
        XCTAssertEqual(firstOutgoing, 1.0, accuracy: 0.02, "Photos row starts at full opacity and never vanishes first (\(label))")
        let worst = GlassMotion.largestStep([(name: "open", start: 0, frames: open)])
        XCTAssertLessThan(worst.step, 110, "No jump as it grows (\(label)): \(worst.at)")
      }

      tap(back)
      try await waitUntil(timeout: 3) { !self.grid.exists }
      XCTAssertTrue(menu.waitForExistence(timeout: 2))
      try await waitUntil(timeout: 3) { self.menu.isHittable }
      XCTAssertTrue(keyboard.waitForExistence(timeout: 3), "The keyboard came back (\(label))")
      try await waitUntilStill([menu])
      XCTAssertEqual(menu.frame.minY, menuRest.minY, accuracy: 2, "The menu where it was (\(label))")
      if !reduceMotion {
        try await waitUntil(timeout: 4) { (self.trace.value as? String ?? "").contains("close: ") }
        let closed = trace.value as? String ?? ""
        print("PHOTOSHEET back \(label) \(closed)")
        let close = try XCTUnwrap(GlassMotion.frames("close", in: closed), closed)
        let last = try XCTUnwrap(close.last?.rect)
        XCTAssertEqual(last.maxY, menuRest.maxY, accuracy: 3, "Folds onto the menu (\(label)): \(last) vs \(menuRest)")
        let worst = GlassMotion.largestStep([(name: "close", start: 0, frames: close)])
        XCTAssertLessThan(worst.step, 110, "No jump as it folds (\(label)): \(worst.at)")
      }

      // Again, and the camera's shot attaches and puts everything away.
      tap(app.buttons["Photos"])
      XCTAssertTrue(grid.waitForExistence(timeout: 3))
      try await waitUntilStill([grid])
      if !reduceMotion, appearance == "dark" {
        let compactMinY = grid.frame.minY
        XCTAssertTrue(allPhotos.waitForExistence(timeout: 2))
        tap(grabber)
        try await waitUntilStill([grid])
        // Expanded meets the header.
        XCTAssertLessThan(grid.frame.minY, compactMinY - 24, "Tapping the grabber expands sheet (\(label)): \(grid.frame.minY) vs \(compactMinY)")
        XCTAssertLessThan(grid.frame.minY, title.frame.maxY + 40, "Expanded meets the header (\(label))")
        XCTAssertTrue(allPhotos.exists, "System library remains available in the expanded sheet (\(label))")
        let dragStart = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let dragEnd = dragStart.withOffset(CGVector(dx: 0, dy: 220))
        dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
        try await waitUntilStill([grid])
        XCTAssertEqual(grid.frame.minY, compactMinY, accuracy: 8, "Dragging the grabber down collapses back to compact (\(label))")
        XCTAssertTrue(allPhotos.waitForExistence(timeout: 2), "All Photos returns in compact mode (\(label))")
      }
      tap(camera)
      let shutter = app.buttons["Take photo"]
      XCTAssertTrue(shutter.waitForExistence(timeout: 3), "The camera opens (\(label))")
      try await waitUntil(timeout: 5) { shutter.isEnabled }
      tap(shutter)
      try await waitUntil(timeout: 3) { !self.grid.exists && !self.menu.exists }
      XCTAssertTrue(attachment(0).waitForExistence(timeout: 5), "Attached (\(label))")
      XCTAssertTrue(app.buttons["Send message"].exists, "Send control shown (\(label))")
      XCTAssertTrue(keyboard.waitForExistence(timeout: 3), "The keyboard as it was (\(label))")
      try await waitUntilStill([composer], timeout: 6)
      if !reduceMotion {
        try await Task.sleep(for: .milliseconds(1600))
        let capturedClose = trace.value as? String ?? ""
        print("PHOTOSHEET capture-close \(label) \(capturedClose)")
        let closeFrames = try XCTUnwrap(GlassMotion.frames("close", in: capturedClose), capturedClose)
        let firstClose = try XCTUnwrap(closeFrames.first?.rect)
        let finalRect = try XCTUnwrap(closeFrames.last?.rect)
        XCTAssertLessThan(finalRect.width, 60, "The capture folds the sheet into the + (\(label)): \(finalRect) from \(firstClose)")
        XCTAssertGreaterThan(finalRect.minY, firstClose.minY + 40, "Dismissing sheet moves down (\(label)): \(firstClose) -> \(finalRect)")
        for idx in 1..<closeFrames.count {
          XCTAssertGreaterThanOrEqual(
            closeFrames[idx].rect.minY, closeFrames[idx - 1].rect.minY - 0.5,
            "Dismissing sheet never moves up (\(label)) at frame \(idx): \(closeFrames[idx - 1].rect) -> \(closeFrames[idx].rect)"
          )
        }
        let flightRaw = flightTrace.value as? String ?? ""
        print("PHOTOFLIGHT capture-close \(label) \(flightRaw)")
        XCTAssertTrue(flightRaw.contains("findings=0"), "Zero flight findings (\(label)): \(flightRaw)")
      }
      save("added-\(appearance)\(reduceMotion ? "-reduced" : "")")
    }
  }
}
