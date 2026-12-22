import ComposableArchitecture
import Foundation

nonisolated struct OMPUsageLimit: Codable, Equatable, Sendable, Identifiable {
  let id: String
  let label: String
  let window: String?
  let usedFraction: Double?
  let resetsAt: Double?
  let status: String

  var resetDate: Date? { resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
}

nonisolated struct OMPUsageReport: Codable, Equatable, Sendable {
  let provider: String
  let plan: String?
  let limits: [OMPUsageLimit]
}

nonisolated struct OMPUsage: Codable, Equatable, Sendable {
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
  var usageForecast: @Sendable (
    _ server: OpenCodeServer, _ request: OMPUsageForecastRequest
  ) async throws(OpenCodeClientError) -> OMPUsageForecastFetch = { _, _ throws(OpenCodeClientError) in
    throw OpenCodeClientError(message: "Unstubbed")
  }
  var report: @Sendable (
    _ server: OpenCodeServer, _ selection: OMPReportSelection, _ etag: String?
  ) async throws(OpenCodeClientError) -> OMPReportFetch = { _, _, _ throws(OpenCodeClientError) in
    throw OpenCodeClientError(message: "Unstubbed")
  }
  var devices: @Sendable (_ server: OpenCodeServer) async throws(OpenCodeClientError) -> [OMPDevice] = {
    _ throws(OpenCodeClientError) in []
  }
  var billing: @Sendable (_ server: OpenCodeServer, _ sessionID: String) async throws(OpenCodeClientError) -> OMPBilling
  var transcribe: @Sendable (
    _ server: OpenCodeServer, _ audio: Data, _ mime: String, _ language: String?
  ) async throws(OpenCodeClientError) -> String = { _, _, _, _ throws(OpenCodeClientError) in
    throw OpenCodeClientError(message: "Unstubbed")
  }
  var transcribeLive: @Sendable (
    _ server: OpenCodeServer, _ audio: AsyncStream<Data>, _ language: String
  ) -> AsyncThrowingStream<String, any Error> = { _, _, _ in
    AsyncThrowingStream { $0.finish(throwing: OpenCodeClientError(message: "Unstubbed")) }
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
    usageForecast: { server, request throws(OpenCodeClientError) in
      do throws(OpenCodeClientError) {
        let response = try await OpenCodeClient.perform(
          path: "/api/omp/usage/forecast",
          query: request.since.map { [URLQueryItem(name: "since", value: String(Int64($0)))] } ?? [],
          timeout: 30,
          headers: request.etag.map { ["If-None-Match": $0] } ?? [:],
          server: server
        )
        let payload: OpenCodeClient.DataPayload<OMPUsageForecast> = try OpenCodeClient.decoded(from: response)
        return .updated(payload.data, etag: response.etag)
      } catch {
        if error.statusCode == 304 { return .notModified }
        if error.isUnsupported || error.statusCode.map(OpenCodeClient.missingRouteStatuses.contains) == true {
          return .unsupported
        }
        throw error
      }
    },
    report: { server, selection, etag throws(OpenCodeClientError) in
      do throws(OpenCodeClientError) {
        let response = try await OpenCodeClient.perform(
          path: "/api/omp/report",
          query: [
            URLQueryItem(name: "device", value: selection.device),
            URLQueryItem(name: "range", value: selection.range.rawValue),
            URLQueryItem(name: "timeZone", value: TimeZone.current.identifier),
          ],
          timeout: 30,
          headers: etag.map { ["If-None-Match": $0] } ?? [:],
          server: server
        )
        let payload: OpenCodeClient.DataPayload<OMPReport> = try OpenCodeClient.decoded(from: response)
        return .updated(payload.data, etag: response.etag)
      } catch {
        if error.statusCode == 304 { return .notModified }
        if error.isUnsupported || error.statusCode.map(OpenCodeClient.missingRouteStatuses.contains) == true {
          return .unsupported
        }
        throw error
      }
    },
    devices: { server throws(OpenCodeClientError) in
      let payload: OpenCodeClient.DataPayload<[OMPDevice]> = try await OpenCodeClient.request(
        path: "/api/omp/devices", server: server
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
    },
    transcribeLive: { server, audio, language in
      OpenCodeClient.transcribeLive(server, audio: audio, language: language)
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
