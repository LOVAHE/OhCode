import AppIntents
import Foundation

// App only. Each opens the app, where `perform` runs and hands its action to
// `SystemActionInbox`. Control Center's buttons use ControlIntents.swift.

struct OpenSessionIntent: OpenIntent {
  static let title: LocalizedStringResource = "Open Session"
  static let description = IntentDescription("Opens a session in OpenCode.")
  static let supportedModes: IntentModes = .foreground

  @Parameter(title: "Session")
  var target: SessionEntity

  init() {}

  init(target: SessionEntity) {
    self.target = target
  }

  func perform() async throws -> some IntentResult {
    if let action = target.action() { SystemActionInbox.shared.post(action) }
    return .result()
  }
}

struct NewSessionIntent: AppIntent {
  static let title: LocalizedStringResource = "New Session"
  static let description = IntentDescription("Starts a new session in OpenCode.")
  static let supportedModes: IntentModes = .foreground

  @Parameter(title: "Project")
  var project: ProjectEntity?

  static var parameterSummary: some ParameterSummary {
    Summary("New Session in \(\.$project)")
  }

  init() {}

  func perform() async throws -> some IntentResult {
    let scoped = project.flatMap { ScopedID($0.id) }
    SystemActionInbox.shared.post(SystemAction(serverKey: scoped?.serverKey, destination: .draft(projectID: scoped?.id)))
    return .result()
  }
}
