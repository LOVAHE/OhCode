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

nonisolated struct OpenCodeTranscriptEvent: Decodable, Equatable, Sendable {
  enum Kind: String, Decodable, Sendable {
    case text
    case done
    case error
  }

  var type: Kind
  var text: String?
}

nonisolated extension OpenCodeClient {
  static let transcribeLivePath = "/api/omp/transcribe/stream"
  static let transcribeLiveFinishDeadline: Duration = .seconds(12)

  static func transcribeLiveRequest(_ server: OpenCodeServer, language: String) -> URLRequest? {
    guard let url = server.endpoint(path: transcribeLivePath, query: [URLQueryItem(name: "language", value: language)]),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    components.scheme = components.scheme?.lowercased() == "https" ? "wss" : "ws"
    guard let socketURL = components.url else { return nil }
    var request = URLRequest(url: socketURL)
    request.timeoutInterval = 60
    server.authorize(&request)
    return request
  }

  static func transcribeLive(
    _ server: OpenCodeServer,
    audio: AsyncStream<Data>,
    language: String
  ) -> AsyncThrowingStream<String, any Error> {
    AsyncThrowingStream { continuation in
      let work = Task {
        do {
          try await followTranscript(server, audio: audio, language: language) { continuation.yield($0) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in work.cancel() }
    }
  }

  @concurrent
  private static func followTranscript(
    _ server: OpenCodeServer,
    audio: AsyncStream<Data>,
    language: String,
    heard: @escaping @Sendable (String) -> Void
  ) async throws {
    @Dependency(\.serverLink) var link
    @Dependency(\.openCodeTransport) var sessions
    let target = await link.route(server)
    guard let request = transcribeLiveRequest(target, language: language) else {
      throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
    }
    let sentAt = ContinuousClock.now
    let socket = sessions.eventStream.webSocketTask(with: request)
    socket.resume()
    try await withTaskCancellationHandler {
      let sender = Task {
        for await chunk in audio { try await socket.send(.data(chunk)) }
        try Task.checkCancellation()
        try await socket.send(.string(#"{"type":"end"}"#))
        try await Task.sleep(for: transcribeLiveFinishDeadline)
        socket.cancel(with: .goingAway, reason: nil)
      }
      defer {
        sender.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
      }
      while true {
        let message: URLSessionWebSocketTask.Message
        do {
          message = try await socket.receive()
        } catch {
          try Task.checkCancellation()
          if let status = (socket.response as? HTTPURLResponse)?.statusCode, status != 101 {
            throw liveTranscriptionError(status: status)
          }
          link.requestFailed(server, target.url, sentAt)
          throw error
        }
        guard case let .string(text) = message else { continue }
        let event = try JSONDecoder().decode(OpenCodeTranscriptEvent.self, from: Data(text.utf8))
        switch event.type {
        case .text:
          if let words = event.text { heard(words) }
        case .done:
          if let words = event.text, !words.isEmpty { heard(words) }
          ServerContact.shared.heard(from: server.persistenceID)
          return
        case .error:
          throw OpenCodeClientError(message: "The server couldn’t transcribe this recording.")
        }
      }
    } onCancel: {
      socket.cancel(with: .goingAway, reason: nil)
    }
  }

  static func liveTranscriptionError(status: Int) -> OpenCodeClientError {
    if missingRouteStatuses.contains(status) { return .transcribeUnsupported }
    return OpenCodeClientError(
      message: status == 401 ? OpenCodeClientError.rejectedCredentialsMessage : "The server returned HTTP \(status).",
      statusCode: status
    )
  }
}
