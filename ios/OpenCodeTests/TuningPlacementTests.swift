import CoreGraphics
import Testing
@testable import OpenCode

struct TuningPlacementTests {
  /// A 402 × 874 phone: safe area 62 pt top, 34 pt bottom.
  let layout = TuningPlacementLayout(
    safeArea: CGRect(x: 0, y: 62, width: 402, height: 778),
    screen: CGRect(x: 0, y: 0, width: 402, height: 874)
  )
  let panel = CGSize(width: 300, height: 200)

  @Test func itRestsAgainstASideInsideTheSafeArea() {
    let trailing = layout.center(TuningPlacement(side: .trailing, y: 0), size: panel)
    #expect(abs(trailing.x - 244) < 0.01)
    #expect(abs(trailing.y - 170) < 0.01)
    let leading = layout.center(TuningPlacement(side: .leading, y: 1), size: panel)
    #expect(abs(leading.x - 158) < 0.01)
    #expect(abs(leading.y - 732) < 0.01)
  }

  @Test func aThrowCarriesItToTheSideItHeadsFor() {
    let landing = layout.placement(releasedAt: CGPoint(x: 220, y: 400), velocity: CGVector(dx: -500, dy: 300), size: panel)
    #expect(landing.side == .leading)
    #expect(!landing.isTucked)
    #expect(landing.y > 0.5 && landing.y < 1)
    #expect(layout.placement(releasedAt: CGPoint(x: 260, y: 400), velocity: .zero, size: panel).side == .trailing)
  }

  @Test func nearTheTopOrBottomItSettlesIntoTheCorner() {
    #expect(layout.placement(releasedAt: CGPoint(x: 300, y: 190), velocity: .zero, size: panel).y == 0)
    #expect(layout.placement(releasedAt: CGPoint(x: 300, y: 715), velocity: .zero, size: panel).y == 1)
    #expect(layout.placement(releasedAt: CGPoint(x: 300, y: 2000), velocity: .zero, size: panel).y == 1)
  }

  @Test func thrownPastAnEdgeItTucksAway() {
    let pushed = layout.placement(releasedAt: CGPoint(x: 460, y: 400), velocity: .zero, size: panel)
    #expect(pushed.isTucked && pushed.side == .trailing)
    let flicked = layout.placement(releasedAt: CGPoint(x: 160, y: 400), velocity: CGVector(dx: -2400, dy: 0), size: panel)
    #expect(flicked.isTucked && flicked.side == .leading)
    let tab = layout.center(flicked, size: panel)
    #expect(abs(tab.x - 24) < 0.01)
    #expect(!layout.placement(releasedAt: CGPoint(x: 300, y: 400), velocity: .zero, size: panel).isTucked)
  }

  @Test func theTabPullsBackOutOnATapOrAPullInward() {
    #expect(TuningPlacementLayout.pullsOut(translation: 0, velocity: 0, side: .trailing))
    #expect(TuningPlacementLayout.pullsOut(translation: -40, velocity: 0, side: .trailing))
    #expect(TuningPlacementLayout.pullsOut(translation: -10, velocity: -600, side: .trailing))
    #expect(!TuningPlacementLayout.pullsOut(translation: 30, velocity: 0, side: .trailing))
    #expect(TuningPlacementLayout.pullsOut(translation: 40, velocity: 0, side: .leading))
  }

  @Test func theKeyboardShrinksTheBandAndTheShareHolds() {
    let up = TuningPlacementLayout(
      safeArea: CGRect(x: 0, y: 62, width: 402, height: 778),
      screen: CGRect(x: 0, y: 0, width: 402, height: 874), keyboardTop: 500
    )
    #expect(abs(up.bounds.maxY - 492) < 0.01)
    let bottom = up.center(TuningPlacement(side: .trailing, y: 1), size: panel)
    #expect(abs(bottom.y + 100 - 492) < 0.01)
  }

  @Test func placementsAreSavedAsText() {
    let placement = TuningPlacement(side: .leading, y: 0.25, isTucked: true)
    #expect(TuningPlacement(text: placement.text) == placement)
    #expect(TuningPlacement(text: "") == TuningPlacement())
    #expect(TuningPlacement(text: "nonsense") == TuningPlacement())
  }
}
