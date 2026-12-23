import Foundation
import XCTest

/// Settings over a live session, against `scripts/session-lab.py`: opening
/// and closing it leaves the session's lifecycle alone (no refresh),
/// VoiceOver's escape goes back one level at a time, a refused
/// password offers Edit Server…, and a switch from the server page plays out
/// on the connection card.
@MainActor
final class SettingsLifecycleTests: SessionLabUITestCase {
  private var settingsBar: XCUIElement { app.navigationBars["Settings"] }
  private var card: XCUIElement { app.descendants(matching: .any)["connection-card"] }
  private var cardStatus: String { card.value as? String ?? "" }

  override var launchEnvironment: [String: String] {
    var environment = super.launchEnvironment
    environment["OPENCODE_LAB_MARKS_URL"] = serverURL + "/lab/mark"
    return environment
  }

  private func startLab(_ arguments: [String] = [], environment extra: [String: String] = [:]) async throws {
    try await start(
      mode: "markdown",
      launchArguments: arguments,
      environment: launchEnvironment.merging(extra) { $1 }
    )
  }

  /// How many marks named `name` the app has posted since the checkpoint.
  private func marks(_ name: String) async throws -> Int {
    let marks = try await fetchLabState()["windowMarks"] as? [[String: Any]] ?? []
    return marks.filter { $0["name"] as? String == name }.count
  }

  private func messageReads() async throws -> Int {
    let reads = try await fetchLabState()["reads"] as? [String: Any] ?? [:]
    return reads["/api/session/ses_approval_root/message"] as? Int ?? 0
  }

  private func openSettings() async throws {
    try await openDrawer()
    tap(button("Settings"))
    XCTAssertTrue(settingsBar.waitForExistence(timeout: 5))
    try await Task.sleep(for: .milliseconds(700))
  }

