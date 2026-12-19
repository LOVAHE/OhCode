import ComposableArchitecture
import Foundation

nonisolated struct OpenCodeTranscription: Decodable, Equatable, Sendable {
  var text: String
}

nonisolated extension OpenCodeClientError {
  static let transcribeUnsupported = Self(
    message: "This server doesn’t transcribe dictation.",
    isUnsupported: true
  )
}

nonisolated extension OpenCodeClient {
  static let transcribePath = "/api/omp/transcribe"
  static let transcribeTimeout: TimeInterval = 20

  static func transcribeRequest(
    _ server: OpenCodeServer,
    audio: Data,
    mime: String,
    language: String?
  ) -> URLRequest? {
    let query = language.map { [URLQueryItem(name: "language", value: $0)] } ?? []
    guard let url = server.endpoint(path: transcribePath, query: query) else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = transcribeTimeout
    request.setValue(mime, forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    server.authorize(&request)
    return request
  }

  static func transcription(status: Int, body: Data) throws(OpenCodeClientError) -> String {
    if missingRouteStatuses.contains(status) { throw OpenCodeClientError.transcribeUnsupported }
    guard (200..<300).contains(status) else {
      throw OpenCodeClientError(
        message: status == 401 ? OpenCodeClientError.rejectedCredentialsMessage
          : status == 413 ? "This recording is too long for the server."
          : "The server returned HTTP \(status).",
        statusCode: status
      )
    }
    do {
      return try JSONDecoder().decode(OpenCodeTranscription.self, from: body).text
    } catch {
      throw OpenCodeClientError(message: "The transcription does not match the current OpenCode V2 contract.")
    }
  }

  @concurrent
  static func transcribe(
    _ server: OpenCodeServer,
    audio: Data,
    mime: String,
    language: String?
  ) async throws(OpenCodeClientError) -> String {
    @Dependency(\.serverLink) var link
    @Dependency(\.openCodeTransport) var sessions
    let target = await link.route(server)
    guard let request = transcribeRequest(target, audio: audio, mime: mime, language: language) else {
      throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
    }
    let observation = NetworkObservation(request: request, diagnosticPath: transcribePath, uploadBytes: audio.count)
    defer { observation.end() }
    let sentAt = ContinuousClock.now
    let body: Data
    let response: URLResponse
    do {
      (body, response) = try await sessions.request.upload(for: observation.request, from: audio)
      observation.received(body, response: response)
    } catch {
      observation.failed(error)
      let transport = TransportFailure(error)
      if let transport {
        if transport == .notSent { link.invalidate(server, target.url) } else { link.requestFailed(server, target.url, sentAt) }
      }
      if Task.isCancelled { throw OpenCodeClientError(message: "Transcription was cancelled.") }
      AppLog.network.notice("Transcription: \(logDescription(error)) → \(transport?.rawValue ?? "not retryable")")
      throw transport.map(OpenCodeClientError.unreachable)
        ?? OpenCodeClientError(message: OpenCodeClientError.unreachableMessage)
    }
    guard let status = (response as? HTTPURLResponse)?.statusCode else {
      throw OpenCodeClientError(message: "The server returned an invalid response.")
    }
    let text = try transcription(status: status, body: body)
    ServerContact.shared.heard(from: server.persistenceID)
    return text
  }
}
