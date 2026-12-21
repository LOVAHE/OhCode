import ComposableArchitecture
import Dependencies
import Foundation
import Sharing
import Synchronization
import UIKit

extension SharedKey where Self == ProtectedTranscriptCacheKey.Default {
  static var cachedTranscriptSnapshots: Self {
    Self[ProtectedTranscriptCacheKey(), default: CachedTranscriptSnapshots()]
  }
}

nonisolated struct ProtectedTranscriptCacheKey: SharedKey {
  private let persistence: TranscriptCachePersistence

  init() {
    @Dependency(\.transcriptCachePersistence) var transcriptCachePersistence
    persistence = transcriptCachePersistence
  }

  var id: String { persistence.identity }

  func load(
    context: LoadContext<CachedTranscriptSnapshots>,
    continuation: LoadContinuation<CachedTranscriptSnapshots>
  ) {
    #if DEBUG
    if ProcessInfo.processInfo.environment["OPENCODE_LAB_RESET_TRANSCRIPT_CACHE"] == "1" {
      persistence.remove()
    }
    #endif
    continuation.resume(with: persistence.load(), context: context)
  }

  func subscribe(
    context _: LoadContext<CachedTranscriptSnapshots>,
    subscriber: SharedSubscriber<CachedTranscriptSnapshots>
  ) -> SharedSubscription {
    let stop = persistence.observe { subscriber.yield($0) }
    return SharedSubscription { stop() }
  }

  func save(
    _ value: CachedTranscriptSnapshots,
    context _: SaveContext,
    continuation: SaveContinuation
  ) {
    persistence.schedule(value)
    continuation.resume()
  }
}

nonisolated struct TranscriptCacheUsage: Equatable, Sendable {
  var key: StorageSessionKey
  var bytes: Int64
  var lastUsed: Date
  var title: String?
  var deletedOnServerAt: Date?
  var isProtected: Bool
}

@DependencyClient
nonisolated struct TranscriptCachePersistence: Sendable {
  var identity: String
  var load: @Sendable () -> CachedTranscriptSnapshots? = { nil }
  /// Reads and decodes the store off the main thread for the next `load`
  /// (`OpenCodeApp.init`, while UIKit connects the scene).
  var prefetch: @Sendable () -> Void = {}
  var schedule: @Sendable (_ snapshot: CachedTranscriptSnapshots) -> Void
  var flush: @Sendable () async -> Void
  var remove: @Sendable () -> Void
  var observe: @Sendable (_ onChange: @escaping @Sendable (CachedTranscriptSnapshots) -> Void) -> @Sendable () -> Void = { _ in {} }
  var evict: @Sendable (_ keys: Set<StorageSessionKey>) -> Void = { _ in }
  var usage: @Sendable () async -> [TranscriptCacheUsage] = { [] }
  var loadItems: @Sendable (_ key: StorageSessionKey) async -> [OpenCodeTranscriptItem]? = { _ in nil }
  var loadWindow: @Sendable (_ entry: CachedTranscriptSnapshots.Entry, _ before: CachedTranscriptSnapshots.Edge?) async -> CachedTranscriptSnapshots.Window? = { _, _ in nil }
}

