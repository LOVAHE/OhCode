import ComposableArchitecture
import CryptoKit
import Foundation

nonisolated struct OpenCodeMediaUpload: Equatable, Decodable, Sendable {
  var hash: String
  var mime: String
  var bytes: Int64
  var width: Int?
  var height: Int?
}

nonisolated enum OpenCodeMediaUploadEvent: Equatable, Sendable {
  case progress(sent: Int64)
  case finished(OpenCodeMediaUpload)
}

nonisolated extension OpenCodeClientError {
  static let mediaUploadUnsupported = Self(
    message: "This server doesn’t take photo uploads.",
    isUnsupported: true
  )

  static let missingMediaMessage = "An attached image is no longer on the server. Remove it and attach it again."
}

extension SharedKey where Self == InMemoryKey<Set<String>>.Default {
  static var mediaUploadUnsupportedServerIDs: Self {
    Self[.inMemory("media-upload-unsupported-servers"), default: []]
  }
}

nonisolated extension OpenCodeMediaReference {
  static func hash(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

nonisolated extension OpenCodeOutgoingAttachment {
  static let uploadableMediaTypes: Set<String> = [
    "image/jpeg", "image/png", "image/gif", "image/webp", "image/heic", "image/heif",
  ]

  var needsMediaUpload: Bool {
    mediaHash == nil && !data.isEmpty && voiceTranscript == nil
      && Self.uploadableMediaTypes.contains(mime.lowercased())
  }
}

nonisolated extension OpenCodeClient {
  static let mediaUploadPath = "/api/experimental/media"
  static let missingRouteStatuses: Set<Int> = [404, 405, 501]

  static func uploadMedia(
    _ server: OpenCodeServer,
    data: Data,
    mime: String
  ) -> AsyncThrowingStream<OpenCodeMediaUploadEvent, any Error> {
    AsyncThrowingStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
      let task = Task {
        do {
          let uploaded = try await performMediaUpload(server, data: data, mime: mime) { sent in
            continuation.yield(.progress(sent: sent))
          }
          continuation.yield(.finished(uploaded))
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  @concurrent
  static func requestMediaExists(_ server: OpenCodeServer, hash: String) async throws(OpenCodeClientError) -> Bool {
    guard OpenCodeMediaReference.isValidHash(hash) else { return false }
    do throws(OpenCodeClientError) {
      _ = try await perform(path: "\(mediaUploadPath)/\(hash)", method: "HEAD", retry: .once, server: server)
      return true
    } catch {
      if error.statusCode == 404 { return false }
      if error.statusCode == 405 || error.statusCode == 501 { return true }
      throw error
    }
  }

  @concurrent
  static func requestDeleteMedia(_ server: OpenCodeServer, hash: String) async throws(OpenCodeClientError) {
    guard OpenCodeMediaReference.isValidHash(hash) else { return }
    do throws(OpenCodeClientError) {
      _ = try await perform(
        path: "\(mediaUploadPath)/\(hash)", method: "DELETE", idempotency: .idempotent, retry: .once, server: server
      )
    } catch {
      if let status = error.statusCode, missingRouteStatuses.contains(status) || status == 409 { return }
      throw error
    }
  }

  @concurrent
  private static func performMediaUpload(
    _ server: OpenCodeServer,
    data: Data,
    mime: String,
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws -> OpenCodeMediaUpload {
    guard server.endpoint(path: mediaUploadPath) != nil else {
      throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
    }
    let contact = server.persistenceID
    @Dependency(\.serverLink) var link
    do {
      return try await NetworkRetry.run(
        NetworkRetry.currentPolicy(default: .send),
        idempotency: .idempotent,
        label: "PUT \(mediaUploadPath)",
        reachable: { await ServerContact.shared.next(from: contact) }
      ) { _ throws(OpenCodeClientError) in
        let target = await link.route(server)
        guard let url = target.endpoint(path: mediaUploadPath) else {
          throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
        }
        let sentAt = ContinuousClock.now
        do throws(OpenCodeClientError) {
          return try await putMedia(to: url, data: data, mime: mime, server: target, progress: progress)
        } catch {
          if let transport = error.transport {
            if transport == .notSent { link.invalidate(server, target.url) } else { link.requestFailed(server, target.url, sentAt) }
          }
          throw error
        }
      }
    } catch {
      if Task.isCancelled { throw CancellationError() }
      throw error
    }
  }

  @concurrent
  private static func putMedia(
    to url: URL,
    data: Data,
    mime: String,
    server: OpenCodeServer,
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws(OpenCodeClientError) -> OpenCodeMediaUpload {
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    request.timeoutInterval = 120
    request.setValue(mime, forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    server.authorize(&request)

    let observation = NetworkObservation(request: request, diagnosticPath: mediaUploadPath, uploadBytes: data.count)
    defer { observation.end() }
    @Dependency(\.openCodeTransport) var sessions
    let body: Data
    let response: URLResponse
    do {
      (body, response) = try await sessions.request.upload(
        for: observation.request,
        from: data,
        delegate: UploadProgressDelegate(report: progress, metrics: observation.delegate)
      )
      observation.received(body, response: response)
    } catch {
      observation.failed(error)
      let transport = TransportFailure(error)
      if !Task.isCancelled {
        AppLog.network.notice("Media upload: \(logDescription(error)) → \(transport?.rawValue ?? "not retryable")")
      }
      throw transport.map(OpenCodeClientError.unreachable)
        ?? OpenCodeClientError(message: OpenCodeClientError.unreachableMessage)
    }
    guard let status = (response as? HTTPURLResponse)?.statusCode else {
      throw OpenCodeClientError(message: "The server returned an invalid response.")
    }
    if missingRouteStatuses.contains(status) {
      throw OpenCodeClientError.mediaUploadUnsupported
    }
    guard (200..<300).contains(status) else {
      throw OpenCodeClientError(
        message: mediaUploadFailureMessage(status: status),
        statusCode: status,
        retryAfter: OpenCodeClientError.retryAfter((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"))
      )
    }
    ServerContact.shared.heard(from: server.persistenceID)
    let uploaded = try decoded(OpenCodeMediaUpload.self, from: MeasuredResponse(
      data: body, requestID: observation.id, correlation: observation.correlation
    ), describing: "media upload")
    guard OpenCodeMediaReference.isValidHash(uploaded.hash) else {
      throw OpenCodeClientError(message: "The media upload does not match the current OpenCode V2 contract.")
    }
    return uploaded
  }

  static func mediaUploadFailureMessage(status: Int) -> String {
    switch status {
    case 401: OpenCodeClientError.rejectedCredentialsMessage
    case 413: "This photo is too large for the server."
    case 415: "The server can’t take this kind of image."
    default: "The server returned HTTP \(status)."
    }
  }
}
