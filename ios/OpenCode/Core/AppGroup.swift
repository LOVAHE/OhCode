import Foundation

/// The container the app shares with its extensions. Compiled into the app
/// and the share extension (`OpenCodeWidgets` has no App Group).
/// A sideloaded build is re-signed under another team, which renames the
/// group: the one this signature actually grants is read from AltStore's
/// `ALTAppGroups` or the embedded provisioning profile, and must open. An
/// extension signed with the app's profile carries neither, so it also reads
/// the containing app's.
nonisolated enum AppGroup {
  static let defaultIdentifier = "group.ai.opencode.mobilecode"

  static let identifier: String = resolve(
    candidates: candidates(bundles: signingBundles),
    opens: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
  )

  private static var signingBundles: [Bundle] {
    let main = Bundle.main
    guard main.bundleURL.pathExtension == "appex",
          let app = Bundle(url: main.bundleURL.deletingLastPathComponent().deletingLastPathComponent())
    else { return [main] }
    return [main, app]
  }

  static func candidates(bundles: [Bundle]) -> [String] {
    candidates(
      altStore: bundles.flatMap { $0.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? [] },
      provisioned: bundles.flatMap { bundle in
        provisionedGroups(bundle.url(forResource: "embedded", withExtension: "mobileprovision")
          .flatMap { try? Data(contentsOf: $0) })
      }
    )
  }

  static var containerURL: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
  }

  static func candidates(altStore: [String], provisioned: [String]) -> [String] {
    let granted = (altStore + provisioned).filter { !$0.contains("*") }
    let ours = granted.filter { $0.contains(defaultIdentifier.dropFirst("group.".count)) }
    var seen: Set<String> = []
    return (ours + [defaultIdentifier] + granted.sorted()).filter { seen.insert($0).inserted }
  }

  static func resolve(candidates: [String], opens: (String) -> Bool) -> String {
    candidates.first(where: opens) ?? defaultIdentifier
  }

  static func provisionedGroups(_ profile: Data?) -> [String] {
    guard let profile,
          let start = profile.range(of: Data("<?xml".utf8)),
          let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
          let plist = try? PropertyListSerialization.propertyList(
            from: profile[start.lowerBound..<end.upperBound], format: nil
          ) as? [String: Any],
          let entitlements = plist["Entitlements"] as? [String: Any]
    else { return [] }
    return entitlements["com.apple.security.application-groups"] as? [String] ?? []
  }
}