nonisolated extension TranscriptCachePersistence: DependencyKey, TestDependencyKey {
  static let liveDirectory: URL = .applicationSupportDirectory
    .appending(component: "OpenCode", directoryHint: .isDirectory)
    .appending(component: "Transcripts", directoryHint: .isDirectory)
  static let legacyFile: URL = .applicationSupportDirectory
    .appending(component: "OpenCode", directoryHint: .isDirectory)
    .appending(component: "transcript-snapshots.json")

  static let liveValue = make(backing: .directory(TranscriptCacheDirectory(root: liveDirectory, legacy: legacyFile)))
  static var testValue: Self {
    #if DEBUG
    ProcessInfo.processInfo.environment["OPENCODE_LAB_MARKS_URL"] == nil
      ? make(storage: .inMemory())
      : liveValue
    #else
    make(storage: .inMemory())
    #endif
  }

  static func make(storage: ProtectedFileStorage, notifications: NotificationCenter = .default) -> Self {
    make(backing: .file(storage), notifications: notifications)
  }

  static func make(backing: TranscriptCacheBacking, notifications: NotificationCenter = .default) -> Self {
    let writer = TranscriptCacheWriter(write: backing.write, notifications: notifications)
    let prefetched = TranscriptCachePrefetch()
    let mirror = TranscriptCacheMirror(writer: writer)
    backing.onLateEntries { late in
      mirror.apply { snapshot in
        let known = Set(snapshot.entries.map(\.key))
        snapshot.entries += late.filter { !known.contains($0.key) }
        snapshot.evict()
      }
    }
    return Self(
      identity: backing.identity,
      load: {
        let value = prefetched.take() ?? backing.read()
        mirror.loaded(value)
        if let value, backing.needsWrite() { writer.schedule(value) }
        return value
      },
      prefetch: { prefetched.start(backing.read) },
      schedule: { snapshot in
        prefetched.discard()
        mirror.saved(snapshot)
        writer.schedule(snapshot)
      },
      flush: { writer.flush() },
      remove: {
        prefetched.discard()
        writer.remove {
          mirror.reset()
          backing.remove()
          CachedTranscriptSnapshots.encodingCache.clear()
        }
      },
      observe: { mirror.observe($0) },
      evict: { keys in
        guard !keys.isEmpty else { return }
        mirror.apply { $0.removeEntries(keys) }
      },
      usage: {
        let snapshot = mirror.latest
        return await Task.detached(priority: .utility) {
          let bytes = backing.bytes(snapshot)
          return snapshot.entries.map { entry in
            TranscriptCacheUsage(
              key: entry.key,
              bytes: Int64(bytes[entry.key] ?? 0),
              lastUsed: entry.recencyDate,
              title: entry.session?.title,
              deletedOnServerAt: entry.deletedOnServerAt,
              isProtected: entry.effectivePriority.isProtected
            )
          }
        }.value
      },
      loadItems: { key in
        guard let entry = mirror.latest.entries.first(where: { $0.key == key }) else { return nil }
        guard !entry.isLoaded else { return entry.items }
        let rows: [OpenCodeTranscriptItem]? = await Task.detached(priority: .utility) {
          guard let disk = backing.readItems(key) else { return entry.items.isEmpty ? nil : entry.items }
          return entry.items.isEmpty ? disk : CachedTranscriptSnapshots.merged(disk, entry.items)
        }.value
        guard !Task.isCancelled, mirror.latest.entries.first(where: { $0.key == key })?.itemsToken === entry.itemsToken else { return nil }
        return rows
      },
      loadWindow: { entry, edge in
        let read = Task.detached(priority: .userInitiated) {
          if entry.isLoaded { return CachedTranscriptSnapshots.Window.read(entry.items, before: edge) }
          return backing.readWindow(entry, edge)
        }
        return await withTaskCancellationHandler {
          await read.value
        } onCancel: {
          read.cancel()
        }
      }
    )
  }
}

