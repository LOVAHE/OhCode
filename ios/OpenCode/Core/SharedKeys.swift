import ComposableArchitecture
import Dependencies
import Foundation
import Sharing
import Synchronization
import UIKit

nonisolated struct CachedHomeSnapshot: Codable, Equatable, Sendable {
  var serverID: String
  var snapshot: OpenCodeHomeSnapshot
  /// When the snapshot's running state was last known live; nil in caches
  /// written before it was recorded. A cold launch shows that state only
  /// while it is fresh (`HomeFeature.lastKnownActivityLifetime`).
  var capturedAt: Date? = nil
}

// swift-sharing persistence keys. `@Shared` replaces the hand-rolled
// UserDefaults clients: state reads stay synchronous, writes persist
// automatically, and tests get isolated in-memory storage for free.
//
// Anything carrying a password uses `.keychain` (see Keychain.swift);
// only non-secret preferences use file storage.

extension SharedKey where Self == KeychainKey<OpenCodeServer?>.Default {
  /// The last successfully connected server, restored on launch.
  static var savedServer: Self {
    Self[.keychain("saved-server"), default: nil]
  }
}

extension SharedKey where Self == KeychainKey<[OpenCodeServer]>.Default {
  /// Every server you've connected to, most recent first, so switching between
  /// a laptop and a tailnet box doesn't mean retyping credentials.
  static var savedServers: Self {
    Self[.keychain("saved-servers"), default: []]
  }
}

extension OpenCodeServer {
  /// Saves this as the last-used server at the top of the list. Unchanged
  /// values are not rewritten, so routine refreshes leave the keychain alone.
  /// An edited address no longer shares an ID with its old saved entry; replace
  /// that entry explicitly after the new connection has loaded.
  /// An entry already saved under the same addresses keeps its address order:
  /// the address that answered this time is `ServerLinkClient`'s, in memory,
  /// so a LAN address that won at home is never saved as the one to try first.
  func remember(replacing original: OpenCodeServer? = nil) {
    @Shared(.savedServer) var savedServer
    @Shared(.savedServers) var savedServers
    @Shared(.installHistory) var installHistory
    // What's on disk first: an edit's `original` came from Home, whose copy
    // may be at the address in use.
    let existing = savedServers.first { $0.persistenceID == persistenceID }
      ?? savedServer.flatMap { $0.persistenceID == persistenceID ? $0 : nil }
      ?? original.flatMap { $0.persistenceID == persistenceID ? $0 : nil }
    let entry = keepingAddressOrder(of: existing)
    if installHistory != .paired { $installHistory.withLock { $0 = .paired } }
    if savedServer != entry { $savedServer.withLock { $0 = entry } }
    guard savedServers.first != entry || original != nil else { return }
    $savedServers.withLock { servers in
      servers.removeAll { entry.supersedes($0) || $0.persistenceID == original?.persistenceID }
      servers.insert(entry, at: 0)
    }
  }

  /// Renames the saved entries for this server in place: a name is this
  /// iPhone's own label, so it never needs a reconnect or reorders the list.
  func rememberName() {
    @Shared(.savedServer) var savedServer
    @Shared(.savedServers) var savedServers
    if savedServer?.persistenceID == persistenceID, savedServer?.name != name {
      $savedServer.withLock { $0?.name = name }
    }
    guard savedServers.contains(where: { $0.persistenceID == persistenceID && $0.name != name }) else { return }
    $savedServers.withLock { servers in
      for index in servers.indices where servers[index].persistenceID == persistenceID {
        servers[index].name = name
      }
    }
  }
}

