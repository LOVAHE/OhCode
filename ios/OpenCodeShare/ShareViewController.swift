import Intents
import SwiftUI
import UIKit

/// The share sheet's principal class: reads what was shared, hands it to
/// the app (ShareHandoff.swift) and opens the app on it, with the items in
/// the composer and Send to beside it.
final class ShareViewController: UIViewController {
  private var model: ShareModel?
  private var loading: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    // A Share Sheet suggestion names its session (`ShareSuggestion`).
    let conversation = (extensionContext?.intent as? INSendMessageIntent)?.conversationIdentifier
    let model = ShareModel(targets: ShareTargets.load(), store: ShareHandoffStore.live, conversation: conversation)
    self.model = model
    let host = UIHostingController(rootView: ShareView(
      model: model,
      onCancel: { [weak self] in
        guard let self, !self.completed else { return }
        self.completed = true
        model.discardFiles()
        self.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
      },
      onDone: { [weak self] in self?.finish() }
    ))
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)

    guard model.targets != nil else { return }
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
      .flatMap { $0.attachments ?? [] }
    loading = Task { [weak self] in
      await model.load(providers)
      guard !Task.isCancelled else { return }
      guard model.hasContent else {
        model.phase = .nothingToShare
        return
      }
      self?.continueInApp()
    }
  }

  /// However the sheet goes (a swipe down included), its own copies of
  /// shared files go with it; a saved share keeps its own.
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    loading?.cancel()
    model?.discardFiles()
  }

  /// The request completes or cancels once.
  private var completed = false

  private func finish() {
    guard !completed else { return }
    completed = true
    extensionContext?.completeRequest(returningItems: nil)
  }

  /// Saves the share for the app, then opens the app on it. A share
  /// extension has no API to open its app: like Telegram's Share to Story
  /// and Bluesky's extension, it asks the `UIApplication` found up the
  /// responder chain. Apple may close that path, so a notification to tap
  /// stands in when the app doesn't open.
  private func continueInApp() {
    guard let model, !completed, model.saveForApp() else { return }
    let title = model.destinationTitle
    openApp(ShareConversation.continueURL) { [weak self] opened in
      Task { @MainActor in
        if opened {
          self?.finish()
        } else if await ShareNotifier.continueInApp(title: title) {
          self?.finish()
        } else {
          model.phase = .continueManually
        }
      }
    }
  }

  private func openApp(_ url: URL, completion: @escaping @Sendable (Bool) -> Void) {
#if APP_STORE
    // The App Store build skips the responder-chain open: the notification opens the app.
    completion(false)
#else
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication {
        application.open(url, options: [:], completionHandler: completion)
        return
      }
      responder = current.next
    }
    completion(false)
#endif
  }
}
