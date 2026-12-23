import Foundation

nonisolated struct ProblemReportDevice: Codable, Equatable, Sendable {
  var appVersion: String
  var build: String
  var distribution: String
  var system: String
  var model: String

  static let current: Self = {
    let info = Bundle.main.infoDictionary ?? [:]
    let os = ProcessInfo.processInfo.operatingSystemVersion
    var system = utsname()
    uname(&system)
    let machine = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
    let distribution = InternalBuild.isDebug ? "Debug" : (InternalBuild.isTestFlight ? "TestFlight" : "App Store")
    return Self(
      appVersion: info["CFBundleShortVersionString"] as? String ?? "?",
      build: info["CFBundleVersion"] as? String ?? "?",
      distribution: distribution,
      system: "iOS \(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : ""),
      model: simulated.map { "\($0) (Simulator)" } ?? machine
    )
  }()
}
