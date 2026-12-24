/// Features still being tried out on phones: listed in Settings → Experimental,
/// off by default, and kept on this iPhone.
/// The cases are the whole list, in Settings order; `row` gives each one's
/// title, group, symbol and summary. Code reads one with
/// `@Dependency(\.experimentalFeatures)` or `@Shared(.experimental(.name))`.
/// Separate from Developer Mode, which uploads diagnostics.
nonisolated enum ExperimentalFeature: String, CaseIterable, Identifiable, Sendable {
  // Composer
  case hideModels = "hide-models"
  // Transcript
  case inAppBrowser = "in-app-browser"
  case nativeMermaid = "native-mermaid"
  case mediaCarousel = "media-carousel"

  private var row: Row {
    switch self {
    case .hideModels: Row("Hide Unused Models", .composer, "eye.slash")
    case .inAppBrowser: Row("In-App Browser", .transcript, "safari")
    case .nativeMermaid:
      Row("Native Mermaid", .transcript, "point.3.connected.trianglepath.dotted", "Stream diagrams with Rune’s engine")
    case .mediaCarousel:
      Row("Media Carousel", .transcript, "rectangle.stack", "Horizontal carousels and fullscreen filmstrip scrubber")
    }
  }

  var id: String { rawValue }
  var title: String { row.title }
  /// The Settings › Experimental section it sits in; nil for a switch that
  /// lives on another Settings page.
  var group: ExperimentalGroup? { row.group }
  var systemImage: String { row.systemImage }
  /// A few words under the title, only when they add something to it.
  var summary: String? { row.summary }
  /// All Experiments switches it. False for experiments that ask for a
  /// permission or share data, which stay a choice of their own, and for
  /// switches outside the pane.
  var joinsAll: Bool { row.joinsAll && group != nil }
  var startsOn: Bool { self == .nativeMermaid }

  /// Whether this experiment is on in a view (`@Shared(.experimental(self))`
  /// or `OPENCODE_LAB_EXPERIMENTS` in DEBUG/PERF lab runs).
  /// Always false in the App Store build, which has no Experimental page.
  func isActive(_ stored: Bool) -> Bool {
#if APP_STORE
    false
#else
#if DEBUG || PERF
    if ExperimentalFeatures.labEnabled.contains(self) { return true }
#endif
    return stored
#endif
  }

  private struct Row {
    let title: String
    let group: ExperimentalGroup?
    let systemImage: String
    let summary: String?
    let joinsAll: Bool

    init(_ title: String, _ group: ExperimentalGroup?, _ systemImage: String, _ summary: String? = nil, joinsAll: Bool = true) {
      self.title = title
      self.group = group
      self.systemImage = systemImage
      self.summary = summary
      self.joinsAll = joinsAll
    }
  }
}
