import UIKit
import UIKit.UIGestureRecognizerSubclass

final class TranscriptTimePan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
  var isActive: () -> Bool = { true }
  private var touches: Set<UITouch> = []
  private var initialLocation: CGPoint?
  private var touchDownTime: TimeInterval?
  private var claimed = false
  private var hasChosen = false

  override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    delegate = self
    maximumNumberOfTouches = 1
    delaysTouchesBegan = false
    cancelsTouchesInView = false
  }

  nonisolated static func decision(
    dx: CGFloat,
    dy: CGFloat,
    claimed: Bool,
    heldFor: TimeInterval,
    holdBegan: Bool
  ) -> BackSwipeRules.Decision {
    guard dx * dx + dy * dy >= BackSwipeRules.decisionDistance * BackSwipeRules.decisionDistance else { return .wait }
    guard dx < 0, abs(dx) > abs(dy), !claimed,
          !BackSwipeRules.yieldsToHold(heldFor: heldFor, holdBegan: holdBegan) else { return .fail }
    return .begin
  }

  static func startsOnBand(_ point: CGPoint, in list: UIView) -> Bool {
    func holdsBand(_ view: UIView) -> Bool {
      view.subviews.contains { child in
        guard let scroller = child as? UIScrollView, !(scroller is UITextView) else { return holdsBand(child) }
        let frame = scroller.convert(scroller.bounds, to: list)
        let padding = TranscriptBandStyle.verticalPadding
        return point.y >= frame.minY - padding && point.y <= frame.maxY + padding
      }
    }
    return list.subviews.contains { !$0.isHidden && $0.frame.contains(point) && holdsBand($0) }
  }

  func takeTouch() {
    BackSwipeRules.isolate(touches, except: self)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    if state == .began || state == .changed {
      super.touchesBegan(touches, with: event)
      return
    }
    guard isActive(), let touch = touches.first, let view, !BackSwipeRules.selectionHandleClaims(touch) else {
      state = .failed
      return
    }
    let hitView = view.hitTest(touch.location(in: view), with: event)
    claimed = BackSwipeRules.scrollerClaims(from: hitView).leftward || BackSwipeRules.controlClaims(hitView)
      || Self.startsOnBand(touch.location(in: view), in: view)
    initialLocation = touch.location(in: nil)
    touchDownTime = touch.timestamp
    hasChosen = false
    self.touches = touches
    super.touchesBegan(touches, with: event)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    if !hasChosen, let initialLocation, let touch = touches.first {
      let location = touch.location(in: nil)
      switch Self.decision(
        dx: location.x - initialLocation.x,
        dy: location.y - initialLocation.y,
        claimed: claimed,
        heldFor: touch.timestamp - (touchDownTime ?? touch.timestamp),
        holdBegan: BackSwipeRules.hasBegunHold(touch, except: self)
      ) {
      case .wait: break
      case .fail:
        state = .failed
        return
      case .begin:
        hasChosen = true
        cancelsTouchesInView = true
      }
    }
    super.touchesMoved(touches, with: event)
  }

  override func reset() {
    touches = []
    initialLocation = nil
    touchDownTime = nil
    claimed = false
    hasChosen = false
    cancelsTouchesInView = false
    super.reset()
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer.view is UIScrollView
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    !(otherGestureRecognizer is UIPanGestureRecognizer)
  }
}
