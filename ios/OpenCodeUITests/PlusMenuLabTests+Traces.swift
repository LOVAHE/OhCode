import XCTest

extension PlusMenuLabTests {
  var flightTrace: XCUIElement { app.descendants(matching: .any)["photo-flight-trace"] }
  func attachment(_ index: Int) -> XCUIElement { app.descendants(matching: .any)["pending-attachment-\(index)"] }

  struct LocationTraceSample {
    var scale: CGFloat
    var opacity: CGFloat
    var height: CGFloat
    var resolvedProgress: CGFloat
    var ms: Double
  }

  static func parseLocationSamples(_ summary: String) -> [LocationTraceSample] {
    guard let range = summary.range(of: "open: ") else { return [] }
    let body = summary[range.upperBound...].split(separator: "|", maxSplits: 1).first ?? ""
    return body.split(separator: " ").compactMap { token -> LocationTraceSample? in
      let parts = token.split(separator: "@")
      guard parts.count == 2, let ms = Double(parts[1]) else { return nil }
      let nums = parts[0].split(separator: ",").compactMap { Double($0) }
      guard nums.count == 4 else { return nil }
      return LocationTraceSample(
        scale: CGFloat(nums[0]),
        opacity: CGFloat(nums[1]),
        height: CGFloat(nums[2]),
        resolvedProgress: CGFloat(nums[3]),
        ms: ms
      )
    }
  }

  static func maxLocationHeightJump(_ samples: [LocationTraceSample]) -> CGFloat {
    guard samples.count >= 2 else { return 0 }
    var worst: CGFloat = 0
    for idx in 1..<samples.count {
      let step = abs(samples[idx].height - samples[idx - 1].height)
      if step > worst { worst = step }
    }
    return worst
  }
}
