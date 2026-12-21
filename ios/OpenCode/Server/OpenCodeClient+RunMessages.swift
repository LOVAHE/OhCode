import Foundation

nonisolated extension OpenCodeClient {
  @concurrent
  static func requestMessage(
    _ server: OpenCodeServer,
    sessionID: String,
    messageID: String
  ) async throws(OpenCodeClientError) -> [OpenCodeTranscriptItem] {
    LabMarks.mark("message_request", sessionID: sessionID)
    let data = try await perform(
      path: "/api/session/\(sessionID)/message/\(messageID)",
      server: server
    )
    LabMarks.mark("message_response", sessionID: sessionID)
    LabMarks.mark("message_bytes(\(data.count))", sessionID: sessionID)
    let message = try decoded(DataPayload<MessagePayload>.self, from: data, describing: "message").data
    if let reading = contextUsage(of: message) {
      TranscriptContextCapture.current?.record(reading, nextCursor: nil)
    }
    return parsedItems(for: message)
  }
}
