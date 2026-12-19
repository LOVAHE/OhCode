import UIKit

/// Drawn stand-ins for photos, so lab runs and playgrounds attach a photo
/// without the simulator's library or Apple's picker.
nonisolated enum LabPhotoFixture {
  static func photo(_ index: Int, side: CGFloat = 600) -> Data? {
    let hue = CGFloat((index * 37) % 360) / 360
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
      let top = UIColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1)
      let bottom = UIColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.45, alpha: 1)
      let gradient = CGGradient(colorsSpace: nil, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
      context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
      let label = "\(index + 1)" as NSString
      let font = UIFont.systemFont(ofSize: side * 0.28, weight: .bold)
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(0.85)]
      let size = label.size(withAttributes: attributes)
      label.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
    }
    return image.jpegData(compressionQuality: 0.8)
  }
}

#if DEBUG || PERF
nonisolated extension LabPhotoFixture {
  /// `-lab-photo-fixture`: the sheet's camera shows and captures a drawn frame.
  static let isEnabled = ProcessInfo.processInfo.arguments.contains("-lab-photo-fixture")

  static func cameraCapture(side: CGFloat = 600) -> Data? {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
      let top = UIColor(red: 0.24, green: 0.30, blue: 0.38, alpha: 1)
      let bottom = UIColor(red: 0.09, green: 0.11, blue: 0.14, alpha: 1)
      let gradient = CGGradient(colorsSpace: nil, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
      context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
      let ringRect = CGRect(x: side * 0.26, y: side * 0.26, width: side * 0.48, height: side * 0.48)
      context.cgContext.setStrokeColor(UIColor.systemYellow.withAlphaComponent(0.82).cgColor)
      context.cgContext.setLineWidth(max(side * 0.015, 2))
      context.cgContext.strokeEllipse(in: ringRect)
      let label = "CAM" as NSString
      let font = UIFont.systemFont(ofSize: side * 0.16, weight: .bold)
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(0.9)]
      let size = label.size(withAttributes: attributes)
      label.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
    }
    return image.jpegData(compressionQuality: 0.85)
  }
}
#endif
