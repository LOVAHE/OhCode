import CoreGraphics
import Testing
@testable import OpenCode

@Suite struct DrawerCardMotionTests {
  @Test func aFlickFasterThanTheSpringLandsWithoutStoppingOnTheEdge() {
    var spring = DrawerSpring(position: 230, velocity: 4_000, target: 330, bounds: 0...330, omega: 14, landsSoftly: true)
    var previous = spring.velocity
    for _ in 0..<240 {
      let events = spring.step(1.0 / 120)
      #expect(spring.position <= 330)
      #expect(spring.velocity <= previous + 0.001, "it only slows into the edge")
      previous = spring.velocity
      if events.contains(.settled) { break }
    }
    #expect(spring.position == 330)
    #expect(spring.omega > 14)
    #expect(DrawerSpring(position: 0, velocity: 0, target: 330, bounds: 0...330, omega: 14, landsSoftly: true).omega == 14)
  }

  @Test func theListSlidesHomeAsTheCardLeaves() {
    let width: CGFloat = 330
    let shut = DrawerParallax.transform(progress: 0, width: width, reducedMotion: false)
    #expect(abs(shut.tx + width * DrawerTunables.listParallax.value) < 0.001)
    #expect(DrawerParallax.transform(progress: 1, width: width, reducedMotion: false) == .identity)
    #expect(DrawerParallax.transform(progress: 0, width: width, reducedMotion: true) == .identity)
  }
}
