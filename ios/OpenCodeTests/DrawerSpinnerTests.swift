import Testing
import UIKit
@testable import OpenCode

/// Server Flow's placeholder sweep keeps moving (`RenderServerLoop`): through
/// cell reuse, after the app was suspended (Core Animation can drop a loop or
/// leave it attached but still), and never under Reduce Motion.
@MainActor
struct DrawerSpinnerTests {
  private func withWindow(_ body: (UIView) throws -> Void) throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
    let root = UIViewController()
    window.rootViewController = root
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    try body(root.view)
  }

  private func resumeScene() {
    let scene = UIApplication.shared.connectedScenes.first
    NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: scene)
  }

  @Test func aRowsOrbTellsItsStatus() {
    func shown(_ indicator: HomeFeature.State.Indicator, failed: Bool = false) -> AgentActivity {
      DrawerListStatusOrb.activity(sessionID: "ses_orb_\(UUID().uuidString)", indicator: indicator, failed: failed).activity(at: 0)
    }
    #expect(shown(.none) == .idle)
    #expect(shown(.running) == .thinking)
    #expect(shown(.attention) == .waiting)
    #expect(shown(.unread) == .done)
    #expect(shown(.unread, failed: true) == .failed)
    #expect(shown(.none, failed: true) == .idle)
    #expect(shown(.running, failed: true) == .thinking)
    #expect(ActivityGyro.stateAccent[.done] == .blue)
    #expect(DrawerListStatusOrb.activity(sessionID: "ses_orb", indicator: .running, failed: false).hue == TodoActivity.hue)
  }

  @Test func theServerFlowSweepComesBackToo() throws {
    try withWindow { host in
      let style = DrawerListStyle()
      let cell = DrawerListGhostCell(frame: CGRect(x: 0, y: 0, width: 300, height: style.rowHeight + style.row.rowGap))
      cell.configure(index: 0, style: style, reducedMotion: false)
      host.addSubview(cell)
      cell.layoutIfNeeded()
      let sweep = try #require(cell.contentView.subviews.first?.layer.sublayers?.first)
      let stalled = try #require(sweep.animation(forKey: "sweep") as? CABasicAnimation)
      #expect(stalled.isRemovedOnCompletion == false, "Suspension doesn't take it off")
      resumeScene()
      #expect(sweep.animation(forKey: "sweep") !== stalled)

      cell.prepareForReuse()
      cell.configure(index: 1, style: style, reducedMotion: false)
      cell.layoutIfNeeded()
      #expect(sweep.animation(forKey: "sweep") != nil, "A reused placeholder sweeps again")

      cell.configure(index: 0, style: style, reducedMotion: true)
      cell.layoutIfNeeded()
      #expect(sweep.animation(forKey: "sweep") == nil, "Held under Reduce Motion")
    }
  }
}
