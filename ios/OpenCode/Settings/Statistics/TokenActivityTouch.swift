import SwiftUI
import UIKit

struct TokenActivityTouch: UIViewRepresentable {
  enum Phase { case landed, moved, lifted, outside }

  let onTouch: (Phase, CGPoint) -> Void

  func makeUIView(context: Context) -> TouchView {
    let view = TouchView()
    view.onTouch = onTouch
    return view
  }

  func updateUIView(_ view: TouchView, context: Context) {
    view.onTouch = onTouch
  }

  final class TouchView: UIView, UIGestureRecognizerDelegate {
    var onTouch: (Phase, CGPoint) -> Void = { _, _ in }

    private let exclusionSpace = DrawerPanExclusionSpace()
    private let exclusionID = UUID()
    private lazy var pan: UIPanGestureRecognizer = {
      let pan = UIPanGestureRecognizer(target: self, action: #selector(track(_:)))
      pan.maximumNumberOfTouches = 1
      pan.delegate = self
      return pan
    }()
    private lazy var outsideTap: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside(_:)))
      tap.cancelsTouchesInView = false
      tap.delegate = self
      return tap
    }()

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      isAccessibilityElement = false
      accessibilityElementsHidden = true
      addSubview(exclusionSpace)
      let hold = UILongPressGestureRecognizer(target: self, action: #selector(track(_:)))
      hold.minimumPressDuration = 0.1
      addGestureRecognizer(pan)
      addGestureRecognizer(hold)
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    nonisolated deinit {}

    override func didMoveToWindow() {
      super.didMoveToWindow()
      outsideTap.view?.removeGestureRecognizer(outsideTap)
      guard window != nil else { return }
      let page = sequence(first: self as UIView, next: \.superview).first { $0 is UIScrollView }
      page?.addGestureRecognizer(outsideTap)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      exclusionSpace.frame = bounds
      exclusionSpace.frames[exclusionID] = bounds
    }

    @objc private func track(_ recognizer: UIGestureRecognizer) {
      switch recognizer.state {
      case .began: onTouch(.landed, recognizer.location(in: self))
      case .changed: onTouch(.moved, recognizer.location(in: self))
      case .ended: onTouch(.lifted, recognizer.location(in: self))
      default: break
      }
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
      onTouch(.landed, recognizer.location(in: self))
      onTouch(.lifted, recognizer.location(in: self))
    }

    @objc private func tappedOutside(_ recognizer: UITapGestureRecognizer) {
      onTouch(.outside, recognizer.location(in: self))
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      recognizer !== outsideTap || !bounds.contains(touch.location(in: self))
    }

    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      recognizer === outsideTap
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      guard recognizer === pan else { return true }
      let velocity = pan.velocity(in: self)
      return abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
      recognizer === pan && other is UIPanGestureRecognizer && other.view is UIScrollView
    }
  }
}