  private func edgeSwipeBack() {
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.55))
      .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.55)))
  }

  func testSettingsHierarchyInBothAppearances() async throws {
    for appearance in ["light", "dark"] {
      try await startLab(interfaceStyleArguments(appearance) + ["-voice-call-uploads", "<true/>", "-tuning-enabled", "NO"])
      try await openSettings()
      capture("settings-root-\(appearance)")

      tap(app.buttons["settings-sessions"])
      XCTAssertTrue(app.navigationBars["Sessions"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.switches["settings-return-key-sends"].waitForExistence(timeout: 3))
      XCTAssertFalse(app.switches["settings-new-messages-divider"].exists, "The divider is always on")
      XCTAssertTrue(app.descendants(matching: .any)["settings-in-app-notices"].waitForExistence(timeout: 3))
      capture("settings-sessions-\(appearance)")
      tap(app.navigationBars["Sessions"].buttons.firstMatch)
      XCTAssertFalse(button("Notifications").exists, "In-App Notices moved to Sessions")

      XCTAssertFalse(app.buttons["settings-advanced"].exists, "Advanced split into Experimental and Developer")
      tap(app.buttons["settings-experimental"])
      XCTAssertTrue(app.navigationBars["Experimental"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.switches["experimental-all"].exists, "All Experiments leads")
      XCTAssertFalse(app.switches["experimental-living-orb"].exists, "Living Orb is always on")
      XCTAssertFalse(app.switches["experimental-one-picker"].exists, "One Picker is the model picker")
      XCTAssertFalse(app.buttons["experimental-model-picker"].exists, "Sheet and Grow from Composer are gone")
      XCTAssertFalse(app.switches["experimental-composer-autocomplete"].exists, "Autocomplete is always on")
      XCTAssertFalse(app.switches["experimental-project-icons"].exists, "Project Icons are always on")
      XCTAssertFalse(app.switches["experimental-welcome-preview"].exists, "Welcome Preview was removed")
      XCTAssertFalse(app.switches["experimental-transcript-drag"].exists, "Drag from Transcript graduated")
      XCTAssertFalse(app.switches["experimental-new-messages-divider"].exists, "The divider is always on")
      XCTAssertFalse(app.switches["experimental-image-link-previews"].exists, "Image Link Previews are always on")
      XCTAssertFalse(app.switches["experimental-server-details"].exists, "Server Details is in Developer")
      capture("settings-experimental-\(appearance)")
      XCTAssertFalse(app.switches["experimental-edit-messages"].exists, "Edit Messages graduated")
      XCTAssertFalse(app.buttons["experimental-more"].exists, "Every group is open")
      let browser = app.switches["experimental-in-app-browser"]
      for _ in 0..<3 where !browser.isHittable { app.swipeUp() }
      XCTAssertTrue(browser.waitForExistence(timeout: 3))
      XCTAssertFalse(app.switches["experimental-warm-dictation-audio"].exists, "Smart Dictation Audio replaced it")
      XCTAssertFalse(app.switches["experimental-open-links-in-apps"].exists)
      XCTAssertFalse(app.switches["experimental-link-icons"].exists)
      XCTAssertFalse(app.switches["experimental-launch-bloom"].exists)
      XCTAssertFalse(app.switches["experimental-merged-server-sessions"].exists)
      XCTAssertFalse(app.switches["experimental-match-dictation-audio-format"].exists)
      XCTAssertFalse(app.buttons["settings-developer"].exists, "Developer tools live on their own page")
      capture("settings-experimental-\(appearance)")
      tap(app.navigationBars["Experimental"].buttons.firstMatch)
      XCTAssertTrue(settingsBar.waitForExistence(timeout: 5))

      let developer = app.buttons["settings-developer"]
      for _ in 0..<3 where !developer.isHittable { app.swipeUp() }
      tap(developer)
      XCTAssertTrue(app.navigationBars["Developer"].waitForExistence(timeout: 5))
      let recording = app.switches["Record diagnostics"]
      XCTAssertTrue(recording.waitForExistence(timeout: 5))
      XCTAssertFalse(recording.isEnabled, "Developer Mode keeps recording on")
      let demo = app.switches["diagnostics-demo"]
      for _ in 0..<3 where !demo.isHittable { app.swipeUp() }
      XCTAssertTrue(demo.exists)
      XCTAssertEqual(demo.value as? String, "0")
      capture("settings-developer-\(appearance)")
    }
  }

  func testSettingsPreservesDeveloperModeAccessGates() async throws {
    try await startLab(["-voice-call-uploads", "<false/>", "-tuning-as-release", "YES", "-tuning-enabled", "NO"])
    try await openSettings()

    let developerRow = app.buttons["settings-developer"]
    for _ in 0..<3 where !developerRow.isHittable { app.swipeUp() }
    tap(developerRow)
    XCTAssertTrue(app.navigationBars["Developer"].waitForExistence(timeout: 5))
    let recording = app.switches["Record diagnostics"]
    XCTAssertTrue(recording.waitForExistence(timeout: 5) && recording.isEnabled)
    XCTAssertFalse(app.switches["diagnostics-motion-watch"].exists)
    XCTAssertFalse(app.switches["diagnostics-demo"].exists)

    let developer = app.switches["Developer Mode"]
    try await waitUntilStill([app.navigationBars["Developer"], developer])
    // XCTest's Switch is the full Form row; hit the actual trailing switch.
    developer.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    try await waitUntil { developer.value as? String == "1" && !recording.isEnabled }
    let demo = app.switches["diagnostics-demo"]
    for _ in 0..<3 where !demo.isHittable { app.swipeUp() }
    XCTAssertTrue(demo.exists)
  }

  func testSettingsOfferNoHeaderStyles() async throws {
    try await startLab(interfaceStyleArguments("dark") + [
      "-voice-call-uploads", "<true/>", "-tuning-enabled", "NO",
      "-session-header-preset", "G",
    ])
    try await openSettings()
    tap(app.buttons["settings-experimental"])
    XCTAssertTrue(app.navigationBars["Experimental"].waitForExistence(timeout: 5))
    for _ in 0..<4 { app.swipeUp() }
    XCTAssertFalse(app.staticTexts["Header Style"].exists)
    XCTAssertFalse(app.staticTexts["Appearance"].exists)
    XCTAssertFalse(app.switches["Force App Blur"].exists)
    tap(app.navigationBars["Experimental"].buttons.firstMatch)
    XCTAssertTrue(settingsBar.waitForExistence(timeout: 5))
    let developer = app.buttons["settings-developer"]
    for _ in 0..<4 where !developer.isHittable { app.swipeUp() }
    tap(developer)
    XCTAssertTrue(app.navigationBars["Developer"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.switches["Force App Blur"].exists)
    capture("experimental-without-header-style")
  }

  private func postEscape() {
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName("ai.opencode.lab.settings-escape" as CFString), nil, nil, true
    )
  }

  private func waitForCard(_ prefix: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if cardStatus.hasPrefix(prefix) { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTFail("The card never read \(prefix); it reads “\(cardStatus)”", file: file, line: line)
  }

  /// The session behind the drawer isn't refreshed by Settings opening and
  /// closing over it.
  func testSettingsDoesNotRefreshTheSessionBehindIt() async throws {
    try await startLab()
    XCTAssertTrue(transcriptList.waitForExistence(timeout: 10))
    try await openDrawer()
    try await Task.sleep(for: .seconds(2))
    let tasks = try await marks("session_task_started")
    let reads = try await messageReads()
    for _ in 0..<2 {
      tap(button("Settings"))
      XCTAssertTrue(settingsBar.waitForExistence(timeout: 5))
      try await Task.sleep(for: .milliseconds(700))
      tap(settingsBackButton)
      try await waitUntil { !self.settingsBar.exists }
    }
    try await Task.sleep(for: .seconds(2))
    let tasksAfter = try await marks("session_task_started")
    let readsAfter = try await messageReads()
    XCTAssertEqual(tasksAfter, tasks, "The session's task doesn't run again")
    XCTAssertEqual(readsAfter, reads, "Its messages aren't read again")
  }

  /// VoiceOver's escape on a pushed page goes back to Settings; only escape
  /// at the root closes it. With and without Reduce Motion.
  func testEscapeGoesBackOneLevel() async throws {
    for reduceMotion in [false, true] {
      try await startLab(reduceMotion ? ["-lab-reduce-motion", "YES"] : [])
      try await openSettings()
      tap(app.buttons["settings-experimental"])
      let advanced = app.navigationBars["Experimental"]
      XCTAssertTrue(advanced.waitForExistence(timeout: 5))
      try await Task.sleep(for: .milliseconds(600))
      postEscape()
      try await waitUntil { !advanced.exists }
      try await Task.sleep(for: .milliseconds(600))
      XCTAssertTrue(settingsBar.exists, "Escape on a page goes back to Settings (reduce motion: \(reduceMotion))")
      postEscape()
      try await waitUntil { !self.settingsBar.exists }
    }
  }

  /// A refused password reads Sign-in failed on the card, which offers Edit
  /// Server… (never a Retry that can't help), and that opens the form.
  func testARefusedPasswordOffersEditServer() async throws {
    try await startLab(interfaceStyleArguments("dark"))
    try await openSettings()
    try await waitForCard("Connected")
    _ = try await fixture(path: "/lab/auth", body: ["reject": true])
    try await waitForCard("Sign-in failed", timeout: 20)
    XCTAssertTrue(cardStatus.contains("HTTP 401"), cardStatus)
    let edit = app.buttons["connection-card-edit-server"]
    XCTAssertTrue(edit.waitForExistence(timeout: 3) && edit.isHittable)
    XCTAssertFalse(app.buttons["connection-card-retry"].exists, "No Retry: the same password can't succeed")
    try await Task.sleep(for: .seconds(1))
    capture("connection-card-sign-in-failed-dark")
    tap(card)
    XCTAssertTrue(app.buttons["server-page-edit-server"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Retry"].exists)
    tap(app.navigationBars.firstMatch.buttons.firstMatch)
    XCTAssertTrue(settingsBar.waitForExistence(timeout: 5))
    tap(edit)
    XCTAssertTrue(app.navigationBars["Edit Server"].waitForExistence(timeout: 5), "Edit Server… opens the form")
    _ = try await fixture(path: "/lab/auth", body: ["reject": false])
  }

  /// Switching from the server page stays in Settings: the card reads
  /// Switching, then the new server's first beat names it, Connected.
  func testSwitchingFromTheServerPagePlaysOnTheCard() async throws {
    let other = serverURL.replacingOccurrences(of: "127.0.0.1", with: "localhost")
    try await startLab(interfaceStyleArguments("dark"), environment: ["OPENCODE_LAB_EXTRA_SERVERS": other])
    try await openSettings()
    try await waitForCard("Connected")
    let before = card.label
    XCTAssertEqual(before, "Server 1")
    tap(card)
    // The Servers section names rows by friendly name: localhost reads Localhost.
    let row = app.buttons["settings-server-Localhost"]
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    // A slow link, so the switch is long enough to read.
    _ = try await fixture(path: "/lab/latency", body: ["ms": 700])
    tap(row)
    try await waitForCard("Switching", timeout: 5)
    XCTAssertTrue(settingsBar.exists, "Settings stays open for the switch")
    capture("connection-card-switching-dark")
    _ = try await fixture(path: "/lab/latency", body: ["ms": 0])
    try await waitForCard("Connected", timeout: 15)
    XCTAssertEqual(card.label, "Localhost", "The card names the new server: \(card.label)")
    XCTAssertTrue(settingsBar.exists, "Settings is still open on the new server")
    try await Task.sleep(for: .seconds(1))
    capture("connection-card-switched-dark")
  }
}