extension SharedKey where Self == AppStorageKey<Date?> {
  /// When the app last went to the background, cleared once it's back. A
  /// long enough gap opens a new session (`HomeFeature.newSessionAfterAway`),
  /// even when the system ended the app meanwhile.
  static var appLeftAt: Self {
    .appStorage("app-left-at")
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// Whether an iPad-wide window shows the sessions sidebar. On by default.
  static var sidebarShown: Self {
    Self[.appStorage("sidebar-shown"), default: true]
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// Whether the Return key sends the message (`true`) or inserts a
  /// new line (`false`, default). On a hardware keyboard, Command-Return always sends
  /// and Shift-Return always inserts a new line.
  nonisolated static var returnKeySends: Self {
    Self[.appStorage("return-key-sends"), default: false]
  }

  nonisolated static var sendVoiceAsAudio: Self {
    Self[.appStorage("send-voice-as-audio"), default: false]
  }
}

extension SharedKey where Self == AppStorageKey<DictationEngineChoice>.Default {
  nonisolated static var dictationEngine: Self {
    Self[.appStorage("dictation-engine"), default: .server]
  }
}

extension SharedKey where Self == AppStorageKey<String>.Default {
  nonisolated static var dictationLanguage: Self {
    Self[.appStorage("dictation-language"), default: ""]
  }

  nonisolated static var dictationKeyboardLanguage: Self {
    Self[.appStorage("dictation-keyboard-language"), default: ""]
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// The file viewer's Wrap Lines choice, kept across files and launches.
  /// Off by default.
  static var fileViewerWrapsLines: Self {
    Self[.appStorage("file-viewer-wraps-lines"), default: false]
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// Developer Mode: upload traces to the log server. Off by default. Keeps
  /// the key the voice-only switch used.
  nonisolated static var developerMode: Self {
#if APP_STORE
    // A key nothing in the App Store build sets: a switch a TestFlight
    // install left on stays off.
    Self[.appStorage("app-store-developer-mode"), default: false]
#else
    Self[.appStorage("voice-call-uploads"), default: false]
#endif
  }

  /// Developer Mode's Motion Watch: watches transcript and drawer motion
  /// while moving and records jumps with 2 s of surrounding frames. Off by
  /// default; ignored outside Debug and TestFlight with Developer Mode on.
  nonisolated static var motionWatch: Self {
    Self[.appStorage("developer-motion-watch"), default: false]
  }

  /// Touch Probe: records each touch on the session screen (views under the
  /// finger, gesture recognizer states, transcript movement) into the
  /// diagnostics timeline. Off by default; ignored outside Debug and TestFlight.
  nonisolated static var touchProbe: Self {
    Self[.appStorage("diagnostics-touch-probe"), default: false]
  }
}

extension SharedKey where Self == AppStorageKey<NewSessionStart>.Default {
  /// Settings › Sessions › Start In. Defaults to the server's default
  /// directory, as on Rune desktop.
  static var newSessionStart: Self {
    Self[.appStorage("new-session-start"), default: .defaultDirectory]
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// Whether the OpenCode Console sign-in earlier builds kept in the keychain
  /// has been deleted on this install.
  static var consoleSignInRemoved: Self {
    Self[.appStorage("console-sign-in-removed"), default: false]
  }
}

extension SharedKey where Self == KeychainKey<String?>.Default {

  /// The random key that owns this iPhone's uploaded traces; whoever
  /// has it can view them. Made on first upload.
  static var developerModeOwner: Self {
    Self[.keychain("voice-call-upload-owner"), default: nil]
  }
}

extension SharedKey where Self == BackgroundFileStorageKey<[String: CachedHomeSnapshot]>.Default {
  /// Each saved server's last Home snapshot, keyed by its persistence ID.
  /// Written off the main actor: every refresh and run start or end saves it.
  static var cachedHomeSnapshots: Self {
    Self[BackgroundFileStorageKey(.cachesDirectory.appending(component: "home-snapshots.json")), default: [:]]
  }
}

/// `.fileStorage(url)` (same file, same JSON, same `defaultFileStorage`)
/// whose writes never encode or touch the disk on the caller's thread.
/// `FileStorageKey` encodes on every change and writes its first one at
/// once, on the main actor mid-reducer. Here a change only records the
/// newest value; `BackgroundFileWriter` writes it within 500 ms, off the main
/// actor. A load before then reads the value still waiting, never the file
/// behind it, so the newest value always wins. Nothing else writes these
/// files, so there's no file watching.
nonisolated struct BackgroundFileStorageKey<Value: Codable & Sendable>: SharedKey {
  struct ID: Hashable, @unchecked Sendable {
    // `FileStorageKeyID` is a URL and a `FileStorage`, both `Sendable`.
    fileprivate let file: FileStorageKeyID
  }

  private let file: FileStorageKey<Value>

  init(_ url: URL) {
    file = .fileStorage(url)
  }

  var id: ID { ID(file: file.id) }

  func load(context: LoadContext<Value>, continuation: LoadContinuation<Value>) {
    if let waiting: Value = BackgroundFileWriter.shared.waiting(for: id) {
      continuation.resume(returning: waiting)
      return
    }
    file.load(context: context, continuation: continuation)
  }

  func subscribe(context _: LoadContext<Value>, subscriber _: SharedSubscriber<Value>) -> SharedSubscription {
    SharedSubscription {}
  }

  func save(_ value: Value, context _: SaveContext, continuation: SaveContinuation) {
    let file = file
    BackgroundFileWriter.shared.schedule(value, for: id) {
      // `.userInitiated` encodes and writes now, on this (the writer's) queue.
      file.save(value, context: .userInitiated, continuation: SaveContinuation("background file write") { _ in })
    }
    continuation.resume()
  }
}

/// Writes `BackgroundFileStorageKey` values on one utility queue: per file,
/// the newest value, at most every 500 ms. `BackgroundFileWrites.flush`
/// writes everything waiting now (the app leaving the foreground).
nonisolated final class BackgroundFileWriter: Sendable {
  fileprivate static let shared = BackgroundFileWriter()

  private struct Entry {
    var value: any Sendable
    var write: @Sendable () -> Void
    var generation: Int
  }

  /// A key's `id`; every `BackgroundFileStorageKey.ID` is `Sendable`.
  private struct FileKey: Hashable, @unchecked Sendable {
    let id: AnyHashable
  }

  private struct State {
    var entries: [FileKey: Entry] = [:]
    var scheduled: Set<FileKey> = []
    var generation = 0
    var writes = 0
    var writesOnMain = 0
  }

  private let state = Mutex(State())
  private let queue = DispatchQueue(label: "opencode.background-file-writes", qos: .utility)
  private let delay: DispatchTimeInterval = .milliseconds(500)

  fileprivate func waiting<Value>(for key: some Hashable & Sendable) -> Value? {
    let key = FileKey(id: AnyHashable(key))
    return state.withLock { $0.entries[key]?.value } as? Value
  }

  fileprivate func schedule(_ value: some Sendable, for key: some Hashable & Sendable, write: @escaping @Sendable () -> Void) {
    let key = FileKey(id: AnyHashable(key))
    let starts = state.withLock { state -> Bool in
      state.generation += 1
      state.entries[key] = Entry(value: value, write: write, generation: state.generation)
      return state.scheduled.insert(key).inserted
    }
    guard starts else { return }
    queue.asyncAfter(deadline: .now() + delay) { [self] in drain(key) }
  }

  /// Everything waiting, written now (on the queue, whoever asks).
  func flush() async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      queue.async { [self] in
        let keys = state.withLock { Array($0.entries.keys) }
        for key in keys { drain(key) }
        done.resume()
      }
    }
  }

  /// Writes made, and how many ran on the main thread (none should).
  var counts: (writes: Int, onMain: Int) {
    state.withLock { ($0.writes, $0.writesOnMain) }
  }

  private func drain(_ key: FileKey) {
    let entry = state.withLock { state -> Entry? in
      state.scheduled.remove(key)
      return state.entries[key]
    }
    guard let entry else { return }
    entry.write()
    let onMain = Thread.isMainThread
    state.withLock { state in
      state.writes += 1
      if onMain { state.writesOnMain += 1 }
      // A newer value that arrived meanwhile stays waiting for its own write.
      if state.entries[key]?.generation == entry.generation { state.entries[key] = nil }
    }
  }
}

/// Flushes `BackgroundFileStorageKey` writes (the app leaving the foreground).
nonisolated struct BackgroundFileWrites: Sendable {
  var flush: @Sendable () async -> Void
  /// Writes made so far, and how many ran on the main thread.
  var counts: @Sendable () -> (writes: Int, onMain: Int)
}

nonisolated extension BackgroundFileWrites: DependencyKey {
  static let liveValue = Self(
    flush: { await BackgroundFileWriter.shared.flush() },
    counts: { BackgroundFileWriter.shared.counts }
  )
  // Writes go to `defaultFileStorage`, in memory under test.
  static let testValue = liveValue
}

nonisolated extension DependencyValues {
  var backgroundFileWrites: BackgroundFileWrites {
    get { self[BackgroundFileWrites.self] }
    set { self[BackgroundFileWrites.self] = newValue }
  }
}

extension SharedKey where Self == FileStorageKey<CachedHomeSnapshot?>.Default {
  /// The single snapshot builds before `cachedHomeSnapshots` kept; read once
  /// at launch to carry it over.
  static var legacyCachedHomeSnapshot: Self {
    Self[.fileStorage(.cachesDirectory.appending(component: "home-snapshot.json")), default: nil]
  }
}

extension SharedKey where Self == FileStorageKey<Set<String>>.Default {
  /// Starred models pinned to the top of the model picker.
  static var favoriteModelIDs: Self {
    Self[.fileStorage(.documentsDirectory.appending(component: "favorite-models.json")), default: []]
  }

  static var manuallyUnreadSessionKeys: Self {
    Self[.fileStorage(.documentsDirectory.appending(component: "manually-unread-sessions.json")), default: []]
  }

  static var initializedInboxServerIDs: Self {
    Self[.fileStorage(.documentsDirectory.appending(component: "initialized-inbox-servers.json")), default: []]
  }

}

extension SharedKey where Self == BackgroundFileStorageKey<Set<String>>.Default {
  /// Phone-local, server-scoped (`serverID|sessionID`) like pins: muted
  /// sessions stay listed but never reach Catch Up or an unread badge.
  static var mutedSessionKeys: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "muted-sessions.json")), default: []]
  }

  /// Phone-local, server-scoped (`serverID|sessionID`) like pins: hidden
  /// sessions leave the drawer's list but still turn up in search.
  static var hiddenSessionKeys: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "hidden-sessions.json")), default: []]
  }
}

