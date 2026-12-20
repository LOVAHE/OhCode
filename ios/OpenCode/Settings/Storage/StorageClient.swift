import ComposableArchitecture
import Foundation
import ImageIO
import Synchronization
import UIKit

nonisolated struct StorageItem: Equatable, Identifiable, Sendable {
  enum Kind: Equatable, Sendable { case image, file }

  var kind: Kind
  var url: URL
  var removable: URL
  var name: String
  var bytes: Int64
  var lastUsed: Date
  var session: StorageSessionKey?

  var id: String { removable.path }
}

nonisolated struct StorageSessionUsage: Equatable, Identifiable, Sendable {
  var key: StorageSessionKey?
  var title: String
  var conversationBytes: Int64 = 0
  var imageBytes: Int64 = 0
  var fileBytes: Int64 = 0
  var isDeletedOnServer = false

  var id: String { key.map { "\($0.serverID)|\($0.sessionID)" } ?? "unknown" }
  var total: Int64 { conversationBytes + imageBytes + fileBytes }
}

nonisolated struct StorageReport: Equatable, Sendable {
  var categories: [StorageCategory: Int64] = [:]
  var freeDiskBytes: Int64?
  var totalDiskBytes: Int64?
  var sessions: [StorageSessionUsage] = []
  var images: [StorageItem] = []
  var files: [StorageItem] = []

  var total: Int64 { categories.values.reduce(0, +) }

  struct DiskUsage: Equatable, Sendable {
    var app: Int64
    var used: Int64
    var capacity: Int64
  }

  var diskUsage: DiskUsage? {
    guard let capacity = totalDiskBytes, capacity > 0, let freeDiskBytes else { return nil }
    let app = min(capacity, max(0, total))
    let used = max(app, capacity - max(0, freeDiskBytes))
    return DiskUsage(app: app, used: used, capacity: capacity)
  }

  func bytes(_ category: StorageCategory) -> Int64 { categories[category] ?? 0 }
}

nonisolated struct StorageClient: Sendable {
  var report: @Sendable (_ titles: [StorageSessionKey: String], _ openDrafts: Set<ComposerDraftKey>) async -> StorageReport = { _, _ in StorageReport() }
  var clear: @Sendable (_ categories: Set<StorageCategory>, _ openDrafts: Set<ComposerDraftKey>) async -> Void = { _, _ in }
  var removeItems: @Sendable (_ items: [StorageItem]) async -> Void = { _ in }
  var removeMedia: @Sendable (_ sessions: Set<StorageSessionKey?>) async -> Void = { _ in }
  var enforce: @Sendable () async -> Void = {}
  var removeServer: @Sendable (_ serverID: String) -> Void = { _ in }
  var startMaintenance: @Sendable () -> Void = {}
}

nonisolated extension StorageClient: DependencyKey, TestDependencyKey {
  static var liveValue: Self {
    @Dependency(\.transcriptCachePersistence) var transcripts
    @Dependency(\.mediaReferenceClient) var media
    @Dependency(\.transcriptImageCache) var images
    @Dependency(\.composerPersistence) var composer
    @Dependency(\.diagnostics) var diagnostics
    @Dependency(\.linkPreviewClient) var links
    @Dependency(\.projectIconClient) var icons
    let engine = StorageEngine(roots: .live, transcripts: transcripts, composer: composer) { [diagnostics] in
      PerfStore.live.clearReports()
      diagnostics.clear()
      diagnostics.waitForClear()
    }
    let diskChanged = media.diskChanged
    let enforce: @Sendable () async -> Void = {
      await Task.detached(priority: .utility) {
        if await engine.enforce(policy: .current(), now: Date()) { diskChanged() }
      }.value
    }
    return Self(
      report: { titles, openDrafts in
        await Task.detached(priority: .userInitiated) {
          await engine.report(titles: titles, openDrafts: openDrafts)
        }.value
      },
      clear: { [media, images, links, icons] categories, openDrafts in
        await Task.detached(priority: .userInitiated) {
          if categories.contains(.images) {
            await media.purgeCache()
            images.clear()
            await AgentImagePreviews.shared.purgeCache()
            AgentImageSizeCache.live.clear()
          }
          if categories.contains(.files) { URLCache.shared.removeAllCachedResponses() }
          if categories.contains(.linkPreviews) {
            await links.purgeCache()
            await icons.purgeCache()
          }
          await engine.clear(categories, openDrafts: openDrafts)
        }.value
      },
      removeItems: { items in
        await Task.detached(priority: .userInitiated) { engine.remove(items) }.value
        if items.contains(where: { $0.kind == .image }) { diskChanged() }
      },
      removeMedia: { sessions in
        await Task.detached(priority: .userInitiated) { engine.removeMedia(sessions) }.value
        diskChanged()
      },
      enforce: enforce,
      removeServer: { serverID in
        StorageAttribution.forgetServer(serverID)
        Task.detached(priority: .utility) {
          engine.removeMedia(where: { $0?.serverID == serverID })
          diskChanged()
        }
      },
      startMaintenance: { StorageMaintenance.shared.start(enforce) }
    )
  }

  static let testValue = Self()
}

nonisolated extension DependencyValues {
  var storage: StorageClient {
    get { self[StorageClient.self] }
    set { self[StorageClient.self] = newValue }
  }
}

nonisolated private final class StorageMaintenance: Sendable {
  fileprivate static let shared = StorageMaintenance()

  private struct State {
    var started = false
    var running = false
    var observer: (any NSObjectProtocol)?
  }

  private let state = Mutex(State())

  func start(_ enforce: @escaping @Sendable () async -> Void) {
    let begins = state.withLock { state -> Bool in
      defer { state.started = true }
      return !state.started
    }
    guard begins else { return }
    let run: @Sendable () -> Void = { [self] in
      let claims = state.withLock { state -> Bool in
        defer { state.running = true }
        return !state.running
      }
      guard claims else { return }
      Task.detached(priority: .utility) {
        await enforce()
        self.state.withLock { $0.running = false }
      }
    }
    state.withLock { state in
      let observer = NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
      ) { _ in run() }
      state.observer = observer
    }
    Task.detached(priority: .utility) {
      try? await Task.sleep(for: .seconds(20))
      run()
    }
  }
}

nonisolated enum StorageThumbnails {
  static func load(_ url: URL, pixels: Int) async -> UIImage? {
    await Task.detached(priority: .utility) {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: pixels,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }.value
  }
}
