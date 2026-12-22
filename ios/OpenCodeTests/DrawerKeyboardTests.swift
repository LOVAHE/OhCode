import ComposableArchitecture
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

struct DrawerKeyboardTests {
  @Test
  func theDrawerClosesOntoTheSessionChosenNotTheOneStillShowing() {
    let closing = DrawerKeyboard.closingSession(chosen: "ses_b", shown: "ses_a")
    #expect(closing == "ses_b")
    #expect(DrawerKeyboard.closingSession(chosen: nil, shown: "ses_a") == "ses_a")
  }

  @Test
  @MainActor
  func drawerYieldsToTabBarAndDescendants() {
    let tabBar = UITabBar()
    let child = UIView()
    let nested = UIView()
    tabBar.addSubview(child)
    child.addSubview(nested)
    let plain = UIView()
    let plainChild = UIView()
    plain.addSubview(plainChild)

    for presented in [false, true] {
      #expect(DirectionalPanGestureRecognizer.yieldsToNavigation(from: tabBar, drawerPresented: presented))
      #expect(DirectionalPanGestureRecognizer.yieldsToNavigation(from: child, drawerPresented: presented))
      #expect(DirectionalPanGestureRecognizer.yieldsToNavigation(from: nested, drawerPresented: presented))
      #expect(!DirectionalPanGestureRecognizer.yieldsToNavigation(from: plain, drawerPresented: presented))
      #expect(!DirectionalPanGestureRecognizer.yieldsToNavigation(from: plainChild, drawerPresented: presented))
      #expect(!DirectionalPanGestureRecognizer.yieldsToNavigation(from: nil, drawerPresented: presented))
    }
  }

  @Test
  @MainActor
  func drawerYieldsUntilTheLastPageIsPopped() {
    let navigation = UINavigationController(rootViewController: UIViewController())
    let content = UIView()
    navigation.view.addSubview(content)
    func yields() -> Bool {
      DirectionalPanGestureRecognizer.yieldsToNavigation(from: content, drawerPresented: false)
    }

    #expect(!yields())
    navigation.pushViewController(UIViewController(), animated: false)
    #expect(yields())
    #expect(!DirectionalPanGestureRecognizer.yieldsToNavigation(from: content, drawerPresented: true))
    navigation.pushViewController(UIViewController(), animated: false)
    navigation.popViewController(animated: false)
    #expect(yields())
    navigation.popViewController(animated: false)
    #expect(!yields())
  }
}

@MainActor
@Suite(.serialized)
struct DrawerKeyboardHoldTests {
  private final class FieldBox {
    var field: UITextField?
  }

  private struct FieldProbe: UIViewRepresentable {
    let box: FieldBox
    func makeUIView(context: Context) -> UITextField {
      let field = UITextField()
      box.field = field
      return field
    }
    func updateUIView(_ field: UITextField, context: Context) {}
  }

  private struct Harness {
    let controller: SessionDrawerViewController<FieldProbe, Color, Color, Color>
    let window: UIWindow
    let field: UITextField

    init(reducedMotion: Bool = true) throws {
      let box = FieldBox()
      controller = SessionDrawerViewController(
        content: FieldProbe(box: box), drawer: Color.black, chrome: Color.gray,
        preview: { _ in Color.white }, width: 330, reducedMotion: reducedMotion, isPresented: false
      )
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.rootViewController = controller
      window.makeKeyAndVisible()
      controller.view.layoutIfNeeded()
      field = try #require(box.field)
      #expect(field.becomeFirstResponder())
    }

    var contentHost: UIViewController? { controller.children.last }
    var keysAway: Bool { field.inputView != nil }

    func postKeyboardWillShow() {
      let bounds = window.screen.bounds
      let keyboardFrame = CGRect(x: 0, y: bounds.maxY - 300, width: bounds.width, height: 300)
      NotificationCenter.default.post(
        name: UIResponder.keyboardWillShowNotification,
        object: window.screen,
        userInfo: [
          UIResponder.keyboardFrameEndUserInfoKey: keyboardFrame,
          UIResponder.keyboardAnimationDurationUserInfoKey: 0.25,
          UIResponder.keyboardAnimationCurveUserInfoKey: UIView.AnimationCurve.easeInOut.rawValue,
        ]
      )
    }

