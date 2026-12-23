import SwiftUI

/// Picker Interactions Lab: the model picker's and the photo picker's knobs
/// as one card (`pickers`), with presets Kit compares live. The photo sheet
/// moves on the shared motion roles (`Motion.panelOpen`, `Motion.layout`).
nonisolated enum PickerTunables {
  static let photoRows = Tunable<CGFloat>(
    "pickers.photos.rows", "Photo sheet rows", default: 4.2, in: 2...8, step: 0.05
  )

  /// The photo sheet's least height, as a share of the screen (0: just
  /// its rows, `photoRows`).
  static let photoHeight = Tunable<CGFloat>(
    "pickers.photos.height", "Photo sheet least height (× screen)", default: 0, in: 0...0.85, step: 0.01
  )

  static func register(in store: TuningStore = .shared) {
    store.register(photoRows, photoHeight)
  }
}
