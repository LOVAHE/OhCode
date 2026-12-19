import Foundation
import Observation

@MainActor @Observable
final class ShareModel {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor

  enum Phase: Equatable {
    case loading
    /// Saved for the app; opening it is under way.
    case opening
    /// Saved for the app, but it couldn't be opened from here.
    case continueManually
    case nothingToShare
    case saveFailed
  }

  let targets: ShareTargets?
  private let store: ShareHandoffStore?
  private let conversation: String?
  private var images: [Data] = []
  private var files: [ComposerStagedFile] = []
  /// Shared text and links, in the order they were shared.
  private var sharedText: [String] = []
  var phase = Phase.loading

  init(targets: ShareTargets?, store: ShareHandoffStore?, conversation: String? = nil) {
    self.targets = targets
    self.store = store
    self.conversation = conversation
  }

  var hasContent: Bool {
    !images.isEmpty || !files.isEmpty || !sharedText.isEmpty
  }

  var target: ShareHandoff.Target? {
    targets.map { ShareComposition.target($0, conversation: conversation) }
  }

  var destinationTitle: String {
    if case let .session(id, _)? = target, let session = targets?.sessions.first(where: { $0.id == id }) {
      return session.title
    }
    return "New Session"
  }

  func load(_ providers: [NSItemProvider]) async {
    for provider in providers {
      switch await SharedItemLoader.load(
        provider,
        canAddImage: images.count < ShareHandoff.maximumImages,
        canAddFile: files.count < ShareHandoff.maximumFiles
      ) {
      case let .image(jpeg?):
        images.append(jpeg)
      case let .file(file?):
        files.append(file)
      case let .text(text?):
        // Safari shares a page as both its link and plain text, sometimes
        // differing only by tracking parameters such as `utm_campaign=safari_share_1`.
        ShareComposition.appendSharedText(text, to: &sharedText)
      case .image(nil), .file(nil), .text(nil), nil:
        break
      }
    }
  }

  /// Removes this extension's temporary copies; a handoff has its own.
  func discardFiles() {
    for file in files { ComposerFileStaging.discard(file.url) }
  }

  func saveForApp() -> Bool {
    guard let targets, let store, let target, hasContent else { return false }
    let imageIDs = images.map { _ in UUID() }
    let handoff = ShareComposition.handoff(
      serverID: targets.serverID, target: target, text: ShareComposition.text(shared: sharedText),
      imageIDs: imageIDs, files: files
    )
    do {
      try store.save(handoff, images: images, files: files.map(\.url))
      discardFiles()
      phase = .opening
      return true
    } catch {
      phase = .saveFailed
      return false
    }
  }
}