extension SharedKey where Self == InMemoryKey<Set<String>>.Default {
  /// Servers (by persistence ID) whose upload route is missing this launch.
  /// In memory only, so an updated server gets another chance next launch.
  static var uploadUnsupportedServerIDs: Self {
    Self[.inMemory("upload-unsupported-servers"), default: []]
  }
}

extension SharedKey where Self == BackgroundFileStorageKey<[String: Date]>.Default {
  /// Written off the main actor: launch marks the remembered session read
  /// while Home's state is built.
  static var sessionReadDates: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "session-read-dates.json")), default: [:]]
  }
}

nonisolated struct SessionSeenWatermark: Codable, Equatable, Sendable {
  var itemID: String?
  var viewedMilliseconds: Int64?
  var acknowledgedViewedMilliseconds: Int64?

  init(
    itemID: String? = nil,
    viewedMilliseconds: Int64? = nil,
    acknowledgedViewedMilliseconds: Int64? = nil
  ) {
    self.itemID = itemID
    self.viewedMilliseconds = viewedMilliseconds
    self.acknowledgedViewedMilliseconds = acknowledgedViewedMilliseconds
  }

  func isOlder(thanServerViewed serverViewed: Int64) -> Bool {
    guard serverViewed > 0 else { return false }
    let knownServerViewed = max(viewedMilliseconds ?? 0, acknowledgedViewedMilliseconds ?? 0)
    if knownServerViewed >= serverViewed {
      return false
    }
    if let itemID, let itemIsBefore = TranscriptTimeStamps.isBefore(serverViewed, id: itemID) {
      return itemIsBefore
    }
    if knownServerViewed > 0 {
      return serverViewed > knownServerViewed
    }
    return false
  }
}

