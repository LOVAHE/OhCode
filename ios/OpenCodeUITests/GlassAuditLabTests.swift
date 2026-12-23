import XCTest

/// Held presses for OC-515. Run unchanged on both builds with lab-compare;
/// the video, not a post-release screenshot, records the press deformation.
@MainActor
final class GlassAuditLabTests: SessionLabUITestCase {
  override var launchEnvironment: [String: String] {
    var environment = super.launchEnvironment
    environment["OPENCODE_LAB_DICTATION"] = "1"
    environment["OPENCODE_LAB_DICTATION_TEXT"] = "Glass audit"
    environment["OPENCODE_LAB_SERVER_NAME"] = "My Mac"
    return environment
  }

  private func openLabSession(_ checkpoint: String, launchArguments: [String]) async throws {
    try await start(mode: checkpoint, launchArguments: launchArguments)
  }

  func testGlassPresses() async throws {
    try await openLabSession("intro", launchArguments: [
      "-lab-interface-style", LabCompare.appearance ?? "dark",
      "-tuning-enabled", "NO",
    ])
    let plus = app.buttons["Add attachment"]
    XCTAssertTrue(plus.waitForExistence(timeout: 5))
    try await waitUntilStill([plus])
    try await markSyncPoint()
    plus.press(forDuration: 0.8)
    capture("glass-plus-released")
    // Close the attachment menu by tapping the transcript outside its surface.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)).tap()

    let mic = app.buttons["Dictate message"]
    XCTAssertTrue(mic.waitForExistence(timeout: 5))
    try await markSyncPoint()
    mic.press(forDuration: 0.8)
    // This uses the scripted dictation client; no microphone or speaker.
    try await Task.sleep(for: .seconds(1))

    let field = answerField(named: "Message")
    tap(field)
    field.typeText("Glass audit")
    let model = app.buttons["composer-model"]
    XCTAssertTrue(model.waitForExistence(timeout: 5))
    try await markSyncPoint()
    model.press(forDuration: 0.8)
    capture("glass-model-released")
    // Reopen a clean session rather than depending on the picker variant.
    app.terminate()
    try await openLabSession("intro", launchArguments: [
      "-lab-interface-style", LabCompare.appearance ?? "dark",
      "-tuning-enabled", "NO",
    ])
    let message = answerField(named: "Message")
    tap(message)
    message.typeText("Glass audit")
    let send = app.buttons["Send message"]
    XCTAssertTrue(send.waitForExistence(timeout: 5))
    try await markSyncPoint()
    send.press(forDuration: 0.8)

    try await openDrawer()
    let search = app.buttons["drawer-search"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    try await markSyncPoint()
    search.press(forDuration: 0.8)
    let cancel = app.buttons["drawer-search-cancel"]
    // Search uses TapGesture: a held finger can expire without activating it.
    // Keep its held press in the recording, then use a tap to enter search.
    if !cancel.exists { tap(search) }
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    try await markSyncPoint()
    cancel.press(forDuration: 0.8)
    if cancel.exists { tap(cancel) }
    try await markSyncEnd()
  }
}