nonisolated struct TranscriptCacheBacking: Sendable {
  var identity: String
  var read: @Sendable () -> CachedTranscriptSnapshots?
  var write: @Sendable (CachedTranscriptSnapshots) -> Bool
  var remove: @Sendable () -> Void
  var readItems: @Sendable (StorageSessionKey) -> [OpenCodeTranscriptItem]? = { _ in nil }
  var readWindow: @Sendable (CachedTranscriptSnapshots.Entry, CachedTranscriptSnapshots.Edge?) -> CachedTranscriptSnapshots.Window? = { _, _ in nil }
  var bytes: @Sendable (CachedTranscriptSnapshots) -> [StorageSessionKey: Int]
  var needsWrite: @Sendable () -> Bool = { false }
  var onLateEntries: @Sendable (_ handler: @escaping @Sendable ([CachedTranscriptSnapshots.Entry]) -> Void) -> Void = { _ in }

  static func file(_ storage: ProtectedFileStorage) -> Self {
    Self(
      identity: storage.identity,
      read: { storage.data().flatMap { try? JSONDecoder().decode(CachedTranscriptSnapshots.self, from: $0) } },
      write: { snapshot in
        guard let data = snapshot.encodedForPersistence() else {
          storage.remove()
          return true
        }
        return storage.set(data)
      },
      remove: { storage.remove() },
      bytes: { snapshot in
        Dictionary(snapshot.entries.map { entry in
          let bytes = switch CachedTranscriptSnapshots.encodingCache.encoded(entry) {
          case let .encoded(data)?: data.count
          case let .tooLarge(byteCount)?: byteCount
          case nil: 0
          }
          return (entry.key, bytes)
        }, uniquingKeysWith: { first, _ in first })
      }
    )
  }

  static func directory(_ directory: TranscriptCacheDirectory) -> Self {
    Self(
      identity: directory.root.path,
      read: { directory.read() },
      write: { directory.write($0) },
      remove: { directory.remove() },
      readItems: { directory.readItems($0) },
      readWindow: { directory.readWindow($0, before: $1) },
      bytes: { directory.bytes($0) },
      needsWrite: { directory.takeNeedsWrite() },
      onLateEntries: { directory.onLateEntries($0) }
    )
  }
}

nonisolated private final class TranscriptCacheMirror: Sendable {
  private struct State {
    var latest: CachedTranscriptSnapshots?
    var generation = 0
    var observers: [UUID: @Sendable (CachedTranscriptSnapshots) -> Void] = [:]
  }

  private let state = Mutex(State())
  private let writer: TranscriptCacheWriter

  init(writer: TranscriptCacheWriter) {
    self.writer = writer
  }

  var latest: CachedTranscriptSnapshots { state.withLock { $0.latest } ?? CachedTranscriptSnapshots() }

  func loaded(_ value: CachedTranscriptSnapshots?) {
    state.withLock { if $0.latest == nil { $0.latest = value } }
  }

  func saved(_ value: CachedTranscriptSnapshots?) {
    state.withLock { $0.latest = value }
  }

  func observe(_ onChange: @escaping @Sendable (CachedTranscriptSnapshots) -> Void) -> @Sendable () -> Void {
    let id = UUID()
    state.withLock { $0.observers[id] = onChange }
    return { [weak self] in _ = self?.state.withLock { $0.observers.removeValue(forKey: id) } }
  }

  func reset() {
    let generation = state.withLock { state in
      state.generation += 1
      state.latest = nil
      return state.generation
    }
    DispatchQueue.main.async { [self] in
      let observers = state.withLock { state in
        state.generation == generation && state.latest == nil ? Array(state.observers.values) : []
      }
      for observer in observers { observer(CachedTranscriptSnapshots()) }
    }
  }

  func apply(_ change: @escaping @Sendable (inout CachedTranscriptSnapshots) -> Void) {
    let generation = state.withLock { $0.generation }
    DispatchQueue.main.async { [self] in
      let (value, observers): (CachedTranscriptSnapshots, [@Sendable (CachedTranscriptSnapshots) -> Void]) = state.withLock { state in
        var value = state.latest ?? CachedTranscriptSnapshots()
        guard state.generation == generation else { return (value, []) }
        change(&value)
        state.latest = value
        writer.schedule(value)
        return (value, Array(state.observers.values))
      }
      for observer in observers { observer(value) }
    }
  }
}

