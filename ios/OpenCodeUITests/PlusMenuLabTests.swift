import CoreLocation
import CoreFoundation
import Foundation
import XCTest

/// The New Plus Menu (OC-354, experimental): Photos grows the menu's glass
/// into a sheet holding Apple's picker in the keyboard's place and Back
/// folds it onto the menu again; picks attach as they're made and Add puts
/// the sheet away. The sheet's camera captures a drawn frame
/// (`-lab-photo-fixture`). Screenshots land in `.lab-output/plus-menu/`.
@MainActor
final class PlusMenuLabTests: SessionLabUITestCase {

  var title: XCUIElement { app.buttons["session-title"] }
  private var plus: XCUIElement { app.buttons["attachment-menu-button"] }
  var menu: XCUIElement { app.descendants(matching: .any)["attachment-menu"] }
  var grid: XCUIElement { app.descendants(matching: .any)["plus-photo-grid"] }
  var composer: XCUIElement { app.descendants(matching: .any)["session-composer"] }
  var trace: XCUIElement { app.descendants(matching: .any)["photo-sheet-trace"] }

  func save(_ name: String) { saveScreen(name, into: "plus-menu") }

  func start(appearance: String, mode: String = "markdown", arguments: [String] = [], environment: [String: String]? = nil) async throws {
    continueAfterFailure = false
    app.terminate()
    try await reset(mode: mode)
    launch(arguments: interfaceStyleArguments(appearance) + ["-lab-photo-fixture", "-lab-glass-trace"] + arguments, environment: environment)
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

  func openMenu() async throws {
    tap(plus)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    try await waitUntilStill([menu])
  }

  func openPhotoSheet(timeout: TimeInterval = 5) async throws {
    tap(app.buttons["Photos"])
    XCTAssertTrue(grid.waitForExistence(timeout: timeout))
    XCTAssertTrue(pickerItem(3).waitForExistence(timeout: 10), "The simulator must contain sample photos")
    try await waitUntilStill([grid])
  }

  /// OC-520: real slow interactive dismissal, cancellation, rapid flicks, and
  /// responder reversals before the keyboard has reached either endpoint.
  func testKeyboardMorphTracksInteractiveDrag() async throws {
    let environment = launchEnvironment
    let reduced = ProcessInfo.processInfo.environment["KEYBOARD_MORPH_REDUCED"] == "1"
    try await start(appearance: LabCompare.appearance ?? "dark", arguments:
      ["-lab-keyboard-morph", "-lab-expand-trace", "-voice-mode-enabled", "<false/>"]
        + (reduced ? ["-lab-reduce-motion", "YES"] : []), environment: environment)
    let input = answerField(named: "Message")
    tap(input)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    let root = app.coordinate(withNormalizedOffset: .zero)
    func signal(_ command: String) {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("ai.opencode.lab.keyboard-morph.\(command)" as CFString), nil, nil, true)
    }
    signal("start")
    defer { signal("stop") }
    let rect = composer.frame
    let start = root.withOffset(CGVector(dx: rect.midX, dy: rect.minY + 20))
    try await markSyncPoint()
    // A slow partial drag holds the keyboard between endpoints, then returns.
    start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 105)),
      withVelocity: XCUIGestureVelocity(rawValue: 90), thenHoldForDuration: 0.4)
    try await Task.sleep(for: .milliseconds(700))
    // UIKit may commit dismissal even from a partial held drag. Start the
    // full sweep from a focused, settled field in either case.
    tap(input)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    try await markSyncPoint()
    // Full slow drag: every intermediate composer pose must follow UIKit.
    let current = composer.frame
    let full = root.withOffset(CGVector(dx: current.midX, dy: current.minY + 20))
    full.press(forDuration: 0.02, thenDragTo: root.withOffset(CGVector(dx: current.midX, dy: app.frame.maxY - 12)),
      withVelocity: XCUIGestureVelocity(rawValue: 180), thenHoldForDuration: 0)
    try await Task.sleep(for: .milliseconds(700))
    XCTAssertFalse(app.keyboards.firstMatch.exists)
    let resting = composer.frame
    for _ in 0..<3 {
      try await markSyncPoint()
      let up = root.withOffset(CGVector(dx: resting.midX, dy: resting.midY))
      up.press(forDuration: 0.02, thenDragTo: up.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: .fast, thenHoldForDuration: 0)
      try await Task.sleep(for: .milliseconds(150))
      start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 320)), withVelocity: .fast, thenHoldForDuration: 0)
    }
    try await Task.sleep(for: .milliseconds(500))
    try await markSyncPoint()
    signal("reverse")
    try await Task.sleep(for: .seconds(1.7))
    // Photos keep their full row while the same keyboard-driven gap moves.
    tap(input)
    try await attachCameraPhotos()
    XCTAssertTrue(attachment(0).waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    let withPhoto = composer.frame
    try await markSyncPoint()
    let photoStart = root.withOffset(CGVector(dx: withPhoto.midX, dy: withPhoto.maxY - 70))
    photoStart.press(forDuration: 0.02, thenDragTo: root.withOffset(CGVector(dx: withPhoto.midX, dy: app.frame.maxY - 12)),
      withVelocity: XCUIGestureVelocity(rawValue: 180), thenHoldForDuration: 0)
    try await Task.sleep(for: .milliseconds(700))
    XCTAssertTrue(attachment(0).exists)
    try await markSyncEnd()
    signal("stop")
    save("keyboard-morph-final")
  }

  /// Kit's October 20 close ghost and software-keyboard occlusion. The four
  /// marked moments are recorded frame by frame by scripts/proof.
  func testNativePlusGlassOpenCloseWithKeyboardUpAndDown() async throws {
    try await start(appearance: LabCompare.appearance ?? "dark")
    save("plain-plus-rest")
    for keyboardUp in [false, true] {
      if keyboardUp {
        tap(answerField(named: "Message"))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        try await waitUntilStill([composer])
      }
      try await markSyncPoint()
      tap(plus)
      XCTAssertTrue(menu.waitForExistence(timeout: 4))
      try await waitUntilStill([menu])
      if keyboardUp, LabCompare.side != "before" {
        // XCUI excludes the predictive row from the keyboard, and the
        // composer's accessibility union includes its parked photo picker.
        // Placement math is covered separately; here prove overlap and input.
        XCTAssertGreaterThan(menu.frame.maxY, app.keyboards.firstMatch.frame.minY)
        XCTAssertLessThan(menu.frame.minY, plus.frame.minY)
        XCTAssertTrue(app.buttons["Location"].isHittable, "The window draws and takes taps over the keyboard")
      }
      XCTAssertTrue(app.buttons["Photos"].isHittable)
      if LabCompare.side != "before" {
        XCTAssertGreaterThan(try app.inkFraction(in: app.buttons["Photos"].frame.insetBy(dx: 8, dy: 8)), 0.015,
                             "Photos must paint above the glass, not be sampled as its backdrop")
      }
      save(keyboardUp ? "native-glass-keyboard-open" : "native-glass-resting-open")
      if !keyboardUp {
        tap(app.buttons["Photos"])
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        try await waitUntilStill([grid])
        try await Task.sleep(for: .milliseconds(500))
        save("photo-sheet-open-sharp")
        tap(app.buttons["plus-photo-back"])
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        try await waitUntilStill([menu])
      }
      try await Task.sleep(for: .milliseconds(350))
      try await markSyncPoint()
      // The dismiss scrim covers the composer while the menu is modal.
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)).tap()
      try await waitUntil(timeout: 4) { !self.menu.exists }
      XCTAssertFalse(app.buttons["Photos"].exists)
      try await Task.sleep(for: .milliseconds(400))
      save(keyboardUp ? "native-glass-keyboard-closed" : "native-glass-resting-closed")
    }
    try await markSyncEnd()
  }

  /// Removing a photo while another flies retargets it to its new slot: it
  /// turns smoothly (a retarget, not a reversal) and still lands exactly.
  /// The flight's spring is slowed (tuned) to leave time for the tap.
  func testRecordPhotoFlightRetargeting() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Manual motion capture only") }
    let slow = Data(#"{"composer.flight.duration":2.4}"#.utf8).map { String(format: "%02x", $0) }.joined()
    try await start(appearance: "dark", arguments: ["-tuning-enabled", "YES", "-tuning-overrides", "<\(slow)>"])
    tap(answerField(named: "Message"))
    try await waitUntilStill([composer])
    try await attachCameraPhotos()
    _ = try await flightBatch(1)

    try await attachCameraPhotos()
    // The first photo goes while the second is in the air.
    let remove = app.buttons["remove-pending-attachment-0"]
    XCTAssertTrue(remove.waitForExistence(timeout: 2))
    tap(remove)
    let retargeted = try await flightBatch(2)
    try await recordLandings(retargeted, on: [0], "retarget")
  }

  func testPhotoPillAddAttachesPicks() async throws { try await start(appearance: "dark"); try await addTwoPhotosWithThePill() }

  /// For `scripts/lab-compare.sh` (R-102 round 2): the menu opening, Photos
  /// growing it into the sheet, three photos picked, and Add.
  func testCompareAddingPhotos() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Recorded by scripts/lab-compare.sh") }
    try await start(appearance: "dark")
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    try await markSyncPoint()
    tap(plus)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    try await waitUntilStill([menu])
    try await Task.sleep(for: .milliseconds(400))
    try await markSyncPoint()
    try await openPhotoSheet(timeout: 3)
    try await Task.sleep(for: .milliseconds(300))
    try await markSyncPoint()
    for index in [0, 2, 3] {
      tapPickerItem(index)
    }
    XCTAssertTrue(attachment(2).waitForExistence(timeout: 8))
    try await Task.sleep(for: .milliseconds(400))
    try await markSyncPoint()
    tap(app.buttons["plus-photo-add"])
    try await waitUntil(timeout: 4) { !self.grid.exists }
    try await Task.sleep(for: .milliseconds(1800))
    try await markSyncEnd()
    if trace.exists { print("RETURNTRACE \(trace.value as? String ?? "")") }
  }

  /// Synced on tapping `Add 2 Photos` (`record-moment.sh`): the foot's `<` and
  /// `Add 2 Photos` ride the folding sheet and blur/fade out while the
  /// composer's controls blur/fade in along the same bottom edge.
  func testCompareAddTwoPhotosClose() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Recorded by scripts/record-moment.sh") }
    let profiling = ProcessInfo.processInfo.environment["OPENCODE_LAB_PHOTO_PROFILE"] == "1"
    try await start(appearance: "dark", arguments: profiling ? ["-lab-photo-profile"] : [])
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    tap(plus)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    try await waitUntilStill([menu])
    try await openPhotoSheet(timeout: 3)
    try await Task.sleep(for: .seconds(1.2 / LabCompare.configuredTimeScale))
    tapPickerItem(0)
    tapPickerItem(2)
    let add = app.buttons["plus-photo-add"]
    try await waitUntil(timeout: 3) { add.exists && add.label == "Add 2 Photos" }
    try await Task.sleep(for: .milliseconds(450))
    if profiling {
      print("PHOTO_PROFILE_READY")
      try await Task.sleep(for: .seconds(1))
    }
    try await markSyncPoint()
    tap(add)
    try await Task.sleep(for: .milliseconds(2200))
    XCTAssertTrue(attachment(1).exists)
    XCTAssertTrue(app.buttons["Send message"].exists)
    try await markSyncEnd()
    try await Task.sleep(for: .milliseconds(600))
  }

  /// Kit's requested count round-trip, plus the Photos/Back keyboard handoff.
  func testRecordPlusInteractionFeedback() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Requested interaction recording") }
    try await start(appearance: LabCompare.appearance ?? "dark", arguments: ["-lab-plus-interactions"])
    func capture(_ command: String) {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("ai.opencode.lab.plus.\(command)" as CFString), nil, nil, true)
    }
    func settle() async throws {
      try await Task.sleep(for: .seconds(1.2 / LabCompare.configuredTimeScale))
    }
    let field = answerField(named: "Message")
    let fieldPoint = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 330, dy: field.frame.midY))
    capture("open")
    try await markSyncPoint()
    try await openMenu()
    try await settle()
    capture("stop")
    try await Task.sleep(for: .milliseconds(300))
    capture("outside")
    try await markSyncPoint()
    fieldPoint.tap() // tap-target: ok intentionally tests the modal scrim over the composer
    try await settle()
    capture("stop")
    try await Task.sleep(for: .milliseconds(300))
    let swallowed = !menu.exists && !app.keyboards.firstMatch.exists
    print("PLUS_OUTSIDE swallowed=\(swallowed)")
    if LabCompare.side != "before", ProcessInfo.processInfo.environment["OPENCODE_LAB_EXPECT_FIXED"] == "1" {
      XCTAssertTrue(swallowed, "Outside tap dismisses without focusing Message")
    }
    if menu.exists {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)).tap()
      try await settle()
    }
    try await openMenu()
    capture("close")
    try await markSyncPoint()
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)).tap()
    try await settle()
    capture("stop")
    try await Task.sleep(for: .milliseconds(300))
    tap(field)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await openMenu()
    try await openPhotoSheet()
    try await settle()
    capture("selection")
    for index in [0, 2, 2, 0, 0, 2] {
      try await markSyncPoint()
      tapPickerItem(index)
      try await settle()
    }
    capture("stop")
    try await Task.sleep(for: .milliseconds(500))
    capture("add")
    let add = app.buttons["plus-photo-add"]
    XCTAssertEqual(add.label, "Add 2 Photos")
    try await markSyncPoint()
    tap(add)
    try await Task.sleep(for: .seconds(3 / LabCompare.configuredTimeScale))
    capture("stop")
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertTrue(attachment(1).exists)
    try await recordAddWithExistingAttachments(capture: capture, settle: settle)
    try await markSyncEnd()
  }

  func testOutsideDismissalSwallowsHeaderTranscriptAndComposerTaps() async throws {
    for keyboardUp in [false, true] {
      try await start(appearance: keyboardUp ? "dark" : "light")
      if keyboardUp {
        tap(answerField(named: "Message"))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        try await waitUntilStill([composer])
      }
      let header = title.frame
      let message = answerField(named: "Message").frame
      for point in [CGPoint(x: header.midX, y: header.midY), CGPoint(x: 330, y: 230), CGPoint(x: 330, y: message.midY)] {
        try await openMenu()
        // tap-target: ok these are intentional scrim taps over otherwise active controls
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        try await waitUntil(timeout: 4) { !self.menu.exists }
        XCTAssertEqual(app.keyboards.firstMatch.exists, keyboardUp, "Dismissal does not change keyboard focus")
        XCTAssertEqual(app.sheets.count, 0, "The title beneath the scrim must not open its sheet")
      }
      // On the keyboard the sheet stands taller, over (330, 230).
      for point in [CGPoint(x: header.midX, y: header.midY)] + (keyboardUp ? [] : [CGPoint(x: 330, y: 230)]) {
        try await openMenu()
        tap(app.buttons["Photos"])
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        try await waitUntilStill([grid])
        // tap-target: ok tests the photo sheet's clear outside dismissal region
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        try await waitUntil(timeout: 4) { !self.grid.exists }
        XCTAssertEqual(app.keyboards.firstMatch.exists, keyboardUp, "Outside dismissal leaves typing as it was")
        XCTAssertEqual(app.sheets.count, 0)
      }
    }
  }

  /// Kit's requested count round-trip, plus the Photos/Back keyboard handoff.
  func testComparePhotoPillCounts() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Manual comparison capture") }
    try await start(appearance: LabCompare.appearance ?? "dark")
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await openMenu()
    try await openPhotoSheet()
    for index in [0, 1, 2, 2, 1, 0] {
      try await markSyncPoint()
      tapPickerItem(index)
      try await Task.sleep(for: .milliseconds(650))
    }
    save("pill-count-round-trip")
    try await markSyncPoint()
    tap(app.buttons["plus-photo-back"])
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([menu])
    save("pill-back-to-menu")
    try await markSyncEnd()
  }

  /// Voice-off Send keeps its slot and disabled semantics; Voice-on Call lines up.
  func testCapturePersistentSend() async throws {
    guard ProcessInfo.processInfo.environment["OPENCODE_ATTACHMENT_STUDY"] == "1" else {
      throw XCTSkip("Requested composer screenshots only")
    }
    var baseline = launchEnvironment
    baseline["OPENCODE_LAB_EXPERIMENTS"] = ""
    try await start(appearance: "dark", arguments: ["-voice-mode-enabled", "<false/>"], environment: baseline)
    save("main-style-rest-experiment-off")
    for voiceOn in [false, true] {
      var environment = launchEnvironment
      if voiceOn { environment["OPENCODE_LAB_VOICE_DEMO"] = "1" }
      try await start(appearance: "dark", arguments: ["-voice-mode-enabled", voiceOn ? "<true/>" : "<false/>"], environment: environment)
      let voice = voiceOn ? "voice-on" : "voice-off"
      tap(answerField(named: "Message"))
      try await waitUntilStill([composer])
      // Voice set up or not, the empty composer's trailing control is the
      // dimmed Send: calls start from the drawer.
      let control = app.buttons["Send message"]
      XCTAssertTrue(control.exists)
      XCTAssertFalse(control.isEnabled)
      XCTAssertEqual(control.label, "Send")
      let controlFrame = control.frame
      let micFrame = app.buttons["Dictate message"].frame
      save("send-\(voice)-empty")
      answerField(named: "Message").typeText("Hello")
      let send = app.buttons["Send message"]
      try await waitUntil(timeout: 3) { send.exists && send.isEnabled }
      try await waitUntilStill([composer])
      XCTAssertEqual(send.frame.midX, controlFrame.midX, accuracy: 1)
      XCTAssertEqual(send.frame.midY, controlFrame.midY, accuracy: 1)
      XCTAssertEqual(app.buttons["Dictate message"].frame.midX, micFrame.midX, accuracy: 1)
      XCTAssertEqual(app.buttons["Dictate message"].frame.midY, micFrame.midY, accuracy: 1)
      save("send-\(voice)-typed")
    }
  }

  /// One end-to-end tour, with wall-clock marks for trimming the silent video.
  func testRecordCompletePhotoFlow() async throws {
    guard ProcessInfo.processInfo.environment["OPENCODE_ATTACHMENT_STUDY"] == "1" else {
      throw XCTSkip("Requested complete photo-flow recording only")
    }
    try await start(appearance: "dark", arguments: [
      "-voice-mode-enabled", "<false/>",
      "-lab-location-fixture", "-lab-sent-image-trace",
    ])
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    var moments: [String: Double] = [:]
    func mark(_ name: String) { moments[name] = Date().timeIntervalSince1970 }
    defer {
      mark("end")
      if let data = try? JSONSerialization.data(withJSONObject: moments, options: [.sortedKeys]) {
        let timing = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        timing.name = "photo-tour-timing"
        timing.lifetime = .keepAlways
        add(timing)
      }
    }
    mark("start")
    XCTAssertFalse(app.buttons["Send message"].isEnabled)
    save("tour-01-rest")
    try await Task.sleep(for: .seconds(2))
    mark("menu")
    try await openMenu()
    XCTAssertGreaterThan(menu.frame.maxY, app.keyboards.firstMatch.frame.minY)
    save("tour-02-menu")
    mark("photos")
    try await openPhotoSheet()
    save("tour-03-sheet")
    try await Task.sleep(for: .seconds(1))
    let addPhotos = app.buttons["plus-photo-add"]
    for (count, index) in [0, 2, 3].enumerated() {
      mark("pick-\(count + 1)")
      tapPickerItem(index)
      let expected = count == 0 ? "Add 1 Photo" : "Add \(count + 1) Photos"
      try await waitUntil(timeout: 3) { addPhotos.label == expected }
      save("tour-0\(count + 4)-pick-\(count + 1)")
      try await Task.sleep(for: .milliseconds(450))
    }
    mark("deselect")
    tapPickerItem(3)
    try await waitUntil(timeout: 3) { addPhotos.label == "Add 2 Photos" }
    save("tour-07-deselect")
    mark("add")
    tap(addPhotos)
    try await waitUntil(timeout: 4) { !self.grid.exists }
    XCTAssertTrue(attachment(1).waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    save("tour-08-attached")
    try await Task.sleep(for: .seconds(1))
    mark("location-menu")
    try await openMenu()
    mark("location")
    tap(app.buttons["Location"])
    XCTAssertTrue(app.buttons["remove-pending-location"].waitForExistence(timeout: 30))
    try await waitUntilStill([composer])
    let card = app.descendants(matching: .any)["composer-location-card"].firstMatch
    XCTAssertTrue(card.label.contains("1 Apple Park Way"))
    XCTAssertEqual(attachment(0).frame.height, card.frame.height, accuracy: 1)
    save("tour-09-real-map")
    try await Task.sleep(for: .milliseconds(700))
    mark("remove")
    app.buttons["remove-pending-attachment-0"].tapDrawn()
    try await waitUntil(timeout: 4) { !self.attachment(1).exists }
    try await waitUntilStill([composer])
    save("tour-10-removed")
    try await Task.sleep(for: .seconds(1))
    mark("type")
    answerField(named: "Message").typeText("Hello")
    XCTAssertTrue(app.buttons["Send message"].isEnabled)
    save("tour-11-typed")
    mark("send")
    tap(app.buttons["Send message"])
    // Leave the main thread alone during the flight; repeated AX snapshots
    // from querying the trace can stall the simulator's presentation frames.
    try await Task.sleep(for: .milliseconds(1500))
    let sentTrace = app.descendants(matching: .any)["sent-image-trace"].firstMatch
    try await waitUntil(timeout: 5) { (sentTrace.value as? String ?? "").count > 4 }
    let traceData = XCTAttachment(string: sentTrace.value as? String ?? "")
    traceData.name = "photo-tour-send-flight"
    traceData.lifetime = .keepAlways
    add(traceData)
    let samples = try XCTUnwrap((sentTrace.value as? String)?.data(using: .utf8))
    let frames = try XCTUnwrap(JSONSerialization.jsonObject(with: samples) as? [[Double]])
    XCTAssertEqual(Set(frames.map { $0[0] }).count, 1, "Only the remaining photo flies")
    let landing = try XCTUnwrap(frames.last)
    XCTAssertEqual(landing[3], landing[7], accuracy: 3, "The copy reaches its real transcript slot")
    save("tour-12-sent")
    try await Task.sleep(for: .seconds(3))
  }

  /// Faded White keeps the same target and mic placement when typing.
  func testCaptureEmptySend() async throws {
    guard ProcessInfo.processInfo.environment["OPENCODE_ATTACHMENT_STUDY"] == "1" else {
      throw XCTSkip("Requested empty Send screenshots only")
    }
    for appearance in ["dark", "light"] {
      try await start(appearance: appearance, arguments: ["-voice-mode-enabled", "<false/>"])
      tap(answerField(named: "Message"))
      let send = app.buttons["Send message"]
      XCTAssertTrue(send.waitForExistence(timeout: 5))
      XCTAssertFalse(send.isEnabled)
      XCTAssertEqual(send.label, "Send")
      try await waitUntilStill([composer])
      let emptyFrame = send.frame
      let micFrame = app.buttons["Dictate message"].frame
      save("empty-send-\(appearance)")
      answerField(named: "Message").typeText("Hello")
      try await waitUntil(timeout: 3) { send.isEnabled }
      try await waitUntilStill([composer])
      XCTAssertEqual(send.frame.midX, emptyFrame.midX, accuracy: 1)
      XCTAssertEqual(send.frame.midY, emptyFrame.midY, accuracy: 1)
      XCTAssertEqual(app.buttons["Dictate message"].frame.midX, micFrame.midX, accuracy: 1)
      XCTAssertEqual(app.buttons["Dictate message"].frame.midY, micFrame.midY, accuracy: 1)
    }
  }

  /// Photos follow the location's natural height, keeping their width on add/remove.
  func testCaptureAttachmentSizeOptions() async throws {
    guard ProcessInfo.processInfo.environment["OPENCODE_ATTACHMENT_STUDY"] == "1" else {
      throw XCTSkip("Requested attachment-size screenshots only")
    }
    for (index, style) in ["natural-height"].enumerated() {
      try await start(appearance: "dark", arguments: ["-lab-location-fixture", "-lab-attachment-size", style])
      tap(answerField(named: "Message"))
      try await attachCameraPhotos(2)
      XCTAssertTrue(attachment(1).waitForExistence(timeout: 5))
      try await waitUntilStill([composer])
      let square = attachment(0).frame
      XCTAssertEqual(square.width, square.height, accuracy: 1)
      print("ATTACHMENT_CLIP_START \(Date().timeIntervalSince1970)")
      try await openMenu()
      tap(app.buttons["Location"])
      let card = app.descendants(matching: .any)["composer-location-card"].firstMatch
      XCTAssertTrue(card.waitForExistence(timeout: 8))
      XCTAssertTrue(app.buttons["remove-pending-location"].waitForExistence(timeout: 30))
      XCTAssertTrue(card.label.contains("1 Apple Park Way"))
      try await waitUntilStill([composer, card])
      XCTAssertEqual(attachment(0).frame.width, square.width, accuracy: 1)
      XCTAssertEqual(attachment(0).frame.height, card.frame.height, accuracy: 1)
      XCTAssertEqual(attachment(1).frame.height, card.frame.height, accuracy: 1)
      XCTAssertGreaterThan(attachment(0).frame.height, square.height)
      XCTAssertTrue(app.keyboards.firstMatch.exists)
      save("attachment-option-\(index + 1)-\(style)")
      tap(app.buttons["remove-pending-location"])
      try await waitUntilStill([composer])
      XCTAssertEqual(attachment(0).frame.width, square.width, accuracy: 1)
      XCTAssertEqual(attachment(0).frame.height, square.height, accuracy: 1)
      save("attachment-images-after-location-removal")
      print("ATTACHMENT_CLIP_END \(Date().timeIntervalSince1970)")
    }
  }

  /// Synced on tapping `+` (`record-moment.sh`): the menu rows stagger
  /// bottom-up out of the `+` seed with blur, scale, and lift.
  func testComparePlusMenuEntrance() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Recorded by scripts/record-moment.sh") }
    try await start(appearance: "dark")
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    try await Task.sleep(for: .milliseconds(300))
    try await markSyncPoint()
    tap(plus)
    try await Task.sleep(for: .milliseconds(1800))
    XCTAssertTrue(menu.exists)
    try await markSyncEnd()
    try await Task.sleep(for: .milliseconds(350))
    tap(plus)
    try await Task.sleep(for: .milliseconds(300))
  }

  /// Dark-mode showcase of the photo sheet's foot:
  /// 1. Back, the camera and the All Photos pill along the foot, below the picker.
  /// 2. Expanding the camera button and tapping the shutter to fly the captured
  ///    photo straight into the composer with no Retake / Use Photo review.
  func testPlusPhotoControlsShowcase() async throws {
    try await start(appearance: "dark")
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    try await Task.sleep(for: .milliseconds(250))

    tap(plus)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    try await waitUntilStill([menu])
    try await Task.sleep(for: .milliseconds(250))

    tap(app.buttons["Photos"])
    let allPhotos = app.buttons["plus-photo-all-photos"]
    XCTAssertTrue(allPhotos.waitForExistence(timeout: 3))
    XCTAssertTrue(grid.waitForExistence(timeout: 3))
    try await waitUntilStill([grid])
    let back = app.buttons["plus-photo-back"]
    let cameraButton = app.buttons["plus-photo-camera"]
    XCTAssertTrue(cameraButton.exists)
    for (name, control) in [("Back", back), ("Camera", cameraButton), ("All Photos", allPhotos)] {
      XCTAssertGreaterThanOrEqual(control.frame.minY, grid.frame.maxY - 1, "\(name) sits on the foot, below the picker")
    }
    XCTAssertGreaterThan(cameraButton.frame.minX, back.frame.maxX, "The camera follows Back")
    XCTAssertGreaterThan(allPhotos.frame.minX, cameraButton.frame.maxX, "All Photos trails the foot")
    try await Task.sleep(for: .milliseconds(600))

    tap(cameraButton)
    let shutter = app.buttons["Take photo"]
    XCTAssertTrue(shutter.waitForExistence(timeout: 3))
    try await Task.sleep(for: .milliseconds(550))

    tap(shutter)
    XCTAssertTrue(attachment(0).waitForExistence(timeout: 5))
    try await waitUntil(timeout: 4) { !self.grid.exists }
    try await waitUntilStill([composer], timeout: 6)
    try await Task.sleep(for: .milliseconds(500))

    let remove = app.buttons["remove-pending-attachment-0"]
    XCTAssertTrue(remove.waitForExistence(timeout: 2))
    tap(remove)
    try await waitUntil(timeout: 3) { !self.attachment(0).exists }
    try await Task.sleep(for: .milliseconds(450))
  }

  /// OC-445: Tapping Location in the + menu presents a single unified card
  /// surface smoothly without a double pop or height snap, prefetches the
  /// compact map snapshot before revealing, and cross-fades under Reduce Motion.
  func testLocationAttachmentPresentsOnceSmoothlyWithoutADoublePop() async throws {
    let locationCard = app.descendants(matching: .any)["composer-location-card"]
    let locationTrace = app.descendants(matching: .any)["location-attachment-trace"]
    let removeLocation = app.buttons["remove-pending-location"]

    for (appearance, reduceMotion) in [("dark", false), ("light", false), ("dark", true)] {
      UIPasteboard.general.items = []
      let extraArgs = interfaceStyleArguments(appearance)
        + ["-lab-photo-fixture", "-lab-glass-trace", "-lab-location-fixture", "-lab-location-trace"]
        + (reduceMotion ? ["-lab-reduce-motion", "YES"] : [])
      try await super.start(
        mode: "markdown",
        expectsReview: false,
        sessionTitle: "Session rendering lab",
        launchArguments: extraArgs
      )
      let label = "\(appearance)\(reduceMotion ? " reduce motion" : "")"

      let keyboard = app.keyboards.firstMatch
      tap(answerField(named: "Message"))
      XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
      try await waitUntilStill([composer])

      try await openMenu()
      try await Task.sleep(for: .milliseconds(380))
      let locationButton = app.buttons["Location"]
      XCTAssertTrue(locationButton.waitForExistence(timeout: 2), "Location row in + menu (\(label))")
      menu.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.82)).tap()

      XCTAssertTrue(locationCard.waitForExistence(timeout: 3), "Unified location card mounts immediately (\(label))")
      XCTAssertTrue(removeLocation.waitForExistence(timeout: 5), "Resolved location card arrives (\(label))")
      try await waitUntilStill([composer, locationCard])
      save("location-attached-\(appearance)\(reduceMotion ? "-reduced" : "")")

      XCTAssertEqual(locationCard.frame.width, 220, accuracy: 2, "Compact card width (\(label))")
      XCTAssertGreaterThan(try app.inkFraction(in: locationCard.frame), 0.005, "Prefetched map and card painted (\(label))")

      try await waitUntil(timeout: 3) {
        (locationTrace.value as? String ?? "").contains("open: ")
      }
      let rawTrace = locationTrace.value as? String ?? ""
      print("LOCATIONTRACE \(label) \(rawTrace)")
      let samples = Self.parseLocationSamples(rawTrace)
      XCTAssertGreaterThanOrEqual(samples.count, 2, "Recorded entrance samples (\(label)): \(rawTrace)")

      let maxJump = Self.maxLocationHeightJump(samples)
      XCTAssertLessThanOrEqual(maxJump, 1.5, "No height jump above 1.5 pt (\(label)): maxJump=\(maxJump) in \(rawTrace)")

      if reduceMotion {
        for sample in samples {
          XCTAssertEqual(sample.scale, 1.0, accuracy: 0.005, "Reduce Motion keeps scale at 1 (\(label))")
        }
        XCTAssertEqual(maxJump, 0, accuracy: 0.05, "Reduce Motion keeps height constant (\(label))")
      } else {
        for idx in 1..<samples.count {
          XCTAssertGreaterThanOrEqual(
            samples[idx].scale,
            samples[idx - 1].scale - 0.005,
            "Scale enters monotonically without a second pop (\(label)): \(rawTrace)"
          )
          XCTAssertGreaterThanOrEqual(
            samples[idx].opacity,
            samples[idx - 1].opacity - 0.005,
            "Opacity enters monotonically without a second pop (\(label)): \(rawTrace)"
          )
        }
      }
      let lastSample = try XCTUnwrap(samples.last)
      XCTAssertEqual(lastSample.scale, 1.0, accuracy: 0.02, "Lands at full scale (\(label))")
      XCTAssertEqual(lastSample.opacity, 1.0, accuracy: 0.02, "Lands at full opacity (\(label))")
      XCTAssertEqual(lastSample.resolvedProgress, 1.0, accuracy: 0.02, "Resolved content fully revealed (\(label))")

      tap(removeLocation)
      try await waitUntil(timeout: 3) { !locationCard.exists }
      try await waitUntilStill([composer])
    }
  }

  /// Synced before/after (`scripts/lab-compare.sh`) and slow-motion clip
  /// (`scripts/record-moment.sh`) for OC-445: tapping + -> Location with the
  /// keyboard up, revealing the location card once smoothly, then removing it.
  func testCompareLocationAttachment() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Recorded by scripts/lab-compare.sh") }
    UIPasteboard.general.items = []
    XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 37.3349, longitude: -122.00902))
    try await super.start(
      mode: "markdown",
      expectsReview: false,
      sessionTitle: "Session rendering lab",
      launchArguments: interfaceStyleArguments("dark") + ["-lab-photo-fixture", "-lab-glass-trace"]
    )
    let message = answerField(named: "Message")
    tap(message)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])

    // Warm up CoreLocation permission and MapKit tiles before the first sync mark
    // so both `before` (anomaly/main) and `after` run with permission granted.
    try await openMenu()
    try await Task.sleep(for: .milliseconds(380))
    menu.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.82)).tap()
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let allowWhileUsing = springboard.buttons["Allow While Using App"]
    if allowWhileUsing.waitForExistence(timeout: 2.5) {
      allowWhileUsing.tap()
    } else if springboard.buttons["Allow Once"].exists {
      springboard.buttons["Allow Once"].tap()
    }
    let remove = app.buttons["remove-pending-location"]
    let cancel = app.buttons["cancel-pending-location"]
    let warmDeadline = Date().addingTimeInterval(8)
    while Date() < warmDeadline, !remove.exists {
      if allowWhileUsing.exists { allowWhileUsing.tap() }
      try await Task.sleep(for: .milliseconds(100))
    }
    if remove.exists {
      tap(remove)
    } else if cancel.exists {
      tap(cancel)
    }
    try await waitUntil(timeout: 4) { !remove.exists && !cancel.exists }
    message.tapDrawn()
    _ = app.keyboards.firstMatch.waitForExistence(timeout: 4)
    try await waitUntilStill([composer])
    try await Task.sleep(for: .milliseconds(500))

    let scale = LabCompare.configuredTimeScale
    if abs(scale - 1.0) > 1e-4 {
      try await setLabTimeScale(scale)
    }
    let slowFactor = 1.0 / max(scale, 0.25)

    tap(plus)
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    try await waitUntilStill([menu])
    try await Task.sleep(for: .milliseconds(Int((380 * slowFactor).rounded())))

    try await markMoment("location-attach", at: .nextTouch, pre: 0.25, post: 1.5 * slowFactor)
    menu.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.82)).press(forDuration: 0.01)
    XCTAssertTrue(remove.waitForExistence(timeout: 10))
    try await Task.sleep(for: .milliseconds(Int((1400 * slowFactor).rounded())))

    for _ in 0..<2 {
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("ai.opencode.lab-sync.end" as CFString),
        nil,
        nil,
        true
      )
      try await Task.sleep(for: .milliseconds(40))
    }
    try await markSyncEnd()
  }

  /// Synced comparison for OC-354 Scrawl polish: opening + and Photos without a
  /// white flash, dragging the grabber up to expand and down back to compact
  /// mode, picking photos as All Photos morphs into Add 2 Photos at the
  /// bottom right, and opening the camera from the camera button.
  func testComparePlusPhotoPolish() async throws {
    guard LabCompare.isRecording else { throw XCTSkip("Recorded by scripts/record-moment.sh") }
    let scale = max(0.25, LabCompare.configuredTimeScale)
    try await start(appearance: "dark", mode: "background-work")
    let capsule = app.buttons["background-activity"]
    XCTAssertTrue(capsule.waitForExistence(timeout: 8))
    try await waitUntil(timeout: 8) { capsule.label == "1 subagent · 2 shells" }
    tap(answerField(named: "Message"))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    try await waitUntilStill([composer])
    let origin = app.coordinate(withNormalizedOffset: .zero)
    let plusPoint = origin.withOffset(CGVector(dx: plus.frame.midX, dy: plus.frame.midY))
    try await Task.sleep(for: .milliseconds(300))

    _ = try? await fixture(path: "/lab/background-work", body: ["counts": [2, 2]])
    try await markMoment("plus-photo-polish", at: .now)
    let pulseNow = Task.detached {
      for _ in 0..<3 {
        try? await Task.sleep(for: .milliseconds(30))
        CFNotificationCenterPostNotification(
          CFNotificationCenterGetDarwinNotifyCenter(),
          CFNotificationName("ai.opencode.lab-sync.now" as CFString), nil, nil, true
        )
      }
    }
    try await Task.sleep(for: .milliseconds(45))
    plusPoint.tap()
    _ = await pulseNow.value
    XCTAssertTrue(menu.waitForExistence(timeout: 8))
    try await Task.sleep(for: .seconds(0.35 / scale))
    try await openPhotoSheet(timeout: 8)
    try await Task.sleep(for: .seconds(0.55 / scale))

    // Drag the grabber upward to expand.
    let grabber = app.buttons["plus-photo-grabber"]
    let expandStart = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let expandEnd = expandStart.withOffset(CGVector(dx: 0, dy: -220))
    expandStart.press(forDuration: 0.05, thenDragTo: expandEnd)
    try await Task.sleep(for: .seconds(0.65 / scale))

    // Drag the grabber downward to collapse back to compact mode.
    let collapseStart = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let collapseEnd = collapseStart.withOffset(CGVector(dx: 0, dy: 220))
    collapseStart.press(forDuration: 0.05, thenDragTo: collapseEnd)
    try await Task.sleep(for: .seconds(0.65 / scale))

    // Reopen if the drag dismissed instead of collapsing.
    if !grid.exists {
      tap(plus)
      if menu.waitForExistence(timeout: 5) {
        try await openPhotoSheet()
        try await Task.sleep(for: .seconds(0.45 / scale))
      }
    }

    // Pick two photos so bottom-right All Photos morphs into Add 2 Photos, then put the sheet away.
    tapPickerItem(0)
    try await Task.sleep(for: .seconds(0.25 / scale))
    tapPickerItem(2)
    try await Task.sleep(for: .seconds(0.4 / scale))
    if app.buttons["plus-photo-add"].exists {
      tap(app.buttons["plus-photo-add"])
    }
    try await Task.sleep(for: .seconds(0.85 / scale))

    // Reopen Photos and tap the camera button to expand the camera surface.
    tap(plus)
    if menu.waitForExistence(timeout: 5) {
      tap(app.buttons["Photos"])
      let cameraTile = app.buttons["plus-photo-camera"]
      if cameraTile.waitForExistence(timeout: 5) {
        try await Task.sleep(for: .seconds(0.3 / scale))
        tap(cameraTile)
        let shutter = app.buttons["Take photo"]
        if shutter.waitForExistence(timeout: 5) {
          try await Task.sleep(for: .seconds(0.45 / scale))
          tap(shutter)
        }
      }
    }
    try await Task.sleep(for: .seconds(0.85 / scale))
    if abs(scale - 1.0) > 1e-4 {
      try? await setLabTimeScale(1.0)
      try await Task.sleep(for: .milliseconds(100))
    }
    _ = try? await fixture(path: "/lab/background-work", body: ["counts": [0, 0]])
    try await Task.sleep(for: .milliseconds(250))
    for _ in 0..<4 {
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("ai.opencode.lab-sync.end" as CFString), nil, nil, true
      )
      try await Task.sleep(for: .milliseconds(50))
    }
    try await Task.sleep(for: .milliseconds(700))
  }
}
