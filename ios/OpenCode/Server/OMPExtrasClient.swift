import ComposableArchitecture
import Foundation

nonisolated struct OMPUsageLimit: Decodable, Equatable, Sendable, Identifiable {
  let id: String
  let label: String
  let window: String?
  let usedFraction: Double?
  let resetsAt: Double?
  let status: String

  var resetDate: Date? { resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
}

nonisolated struct OMPUsageReport: Decodable, Equatable, Sendable {
  let provider: String
  let plan: String?
  let limits: [OMPUsageLimit]
}

nonisolated struct OMPUsage: Decodable, Equatable, Sendable {
  let generatedAt: Double
  let reports: [OMPUsageReport]

  var generatedDate: Date { Date(timeIntervalSince1970: generatedAt / 1000) }
}

nonisolated struct OMPBilling: Decodable, Equatable, Sendable {
  struct Spend: Decodable, Equatable, Sendable {
    let own: Double
    let subagents: Double
  }

  struct Advisor: Decodable, Equatable, Sendable {
    let cost: Double
    let usingSubscription: Bool
  }

  let own: Double
  let subagents: Double
  let usingSubscription: Bool
  let forkBaseline: Spend?
  let advisor: Advisor?
  let live: Bool
}

nonisolated struct OMPExtrasClient: Sendable {
  var usage: @Sendable (_ server: OpenCodeServer, _ refresh: Bool) async throws(OpenCodeClientError) -> OMPUsage
  var billing: @Sendable (_ server: OpenCodeServer, _ sessionID: String) async throws(OpenCodeClientError) -> OMPBilling
  var transcribe: @Sendable (
    _ server: OpenCodeServer, _ audio: Data, _ mime: String, _ language: String?
  ) async throws(OpenCodeClientError) -> String = { _, _, _, _ throws(OpenCodeClientError) in
    throw OpenCodeClientError(message: "Unstubbed")
  }
}

nonisolated extension OMPExtrasClient: DependencyKey, TestDependencyKey {
  static let liveValue = Self(
    usage: { server, refresh throws(OpenCodeClientError) in
      let payload: OpenCodeClient.DataPayload<OMPUsage> = try await OpenCodeClient.request(
        path: "/api/omp/usage",
        query: refresh ? [URLQueryItem(name: "refresh", value: "1")] : [],
        timeout: 30,
        server: server
      )
      return payload.data
    },
    billing: { server, sessionID throws(OpenCodeClientError) in
      let payload: OpenCodeClient.DataPayload<OMPBilling> = try await OpenCodeClient.request(
        path: "/api/session/\(sessionID)/billing",
        server: server
      )
      return payload.data
    },
    transcribe: { server, audio, mime, language throws(OpenCodeClientError) in
      try await OpenCodeClient.transcribe(server, audio: audio, mime: mime, language: language)
    }
  )

  static let testValue = Self(
    usage: { _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Unstubbed") },
    billing: { _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Unstubbed") }
  )
}

nonisolated extension DependencyValues {
  var ompExtras: OMPExtrasClient {
    get { self[OMPExtrasClient.self] }
    set { self[OMPExtrasClient.self] = newValue }
  }
}
