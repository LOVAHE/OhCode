import Testing
import UIKit
@testable import OpenCode

@Suite struct TranscriptEarlierHistoryRearmTests {
  @MainActor
  @Test func cachedOpenScrollingDuringInFlightRefreshRearmsWhenFreshnessUnlocksHistory() throws {
    let items = (0..<8).map { OpenCodeTranscriptItem.userText(id: "m\($0)", text: "Message \($0)") }
    var sent: [SessionFeature.Action] = []
    var config = TranscriptListViewController.Configuration(
      sessionID: "cached-rearm", historyGeneration: 0, entries: TranscriptEntry.build(from: items),
      hasEarlierItems: true, isLoadingEarlier: false, earlierHistoryError: nil, isLoading: false,
      isRunning: false, hasPendingRequests: false, isDraft: false, queuedInputs: [], sentItemID: nil, sendGeneration: 0
    )
    let controller = TranscriptListViewController(
      configuration: config, composerHeight: 80,
      scrollEdgeBridge: SessionScrollEdgeBridge(), top: .init(), reduceMotion: true,
      setShowsJumpButton: { _ in }, dismissKeyboard: {}, onPreviewImage: { _ in },
      send: { sent.append($0) }
    )
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true }
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.layoutIfNeeded()
    let scroll = try #require(controller.view as? UICollectionView)
    scroll.layoutIfNeeded()
    _ = controller.view.snapshotView(afterScreenUpdates: true)

    let nudgeY = max(-scroll.adjustedContentInset.top, listBottom(scroll) - 0.5)
    controller.scrollViewWillBeginDragging(scroll)
    scroll.setContentOffset(CGPoint(x: 0, y: nudgeY), animated: false)
    controller.scrollViewDidScroll(DraggingScrollView())
    controller.settleUserScroll(contentArrived: false)
    #expect(sent.filter { $0 == .showEarlierTapped }.count == 1)

    config.hasEarlierItems = false
    controller.update(configuration: config, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0)
    config.hasEarlierItems = true
    controller.update(configuration: config, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0)

    scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
    controller.scrollViewDidScroll(DraggingScrollView())
    #expect(sent.filter { $0 == .showEarlierTapped }.count >= 2)
  }
}
