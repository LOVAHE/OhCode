import Foundation

/// The share sheet's decisions, kept apart from its views so the app's tests
/// cover them: where the share lands in the app and what it hands over.
nonisolated enum ShareComposition {
  /// The app's motion roles (`Motion`, `docs/motion.md`) at their default
  /// values, for the share sheet. The extension can't compile `Motion`: its
  /// values are tunables read through `TuningStore`, which it doesn't link.
  /// `ShareMotionRoleTests` holds every value here to the role’s default,
  /// so retuning a role's default without this copy fails the tests.
  enum Roles {
    /// `Motion.swap`: eases in and out.
    static let swapInDuration = 0.22
    static let swapOutDuration = 0.14
    static let swapScale: CGFloat = 0.96
    static let blurSubtle: CGFloat = 3
    /// `Motion.reduced`: every role under Reduce Motion, an ease in and out.
    static let reducedDuration = 0.20
  }

  /// Where a share lands: the session a Share Sheet suggestion names when
  /// this server offers it, else the New Session draft in the latest project,
  /// where Send to can move it on.
  static func target(_ targets: ShareTargets, conversation: String?) -> ShareHandoff.Target {
    if let conversation, let named = ShareConversation.parse(conversation),
       named.serverKey == nil || named.serverKey == ShareConversation.serverKey(for: targets.serverID),
       let session = targets.sessions.first(where: { $0.id == named.sessionID }) {
      return .session(id: session.id, projectID: session.projectID)
    }
    return .newSession(projectID: targets.newSessionProjects.first?.id)
  }

  /// The composer's text: deduplicated shared text and links, in order.
  static func text(shared: [String]) -> String {
    var items: [String] = []
    for entry in shared {
      appendSharedText(entry, to: &items)
    }
    return items.joined(separator: "\n\n")
  }

  /// Appends `text` to `items` unless it is empty or duplicates an existing
  /// entry (exact match, or the same `http`/`https` URL after stripping
  /// tracking query parameters such as Safari's `utm_campaign=safari_share_1`).
  /// When two shared URLs match canonically, the one with fewer tracking
  /// parameters wins.
  static func appendSharedText(_ text: String, to items: inout [String]) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !items.contains(trimmed) else { return }
    if let incoming = canonicalWebURL(trimmed),
       let index = items.firstIndex(where: { canonicalWebURL($0)?.key == incoming.key }) {
      let existingCount = canonicalWebURL(items[index])?.trackingCount ?? 0
      if incoming.trackingCount < existingCount {
        items[index] = trimmed
      }
      return
    }
    items.append(trimmed)
  }

  /// Tracking query parameters ignored when deduplicating shared URLs (mirrors
  /// `LinkPreview.swift`, which `OpenCodeShare` does not compile). `utm_*`
  /// parameters are matched by prefix.
  private static let trackingParameters: Set<String> = [
    "fbclid", "gclid", "dclid", "igshid", "mc_cid", "mc_eid", "ref_src", "ref_url", "si",
  ]

  private static func isTrackingParameter(_ name: String) -> Bool {
    let lower = name.lowercased()
    return lower.hasPrefix("utm_") || trackingParameters.contains(lower)
  }

  private static func canonicalWebURL(_ text: String) -> (key: String, trackingCount: Int)? {
    guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          let url = URL(string: text),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          var host = components.host?.lowercased(),
          !host.isEmpty
    else { return nil }
    if host.hasSuffix(".") { host.removeLast() }
    guard !host.isEmpty else { return nil }
    components.scheme = scheme
    components.host = host
    if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
      components.port = nil
    }
    if components.path.isEmpty {
      components.path = "/"
    } else if components.path.count > 1, components.path.hasSuffix("/") {
      components.path.removeLast()
    }
    var trackingCount = 0
    if let queryItems = components.queryItems {
      let kept = queryItems.filter { item in
        if isTrackingParameter(item.name) {
          trackingCount += 1
          return false
        }
        return true
      }.sorted { lhs, rhs in
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return (lhs.value ?? "") < (rhs.value ?? "")
      }
      components.queryItems = kept.isEmpty ? nil : kept
    }
    guard let key = components.string else { return nil }
    return (key, trackingCount)
  }

  /// The share as the app takes it: opened in its composer with the keyboard up.
  static func handoff(
    id: UUID = UUID(),
    createdAt: Date = Date(),
    serverID: String,
    target: ShareHandoff.Target,
    text: String,
    imageIDs: [UUID],
    files: [ComposerStagedFile]
  ) -> ShareHandoff {
    ShareHandoff(
      id: id,
      createdAt: createdAt,
      serverID: serverID,
      target: target,
      text: text,
      images: imageIDs.enumerated().map { index, id in
        .init(id: id, fileName: "image-\(index).jpg", mime: SharedImageEncoder.mime)
      },
      files: files.isEmpty ? nil : files.enumerated().map { index, file in
        .init(id: file.id, fileName: "file-\(index)", name: file.name, mime: file.mime)
      },
      delivery: .openInComposer
    )
  }
}