/// One early read of the transcript cache, taken by the first `load`. A write
/// or removal first discards it, and a read that found nothing (a missing or
/// still-protected file) isn't used, so `load` reads the file itself then:
/// a prefetch never hands the store an older or emptier cache than a direct
/// read would (the cold-storage invariant in docs/performance.md).
nonisolated private final class TranscriptCachePrefetch: Sendable {
  private struct State {
    var started = false
    var spent = false
    var value: CachedTranscriptSnapshots?
  }

  private let state = Mutex(State())
  private let done = DispatchGroup()

  func start(_ read: @escaping @Sendable () -> CachedTranscriptSnapshots?) {
    let begins = state.withLock { state -> Bool in
      guard !state.started, !state.spent else { return false }
      state.started = true
      return true
    }
    guard begins else { return }
    done.enter()
    // The main thread may wait for it in `take`.
    DispatchQueue.global(qos: .userInteractive).async {
      let value = read()
      self.state.withLock { state in
        if !state.spent { state.value = value }
      }
      self.done.leave()
    }
  }

  func take() -> CachedTranscriptSnapshots? {
    let waits = state.withLock { state -> Bool in
      defer { if !state.started { state.spent = true } }
      return state.started && !state.spent
    }
    guard waits else { return nil }
    done.wait()
    return state.withLock { state in
      defer {
        state.spent = true
        state.value = nil
      }
      return state.value
    }
  }

  func discard() {
    state.withLock { state in
      state.spent = true
      state.value = nil
    }
  }
}

nonisolated extension DependencyValues {
  var transcriptCachePersistence: TranscriptCachePersistence {
    get { self[TranscriptCachePersistence.self] }
    set { self[TranscriptCachePersistence.self] = newValue }
  }
}

/// Writes the transcript cache at most every 500 ms. Its files are
/// `.completeFileProtection`, so while the phone is locked a write fails:
/// later snapshots then only replace the pending one, encoding nothing,
/// until protected data is available again or the app becomes active.
nonisolated final class TranscriptCacheWriter: @unchecked Sendable {
  private struct State {
    var pending: CachedTranscriptSnapshots?
    var generation = 0
    var task: Task<Void, Never>?
    var blocked = false
    /// Counts protected data coming back (and the app becoming active).
    var unlocks = 0

    /// Supersedes any write still waiting.
    mutating func nextGeneration() -> Int {
      generation += 1
      task?.cancel()
      task = nil
      return generation
    }
  }

  private let writeSnapshot: @Sendable (CachedTranscriptSnapshots) -> Bool
  private let state = Mutex(State())
  private let writing = Mutex(())
  private let notifications: NotificationCenter
  private var observers: [any NSObjectProtocol] = []

  init(write: @escaping @Sendable (CachedTranscriptSnapshots) -> Bool, notifications: NotificationCenter) {
    writeSnapshot = write
    self.notifications = notifications
    observers = [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification].map { name in
      notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.resume() }
    }
  }

  deinit { observers.forEach(notifications.removeObserver) }

  func schedule(_ snapshot: CachedTranscriptSnapshots) {
    let generation = state.withLock { state -> Int? in
      state.pending = snapshot
      return state.blocked ? nil : state.nextGeneration()
    }
    if let generation { scheduleWrite(generation) }
  }

  private func scheduleWrite(_ generation: Int) {
    let task = Task.detached { [weak self] in
      try? await Task.sleep(for: .milliseconds(500))
      guard !Task.isCancelled else { return }
      self?.writePending(generation: generation)
    }
    state.withLock { state in
      guard state.generation == generation else { task.cancel(); return }
      state.task = task
    }
  }

  /// Protected data is back: the snapshot held while locked writes now.
  private func resume() {
    let generation = state.withLock { state -> Int? in
      state.unlocks += 1
      guard state.blocked else { return nil }
      state.blocked = false
      return state.pending == nil ? nil : state.nextGeneration()
    }
    if let generation { scheduleWrite(generation) }
  }

  func remove(_ removeBacking: () -> Void) {
    writing.withLock { _ in
      removeBacking()
      state.withLock { state in
        _ = state.nextGeneration()
        state.pending = nil
        state.blocked = false
      }
    }
  }

  func flush() {
    writePending(generation: nil)
  }

  private func writePending(generation: Int?) {
    writing.withLock { _ in
      let pending = state.withLock { state -> CachedTranscriptSnapshots? in
        if let generation, state.generation != generation { return nil }
        guard !state.blocked else { return nil }
        if generation == nil { state.task?.cancel() }
        state.task = nil
        defer { state.pending = nil }
        return state.pending
      }
      write(pending)
    }
  }

  private func write(_ snapshot: CachedTranscriptSnapshots?) {
    guard let snapshot else { return }
    let unlocks = state.withLock { $0.unlocks }
    guard !writeSnapshot(snapshot) else { return }
    let retry = state.withLock { state -> Int? in
      if state.pending == nil { state.pending = snapshot }
      // Unlocked while this write was refused: that notification has come
      // and gone, so waiting for it would block until the next one.
      guard state.unlocks == unlocks else { return state.nextGeneration() }
      state.blocked = true
      return nil
    }
    if let retry { scheduleWrite(retry) }
  }
}