    func postKeyboardDidHide() {
      NotificationCenter.default.post(
        name: UIResponder.keyboardDidHideNotification,
        object: window.screen,
        userInfo: [
          UIResponder.keyboardFrameEndUserInfoKey: CGRect.zero,
          UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
          UIResponder.keyboardAnimationCurveUserInfoKey: UIView.AnimationCurve.easeInOut.rawValue,
        ]
      )
    }

    func close() {
      field.resignFirstResponder()
      controller.viewDidDisappear(false)
      window.rootViewController = nil
      window.isHidden = true
      NotificationCenter.default.post(
        name: UIResponder.keyboardWillChangeFrameNotification,
        object: nil,
        userInfo: [
          UIResponder.keyboardFrameEndUserInfoKey: CGRect.zero,
          UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
          UIResponder.keyboardAnimationCurveUserInfoKey: UIView.AnimationCurve.easeInOut.rawValue,
        ]
      )
    }
  }

  @Test func openingDrawerDismissesContentFocusAndKeepsInputViewUntouched() throws {
    let harness = try Harness(reducedMotion: false)
    defer { harness.close() }
    harness.controller.contentSessionID = "ses_a"

    harness.controller.setPresented(true, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == false)

    harness.controller.setPresented(false, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == true)
  }

  @Test func closingDrawerReleasesTheScaledCardsSafeAreaCompensation() throws {
    let harness = try Harness(reducedMotion: false)
    defer { harness.close() }
    let controller = harness.controller
    controller.setPresented(true, animated: false)
    controller.contentHost.additionalSafeAreaInsets = UIEdgeInsets(top: 22, left: 0, bottom: 22, right: 0)
    controller.setPresented(false, animated: false)
    #expect(controller.contentHost.additionalSafeAreaInsets == .zero)
    controller.holdContentSafeArea()
    #expect(controller.contentHost.additionalSafeAreaInsets == .zero)
  }

  @Test func openingDrawerWithReducedMotionDismissesFocusAndDoesNotRestoreOnSameSession() throws {
    let harness = try Harness(reducedMotion: true)
    defer { harness.close() }
    harness.controller.contentSessionID = "ses_a"

    harness.controller.setPresented(true, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == false)

    harness.controller.setPresented(false, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == true)
  }

  @Test func openingSidebarDismissesContentFocusAndDoesNotRestoreOnClose() throws {
    let harness = try Harness(reducedMotion: false)
    defer { harness.close() }

    harness.controller.setSidebar(true, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)

    harness.controller.setSidebar(false, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
  }

  @Test func switchingSessionWhileDrawerOpenKeepsKeyboardDismissed() throws {
    let harness = try Harness()
    defer { harness.close() }
    harness.controller.contentSessionID = "ses_a"

    harness.controller.setPresented(true, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == false)

    harness.controller.contentSessionID = "ses_b"
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(!DrawerKeyboardHold.excludesKeyboard)

    harness.controller.setPresented(false, animated: false)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == true)
    #expect((harness.contentHost as? UIHostingController<FieldProbe>)?.safeAreaRegions == .all)
  }

  @Test func panGestureIsBlockedWhileSoftwareKeyboardIsVisibleAndRestoresAfterHide() async throws {
    let harness = try Harness(reducedMotion: false)
    defer {
      harness.postKeyboardDidHide()
      harness.close()
    }

    harness.postKeyboardDidHide()
    try await Task.sleep(for: .milliseconds(50))
    #expect(!DrawerKeyboardMonitor.shared.isKeyboardOnScreen)
    #expect(harness.controller.gestureRecognizerShouldBegin(harness.controller.panRecognizer))

    harness.postKeyboardWillShow()
    #expect(DrawerKeyboardMonitor.shared.isKeyboardOnScreen)
    #expect(!harness.controller.gestureRecognizerShouldBegin(harness.controller.panRecognizer))

    NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil)
    #expect(DrawerKeyboardMonitor.shared.isKeyboardOnScreen, "The keys are still sliding away")
    #expect(harness.controller.gestureRecognizerShouldBegin(harness.controller.panRecognizer), "A swipe need not wait for them")

