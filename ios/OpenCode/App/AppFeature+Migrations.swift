import ComposableArchitecture
import Foundation

/// Preferences saved by earlier builds, moved once as the app starts (`.task`).
extension AppFeature {
  func migrateSettingsIfNeeded(savedServers: [OpenCodeServer]) {
    recordInstallHistory(savedServers: savedServers)
    ExperimentalFeature.removeRetiredSwitches(in: defaultAppStorage)
    ExperimentalFeature.adoptNewExperimentsIntoAll()
    removeRetiredShareSendingIfNeeded()
    removeRetiredOrbStyles()
    removeConsoleSignInIfNeeded()
  }

  /// The retired orb style pick and saved presets go.
  private func removeRetiredOrbStyles() {
    defaultAppStorage.removeObject(forKey: Self.retiredOrbStyleKey)
    let presets = Self.retiredOrbPresetsURL
    guard FileManager.default.fileExists(atPath: presets.path) else { return }
    do {
      try FileManager.default.removeItem(at: presets)
    } catch {
      AppLog.app.error("Couldn’t remove retired orb presets: \(OpenCodeClient.logDescription(error))")
    }
  }

  static let retiredOrbStyleKey = "living-orb-style"
  static let retiredOrbPresetsURL = URL.documentsDirectory.appending(component: "living-orb-presets.json")

  /// Records once whether this is a new install (t485). Anything an earlier
  /// build saved (a server, a one-time migration's marker) makes it an
  /// upgrade, which counts as having paired. Removing servers never resets it.
  private func recordInstallHistory(savedServers: [OpenCodeServer]) {
    @Shared(.installHistory) var history
    guard history == .unrecorded else { return }
    @Shared(.savedServer) var savedServer
    let upgrading = !savedServers.isEmpty || savedServer != nil
      || InstallHistory.legacyMarkers.contains { defaultAppStorage.object(forKey: $0) != nil }
    if upgrading {
      $history.withLock { $0 = .paired }
      return
    }
    $history.withLock { $0 = .fresh }
    AppLog.app.info("fresh install recorded")
  }

  /// Earlier builds signed in to OpenCode Console here for GPT-Live: that
  /// sign-in leaves the keychain once.
  private func removeConsoleSignInIfNeeded() {
    @Shared(.consoleSignInRemoved) var removed = false
    guard !removed else { return }
    $removed.withLock { $0 = true }
    @Dependency(\.keychainStorage) var keychainStorage
    keychainStorage.remove("console-account")
  }

  private func removeRetiredShareSendingIfNeeded() {
    @Shared(.shareSendingRetired) var retired = false
    guard !retired else { return }
    $retired.withLock { $0 = true }
    shareInbox.removeRetiredSendingData()
  }
}

/// What this install has been through, recorded on its first launch of a
/// build that knows (t485) and kept when servers are removed.
nonisolated enum InstallHistory: String, Sendable {
  /// Not yet recorded: the first launch of this build is still starting.
  case unrecorded
  /// Started on this build and hasn't saved a computer yet.
  case fresh
  /// Has saved a computer, now or on an earlier build.
  case paired

  /// Preferences every launch of earlier builds wrote, so their presence
  /// marks an upgrade even with no server left.
  static let legacyMarkers = ["console-sign-in-removed", "voice-engine-migrated-to-gpt-live"]
}

extension SharedKey where Self == AppStorageKey<InstallHistory>.Default {
  static var installHistory: Self {
    Self[.appStorage("install-history"), default: .unrecorded]
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  static var shareSendingRetired: Self {
    Self[.appStorage("share-sending-retired"), default: false]
  }
}

/// Saved state earlier builds left that Home reads as it restores the saved
/// server, so it moves in `State.init`, before that.
extension AppFeature.State {
  mutating func migrateBeforeRestore() {
    // Builds before per-server caches kept one snapshot.
    @Shared(.legacyCachedHomeSnapshot) var legacy: CachedHomeSnapshot?
    if let legacyCache = legacy {
      if cachedHomeSnapshots[legacyCache.serverID] == nil {
        $cachedHomeSnapshots.withLock { $0[legacyCache.serverID] = legacyCache }
      }
      $legacy.withLock { $0 = nil }
    }
    @Dependency(\.defaultAppStorage) var defaults
    Self.retireNewMessagesDivider(in: defaults)
  }

  /// New Messages Divider is always on now. While it was switched off, earlier
  /// builds stopped saving seen watermarks, so the saved ones are stale and
  /// would bring read replies back under New. Cleared once, they fall back to
  /// the server's viewed time.
  static func retireNewMessagesDivider(in defaults: UserDefaults) {
    let key = "experimental-new-messages-divider"
    guard defaults.object(forKey: key) != nil else { return }
    if !defaults.bool(forKey: key) {
      @Shared(.sessionSeenWatermarks) var watermarks
      AppLog.app.notice("Cleared \(watermarks.entries.count) seen watermarks saved with the divider off")
      $watermarks.withLock { $0 = SessionSeenWatermarks() }
    }
    defaults.removeObject(forKey: key)
  }
}