nonisolated struct SessionSeenWatermarks: Codable, Equatable, Sendable {
  static let maximumEntries = 64

  var entries: [String: SessionSeenWatermark] = [:]
  var order: [String] = []

  subscript(key: String) -> SessionSeenWatermark? {
    entries[key]
  }

  mutating func set(_ watermark: SessionSeenWatermark, for key: String) {
    entries[key] = watermark
    order.removeAll { $0 == key }
    order.append(key)
    while order.count > Self.maximumEntries {
      let evicted = order.removeFirst()
      entries[evicted] = nil
    }
    if entries.count > order.count {
      let retained = Set(order)
      entries = entries.filter { retained.contains($0.key) }
    }
  }

  mutating func removeValue(forKey key: String) {
    entries[key] = nil
    order.removeAll { $0 == key }
  }
}

extension SharedKey where Self == BackgroundFileStorageKey<SessionSeenWatermarks>.Default {
  /// Compact read watermark per session (`serverID|sessionID` -> last seen item
  /// ID or timestamp), capped to recent sessions with LRU eviction so a cold
  /// launch into a session with new messages since it was last viewed still
  /// marks what arrived meanwhile. Written off the main actor: every switch
  /// and stream settlement can move it.
  static var sessionSeenWatermarks: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "session-seen-watermarks.json")), default: SessionSeenWatermarks()]
  }
}

extension SharedKey where Self == BackgroundFileStorageKey<[String: String]>.Default {
  /// Last root chat opened on each server. The transcript cache provides its
  /// first frame while the server snapshot revalidates in the background.
  /// Written off the main actor: a drawer tap saves it on its first frame.
  static var lastViewedSessionIDs: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "last-viewed-sessions.json")), default: [:]]
  }

  /// #381's Open at Launch (server persistence ID → session ID), read as
  /// `OpenAtLaunch.session` until `openAtLaunchChoices` holds the server.
  static var openAtLaunchSessionIDs: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "open-at-launch-sessions.json")), default: [:]]
  }

  /// Remembered reasoning variant per model (`model.id` → variant), restored
  /// when picking that model again. Saved as One Picker starts closing.
  static var modelVariants: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "model-variants.json")), default: [:]]
  }
}

extension SharedKey where Self == BackgroundFileStorageKey<[String: OpenAtLaunch]>.Default {
  /// Settings › Sessions › Open at Launch, per server persistence ID. A
  /// server with no entry reads `OpenAtLaunch.defaultChoice`.
  static var openAtLaunchChoices: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "open-at-launch.json")), default: [:]]
  }
}

extension SharedKey where Self == BackgroundFileStorageKey<[String]>.Default {
  static var pinnedSessionKeys: Self {
    // Keep the existing file so previously followed chats become pins on upgrade.
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "followed-sessions.json")), default: []]
  }

  /// Recently picked models (`model.id`), most recent first.
  static var recentModelIDs: Self {
    Self[BackgroundFileStorageKey(.documentsDirectory.appending(component: "recent-models.json")), default: []]
  }
}