nonisolated struct ProtectedFileStorage: Hashable, Sendable {
  let identity: String
  private let url: URL?
  private let memory: Memory?

  static func live(_ url: URL) -> Self { Self(identity: url.path, url: url, memory: nil) }
  static func inMemory(_ memory: Memory = Memory()) -> Self { Self(identity: UUID().uuidString, url: nil, memory: memory) }

  func data() -> Data? {
    if let memory { return memory.value }
    return url.flatMap { try? Data(contentsOf: $0) }
  }

  /// Whether it was written. Fails while the phone is locked.
  @discardableResult
  func set(_ data: Data) -> Bool {
    if let memory { return memory.write(data) }
    guard let url else { return false }
    return Self.writeProtected(data, to: url)
  }

  static func writeProtected(_ data: Data, to url: URL) -> Bool {
    var directory = url.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try data.write(to: url, options: [.atomic, .completeFileProtection])
    } catch {
      AppLog.app.error("Couldn’t write shared value (\(data.count) bytes): \((error as NSError).domain) \((error as NSError).code)")
      return false
    }
    try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var fileURL = url
    do {
      try directory.setResourceValues(values)
      try fileURL.setResourceValues(values)
    } catch {
      AppLog.app.notice("Couldn’t exclude a cache file from backup: \((error as NSError).code)")
    }
    return true
  }

  static func removeIfPresent(_ url: URL) {
    do {
      try FileManager.default.removeItem(at: url)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      return
    } catch {
      AppLog.app.error("Couldn’t remove a cache file: \((error as NSError).domain) \((error as NSError).code)")
    }
  }

  func remove() {
    if let memory { memory.value = nil; return }
    if let url { Self.removeIfPresent(url) }
  }

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity }
  func hash(into hasher: inout Hasher) { hasher.combine(identity) }

  final class Memory: Sendable {
    private let storage = Mutex<Data?>(nil)
    private let refusing = Mutex(false)
    private let attempts = Mutex(0)
    var value: Data? {
      get { storage.withLock { $0 } }
      set { storage.withLock { $0 = newValue } }
    }
    /// Fails writes, as a locked phone does.
    var refusesWrites: Bool {
      get { refusing.withLock { $0 } }
      set { refusing.withLock { $0 = newValue } }
    }
    var writeAttempts: Int { attempts.withLock { $0 } }
    private let refused = Mutex<(@Sendable () -> Void)?>(nil)
    /// Runs as a write is refused, before the writer hears of it.
    var onRefusal: (@Sendable () -> Void)? {
      get { refused.withLock { $0 } }
      set { refused.withLock { $0 = newValue } }
    }

    fileprivate func write(_ data: Data) -> Bool {
      attempts.withLock { $0 += 1 }
      guard !refusesWrites else {
        onRefusal?()
        return false
      }
      value = data
      return true
    }
  }
}
