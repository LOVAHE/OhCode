import QuartzCore

/// Holds a display link's callback without retaining the owner.
final class DisplayLinkTarget: NSObject {
  let onTick: (CADisplayLink) -> Void
  let source: String
  init(source: String = "unknown", onTick: @escaping (CADisplayLink) -> Void) {
    self.source = source
    self.onTick = onTick
  }

  @MainActor @objc func tick(_ link: CADisplayLink) {
    if PerfRecording.isOn { PerfRecording.displayLinkTick(link, source: source) }
    onTick(link)
  }

  @MainActor static func link(
    preferredFrameRateRange: CAFrameRateRange? = nil,
    source: String = #fileID,
    onTick: @escaping (CADisplayLink) -> Void
  ) -> CADisplayLink {
    let link = CADisplayLink(target: DisplayLinkTarget(source: source, onTick: onTick), selector: #selector(tick(_:)))
    if let preferredFrameRateRange {
      link.preferredFrameRateRange = preferredFrameRateRange
    }
    link.add(to: .main, forMode: .common)
    return link
  }
}