    harness.postKeyboardWillShow()
    #expect(!harness.controller.gestureRecognizerShouldBegin(harness.controller.panRecognizer), "Back up, it blocks again")

    harness.postKeyboardDidHide()
    try await Task.sleep(for: .milliseconds(50))
    #expect(!DrawerKeyboardMonitor.shared.isKeyboardOnScreen)
    #expect(harness.controller.gestureRecognizerShouldBegin(harness.controller.panRecognizer))
  }

  @Test func beginDragDismissesFocusWithoutReplacingInputView() throws {
    let harness = try Harness()
    defer { harness.close() }

    harness.controller.beginDrag()
    harness.controller.drag(translation: 120)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == false)

    harness.controller.endDrag(velocity: -600)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
    #expect(harness.contentHost?.view.isUserInteractionEnabled == true)
  }

  @Test func drawerInputFieldCanFocusWhileDrawerIsOpen() throws {
    let harness = try Harness()
    defer { harness.close() }

    harness.controller.setPresented(true, animated: false)
    #expect(!harness.field.isFirstResponder)

    let drawerView = try #require(harness.controller.children.first?.view)
    let input = UITextField()
    drawerView.addSubview(input)
    defer { input.removeFromSuperview() }
    #expect(input.becomeFirstResponder())
    #expect(!harness.keysAway)
    input.resignFirstResponder()
  }

  @Test func drawerLeavingScreenClearsSearchExclusionAndKeepsInputViewUntouched() throws {
    let harness = try Harness()
    defer { harness.close() }

    harness.controller.setPresented(true, animated: false)
    DrawerKeyboardHold.setDrawerSearching(true)
    #expect(DrawerKeyboardHold.excludesKeyboard)

    harness.controller.viewDidDisappear(false)
    #expect(!DrawerKeyboardHold.excludesKeyboard)
    #expect(!harness.field.isFirstResponder)
    #expect(!harness.keysAway)
  }

  @Test func drawerSearchExcludesTheKeyboardFromTheSessionCardUntilItHides() throws {
    let earlier = try Harness()
    defer { earlier.close() }
    earlier.field.resignFirstResponder()

    let harness = try Harness()
    defer { harness.close() }
    harness.field.resignFirstResponder()
    harness.controller.setPresented(true, animated: false)
    let drawerView = try #require(harness.controller.children.first?.view)
    let search = UITextField()
    drawerView.addSubview(search)
    defer { search.removeFromSuperview() }

    DrawerKeyboardHold.setDrawerSearching(true)
    #expect(search.becomeFirstResponder())
    #expect(DrawerKeyboardHold.excludesKeyboard, "Drawer search excludes the keyboard from the peeking session card")
    #expect((harness.contentHost as? UIHostingController<FieldProbe>)?.safeAreaRegions == .container)

    DrawerKeyboardHold.setDrawerSearching(false)
    #expect(DrawerKeyboardHold.excludesKeyboard, "The exclusion holds while the drawer search keyboard is still dismissing")
    search.resignFirstResponder()
    NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
    #expect(!DrawerKeyboardHold.excludesKeyboard, "Once the keyboard has hidden, the session card takes keyboard safe areas again")
    #expect((harness.contentHost as? UIHostingController<FieldProbe>)?.safeAreaRegions == .all)
  }

  @Test func suspendedSessionCardTranscriptIgnoresDrawerKeyboardFrameChanges() throws {
    let items: [OpenCodeTranscriptItem] = (0..<12).map { index in
      .userText(id: "m\(index)", text: "Message \(index)")
    }
    let server = OpenCodeServer(url: "http://localhost:4096", username: "", password: "")
    let session = OpenCodeSession(id: "ses_drawer_kb", title: "Session", projectID: "p", directory: "/p", updatedAt: .distantPast)
    let store = Store(initialState: SessionFeature.State(server: server, session: session, cachedItems: items)) {
      Reduce<SessionFeature.State, SessionFeature.Action> { _, _ in .none }
    }
    let config = TranscriptListViewController.Configuration(
      sessionID: session.id, historyGeneration: 0, entries: TranscriptEntry.build(from: items),
      hasEarlierItems: false, isLoadingEarlier: false, earlierHistoryError: nil, isLoading: false,
      isRunning: false, hasPendingRequests: false, isDraft: false, queuedInputs: [], sentItemID: nil, sendGeneration: 0
    )
    let transcript = TranscriptListViewController(
      store: store, configuration: config, composerHeight: 80,
      scrollEdgeBridge: SessionScrollEdgeBridge(), top: .init(), reduceMotion: false,
      setShowsJumpButton: { _ in }, dismissKeyboard: {}, onPreviewImage: { _ in }
    )
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    defer {
      window.isHidden = true
      NotificationCenter.default.post(
        name: UIResponder.keyboardWillChangeFrameNotification,
        object: nil,
        userInfo: [
          UIResponder.keyboardFrameEndUserInfoKey: CGRect.zero,
          UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
        ]
      )
    }
    let container = UIViewController()
    container.addChild(transcript)
    container.view.addSubview(transcript.view)
    transcript.view.frame = container.view.bounds
    transcript.view.autoresizingMask = [UIView.AutoresizingMask.flexibleWidth, .flexibleHeight]
    transcript.didMove(toParent: container)
    window.rootViewController = container
    window.makeKeyAndVisible()
    container.view.layoutIfNeeded()

    let scroll = try #require(transcript.view as? UICollectionView)
    let baseBottomInset = scroll.contentInset.bottom
    let baseOffsetY = scroll.contentOffset.y

    // Suspend the session card container as `SessionDrawerViewController.setContentTouches(false)` does when the drawer is open.
    container.view.isUserInteractionEnabled = false

    let screenBounds = window.screen.bounds
    let keyboardFrame = CGRect(x: 0, y: screenBounds.maxY - 320, width: screenBounds.width, height: 320)
    NotificationCenter.default.post(
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil,
      userInfo: [
        UIResponder.keyboardFrameEndUserInfoKey: keyboardFrame,
        UIResponder.keyboardAnimationDurationUserInfoKey: 0.25,
      ]
    )
    container.view.layoutIfNeeded()

    #expect(abs(scroll.contentInset.bottom - baseBottomInset) <= 0.5, "Suspended card bottom inset jumped from \(baseBottomInset) to \(scroll.contentInset.bottom)")
    #expect(abs(scroll.contentOffset.y - baseOffsetY) <= 1.5, "Suspended card offset jumped from \(baseOffsetY) to \(scroll.contentOffset.y)")
  }

  /// Closing the drawer mid-search restores keyboard safe-area regions on the
  /// session card and clears `DrawerKeyboardHold.excludesKeyboard` so the
  /// composer is never left under the keyboard.
  @Test func closingDrawerMidSearchRestoresCardKeyboardSafeArea() throws {
    let harness = try Harness()
    defer {
      DrawerKeyboardHold.setDrawerSearching(false)
      harness.close()
    }
    harness.controller.contentSessionID = "ses_a"
    harness.controller.setPresented(true, animated: false)

    // Focus drawer search while the drawer is open.
    DrawerKeyboardHold.setDrawerSearching(true)
    #expect(DrawerKeyboardHold.excludesKeyboard)
    #expect((harness.contentHost as? UIHostingController<FieldProbe>)?.safeAreaRegions == .container)

    // Close the drawer mid-search without first tapping Cancel in the search bar.
    harness.controller.setPresented(false, animated: false)
    #expect(!DrawerKeyboardHold.excludesKeyboard, "Closing the drawer mid-search clears keyboard exclusion")
    #expect((harness.contentHost as? UIHostingController<FieldProbe>)?.safeAreaRegions == .all, "Closing the drawer mid-search restores .all safeAreaRegions so the composer is never left under the keyboard")
  }
}
