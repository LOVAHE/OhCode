import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
@Suite(.serialized)
struct ImageMediaUploadTests {
  private typealias Continuation = AsyncThrowingStream<OpenCodeMediaUploadEvent, any Error>.Continuation

  private let server = OpenCodeServer(url: "http://localhost:4096", username: "", password: "")
  private let session = OpenCodeSession(id: "ses_1", title: "Photos", projectID: "p", directory: "/project", updatedAt: .now)

  private func photo(_ n: Int) -> OpenCodeOutgoingAttachment {
    OpenCodeOutgoingAttachment(id: UUID(n), data: Data(repeating: UInt8(n), count: 100), mime: "image/jpeg")
  }

  private func hash(_ n: Int) -> String {
    String(repeating: String(n, radix: 16), count: 64)
  }

  private func uploaded(_ n: Int) -> OpenCodeMediaUpload {
    OpenCodeMediaUpload(hash: hash(n), mime: "image/jpeg", bytes: 100, width: 10, height: 10)
  }

  private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<500 where !condition() { await Task.yield() }
  }

  private func resetUnsupportedServers() {
    @Shared(.mediaUploadUnsupportedServerIDs) var unsupported
    $unsupported.withLock { $0 = [] }
  }

  @Test func picksUploadThreeAtATimeInPickOrderAndBecomeMediaReferences() async {
    let uploads = LockIsolated<[UInt8: Continuation]>([:])
    let terminated = LockIsolated<Set<UInt8>>([])
    let deleted = LockIsolated<[String]>([])
    let store = TestStore(initialState: SessionFeature.State(server: server, session: session, cachedItems: [])) {
      SessionFeature()
    } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.deleteMedia = { _, hash in deleted.withValue { $0.append(hash) } }
      $0.openCodeClient.uploadMedia = { _, data, mime in
        #expect(mime == "image/jpeg")
        let (stream, continuation) = AsyncThrowingStream<OpenCodeMediaUploadEvent, any Error>.makeStream()
        let key = data.first ?? 0
        continuation.onTermination = { _ in terminated.withValue { _ = $0.insert(key) } }
        uploads.withValue { $0[key] = continuation }
        return stream
      }
    }
    let p1 = photo(1), p2 = photo(2), p3 = photo(3), p4 = photo(4)

    await store.send(.attachmentAdded(p1)) {
      $0.pendingAttachments = [p1]
      $0.imageUploads = [p1.id: .uploading]
      $0.imageUploadSent = [p1.id: 0]
    }
    await store.send(.attachmentAdded(p2)) {
      $0.pendingAttachments = [p1, p2]
      $0.imageUploads[p2.id] = .uploading
      $0.imageUploadSent[p2.id] = 0
    }
    await store.send(.attachmentAdded(p3)) {
      $0.pendingAttachments = [p1, p2, p3]
      $0.imageUploads[p3.id] = .uploading
      $0.imageUploadSent[p3.id] = 0
    }
    await store.send(.attachmentAdded(p4)) {
      $0.pendingAttachments = [p1, p2, p3, p4]
      $0.imageUploads[p4.id] = .queued
    }
    await waitUntil { uploads.value.count == 3 }
    #expect(Set(uploads.value.keys) == [1, 2, 3], "The fourth waits for a free slot")
    #expect(store.state.isUploadingFiles)

    uploads.value[1]?.yield(.progress(sent: 50))
    await store.receive(.composerAttachments(.imageUploadProgress(id: p1.id, sent: 50))) {
      $0.imageUploadSent[p1.id] = 50
    }

    uploads.value[2]?.yield(.finished(uploaded(2)))
    uploads.value[2]?.finish()
    await store.receive(.composerAttachments(.imageUploadFinished(id: p2.id, .success(uploaded(2))))) {
      $0.imageUploads[p2.id] = nil
      $0.imageUploadSent[p2.id] = nil
      $0.pendingAttachments[1].mediaHash = hash(2)
      $0.pendingAttachments[1].byteCount = 100
      $0.imageUploads[p4.id] = .uploading
      $0.imageUploadSent[p4.id] = 0
    }
    #expect(store.state.pendingAttachments[1].promptURI == "media:" + hash(2))
    #expect(!store.state.pendingAttachments[1].data.isEmpty, "The thumbnail keeps its local bytes")
    await waitUntil { uploads.value[4] != nil }

    await store.send(.attachmentRemoved(2)) {
      $0.pendingAttachments.remove(at: 2)
      $0.imageUploads[p3.id] = nil
      $0.imageUploadSent[p3.id] = nil
    }
    await waitUntil { terminated.value.contains(3) }
    #expect(terminated.value.contains(3), "Removing a thumbnail cancels its upload")
    let p3Hash = OpenCodeMediaReference.hash(of: p3.data)
    await store.receive(.composerAttachments(.imageDiscarded(p3, wasUploading: true)))
    await store.receive(.composerAttachments(.mediaDeletionDue(hash: p3Hash, attempt: 1, settling: true)))
    await store.receive(.composerAttachments(.mediaDeletionDue(hash: p3Hash, attempt: 2, settling: false)))
    await waitUntil { deleted.value.count == 2 }
    #expect(deleted.value == [p3Hash, p3Hash], "A PUT that may have landed is deleted by its local hash, then once more after it settles")

    uploads.value[1]?.yield(.finished(uploaded(1)))
    uploads.value[1]?.finish()
    await store.receive(.composerAttachments(.imageUploadFinished(id: p1.id, .success(uploaded(1))))) {
      $0.imageUploads[p1.id] = nil
      $0.imageUploadSent[p1.id] = nil
      $0.pendingAttachments[0].mediaHash = hash(1)
      $0.pendingAttachments[0].byteCount = 100
    }
    uploads.value[4]?.yield(.finished(uploaded(4)))
    uploads.value[4]?.finish()
    await store.receive(.composerAttachments(.imageUploadFinished(id: p4.id, .success(uploaded(4))))) {
      $0.imageUploads = [:]
      $0.imageUploadSent = [:]
      $0.pendingAttachments[2].mediaHash = hash(4)
      $0.pendingAttachments[2].byteCount = 100
    }
    #expect(!store.state.isUploadingFiles)
    #expect(store.state.pendingAttachments.map(\.promptURI) == [1, 2, 4].map { "media:" + hash($0) })
    await store.finish()
  }

  @Test func sendWaitsForPhotoUploadsAndPostsMediaReferences() async {
    let (stream, upload) = AsyncThrowingStream<OpenCodeMediaUploadEvent, any Error>.makeStream()
    let sent = LockIsolated<[[String]]>([])
    var state = SessionFeature.State(server: server, session: session, cachedItems: [])
    state.draft = "What is this?"
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.uuid = .incrementing
      $0.openCodeClient.uploadMedia = { _, _, _ in stream }
      $0.openCodeClient.sendPrompt = { _, _, _, attachments, _, _, _ in
        sent.withValue { $0.append(attachments.map(\.promptURI)) }
      }
      $0.openCodeClient.waitForIdle = OpenCodeClient.idleNow
      $0.openCodeClient.getSession = { _, _ in self.session }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.attachmentAdded(photo(1)))
    #expect(store.state.imageUploads[photo(1).id] == .uploading)
    await store.send(.sendTapped) {
      $0.sendAfterUploads = .steer
    }
    #expect(store.state.promptStates.isEmpty, "Nothing posts while a photo uploads")
    #expect(store.state.draft == "What is this?")

    upload.yield(.finished(uploaded(1)))
    upload.finish()
    await store.receive(\.composerAttachments.imageUploadFinished)
    await store.receive(\.deferredSendReady) {
      $0.sendAfterUploads = nil
      $0.pendingAttachments = []
      $0.draft = ""
    }
    await store.receive(\.promptAdmitted)
    #expect(sent.value == [["media:" + hash(1)]], "The prompt carries the reference, not the bytes")
    await store.finish()
  }

  @Test func serverWithoutTheRouteKeepsPhotosInline() async {
    defer { resetUnsupportedServers() }
    let calls = LockIsolated(0)
    let officialServer = OpenCodeServer(url: "http://localhost:4097", username: "", password: "")
    let store = TestStore(initialState: SessionFeature.State(server: officialServer, session: session, cachedItems: [])) {
      SessionFeature()
    } withDependencies: {
      $0.openCodeClient.uploadMedia = { _, _, _ in
        calls.withValue { $0 += 1 }
        return AsyncThrowingStream { $0.finish(throwing: OpenCodeClientError.mediaUploadUnsupported) }
      }
    }
    let p1 = photo(1), p2 = photo(2)
    #expect(store.state.supportsMediaUpload)

    await store.send(.attachmentAdded(p1)) {
      $0.pendingAttachments = [p1]
      $0.imageUploads = [p1.id: .uploading]
      $0.imageUploadSent = [p1.id: 0]
    }
    await store.receive(.composerAttachments(.imageUploadFinished(id: p1.id, .failure(.mediaUploadUnsupported)))) {
      $0.imageUploads = [:]
      $0.imageUploadSent = [:]
    }
    #expect(!store.state.supportsMediaUpload)
    await store.send(.attachmentAdded(p2)) {
      $0.pendingAttachments = [p1, p2]
    }
    #expect(calls.value == 1, "Once the server says no, nothing more uploads to it")
    #expect(store.state.pendingAttachments.allSatisfy { $0.promptURI.hasPrefix("data:image/jpeg;base64,") })
    #expect(store.state.canSendPrompt)
    await store.finish()
  }

  @Test func failedPhotoUploadBlocksSendUntilRetried() async {
    let attempts = LockIsolated(0)
    let failure = OpenCodeClientError(message: "The server returned HTTP 500.", statusCode: 500)
    let success = uploaded(1)
    let store = TestStore(initialState: SessionFeature.State(server: server, session: session, cachedItems: [])) {
      SessionFeature()
    } withDependencies: {
      $0.openCodeClient.uploadMedia = { _, _, _ in
        attempts.withValue { $0 += 1 }
        let attempt = attempts.value
        return AsyncThrowingStream { continuation in
          if attempt == 1 {
            continuation.finish(throwing: failure)
          } else {
            continuation.yield(.finished(success))
            continuation.finish()
          }
        }
      }
    }
    let p1 = photo(1)

    await store.send(.attachmentAdded(p1)) {
      $0.pendingAttachments = [p1]
      $0.imageUploads = [p1.id: .uploading]
      $0.imageUploadSent = [p1.id: 0]
    }
    await store.receive(.composerAttachments(.imageUploadFinished(id: p1.id, .failure(failure)))) {
      $0.imageUploads = [p1.id: .failed("Couldn’t upload")]
      $0.imageUploadSent = [:]
    }
    #expect(!store.state.canSendPrompt)
    await store.send(.sendTapped)
    #expect(store.state.promptStates.isEmpty)

    await store.send(.composerAttachments(.imageRetryTapped(p1.id))) {
      $0.imageUploads = [p1.id: .uploading]
      $0.imageUploadSent = [p1.id: 0]
    }
    await store.receive(.composerAttachments(.imageUploadFinished(id: p1.id, .success(uploaded(1))))) {
      $0.imageUploads = [:]
      $0.imageUploadSent = [:]
      $0.pendingAttachments[0].mediaHash = hash(1)
      $0.pendingAttachments[0].byteCount = 100
    }
    #expect(attempts.value == 2)
    #expect(store.state.canSendPrompt)
    await store.finish()
  }

  private func referenced(_ n: Int, id: Int? = nil) -> OpenCodeOutgoingAttachment {
    var attachment = OpenCodeOutgoingAttachment(id: UUID(id ?? n), data: Data(repeating: UInt8(n), count: 100), mime: "image/jpeg")
    attachment.mediaHash = hash(n)
    attachment.byteCount = 100
    return attachment
  }

  @Test func removingAnUploadedPhotoDeletesItOnTheServer() async {
    let deleted = LockIsolated<[String]>([])
    let success = uploaded(1)
    let store = TestStore(initialState: SessionFeature.State(server: server, session: session, cachedItems: [])) {
      SessionFeature()
    } withDependencies: {
      $0.openCodeClient.deleteMedia = { _, hash in deleted.withValue { $0.append(hash) } }
      $0.openCodeClient.uploadMedia = { _, _, _ in
        AsyncThrowingStream { continuation in
          continuation.yield(.finished(success))
          continuation.finish()
        }
      }
    }
    let p1 = photo(1)

    await store.send(.attachmentAdded(p1)) {
      $0.pendingAttachments = [p1]
      $0.imageUploads = [p1.id: .uploading]
      $0.imageUploadSent = [p1.id: 0]
    }
    await store.receive(.composerAttachments(.imageUploadFinished(id: p1.id, .success(success)))) {
      $0.imageUploads = [:]
      $0.imageUploadSent = [:]
      $0.pendingAttachments[0].mediaHash = hash(1)
      $0.pendingAttachments[0].byteCount = 100
    }
    let landed = store.state.pendingAttachments[0]
    await store.send(.attachmentRemoved(0)) {
      $0.pendingAttachments = []
    }
    await store.receive(.composerAttachments(.imageDiscarded(landed, wasUploading: false)))
    await store.finish()
    #expect(deleted.value == [hash(1)])
  }

  @Test func photoStillHeldElsewhereIsNotDeleted() async {
    let deleted = LockIsolated<[String]>([])
    var state = SessionFeature.State(server: server, session: session, cachedItems: [])
    let kept = referenced(1, id: 11)
    let queued = referenced(2)
    let sent = referenced(3)
    state.pendingAttachments = [referenced(1), kept, queued, sent]
    state.failedSends = [
      SessionFeature.FailedSend(
        pending: SessionFeature.PendingPrompt(messageID: "msg_failed", text: "", attachments: [referenced(2, id: 12)], requestEpoch: 0),
        reason: "Couldn’t send message"
      ),
    ]
    state.items = [
      .userImages(id: "msg_sent-images", images: [OpenCodeImageAttachment(id: "msg_sent-img-0", data: Data(), mediaHash: hash(3))]),
    ]
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.openCodeClient.deleteMedia = { _, hash in deleted.withValue { $0.append(hash) } }
    }

    await store.send(.attachmentRemoved(0)) {
      $0.pendingAttachments = [kept, queued, sent]
    }
    await store.receive(.composerAttachments(.imageDiscarded(referenced(1), wasUploading: false)))
    await store.send(.attachmentRemoved(1)) {
      $0.pendingAttachments = [kept, sent]
    }
    await store.receive(.composerAttachments(.imageDiscarded(queued, wasUploading: false)))
    await store.send(.attachmentRemoved(1)) {
      $0.pendingAttachments = [kept]
    }
    await store.receive(.composerAttachments(.imageDiscarded(sent, wasUploading: false)))
    await store.finish()
    #expect(deleted.value.isEmpty, "Another thumbnail, a failed send and a sent message still use these")
  }

  @Test func refusedOrFailedDeletionsStayQuiet() async {
    let attempts = LockIsolated(0)
    var state = SessionFeature.State(server: server, session: session, cachedItems: [])
    state.pendingAttachments = [referenced(1)]
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.deleteMedia = { _, _ throws(OpenCodeClientError) in
        attempts.withValue { $0 += 1 }
        throw OpenCodeClientError(message: "The server returned HTTP 500.", statusCode: 500)
      }
    }

    await store.send(.attachmentRemoved(0)) {
      $0.pendingAttachments = []
    }
    await store.receive(.composerAttachments(.imageDiscarded(referenced(1), wasUploading: false)))
    await store.receive(.composerAttachments(.mediaDeletionDue(hash: hash(1), attempt: 2, settling: false)))
    await store.finish()
    #expect(attempts.value == 2, "Tried once more later, then given up without a word")
  }

  @Test(arguments: [(204, false), (404, false), (405, false), (409, false), (501, false), (500, true)])
  func deletionTreatsGoneAndRefusedAsDone(status: Int, throwsError: Bool) async {
    let fixture = WireFixture { _ in .status(status) }
    defer { fixture.close() }
    let target = hash(1)

    var thrown = false
    do throws(OpenCodeClientError) {
      try await OpenCodeClient.liveValue.deleteMedia(fixture.server, target)
    } catch {
      thrown = true
    }
    #expect(thrown == throwsError)
    #expect(fixture.requests.first?.route == "DELETE /api/experimental/media/\(target)")
  }

  @Test func localHashMatchesTheServersSHA256() {
    #expect(OpenCodeMediaReference.hash(of: Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  @Test func missingReferencesUploadAgainOrGoInline() async {
    var kept = photo(1)
    kept.mediaHash = hash(1)
    var lost = photo(2)
    lost.mediaHash = hash(2)
    var client = OpenCodeClient.testValue
    client.mediaExists = { [gone = hash(2)] _, hash in hash != gone }
    let reuploaded = uploaded(3)
    client.uploadMedia = { _, _, _ in
      AsyncThrowingStream { continuation in
        continuation.yield(.finished(reuploaded))
        continuation.finish()
      }
    }

    var fixed = lost
    fixed.mediaHash = hash(3)
    fixed.byteCount = 100
    #expect(await SessionFeature.repairMissingMedia([kept, lost], server: server, client: client) == .repaired([kept, fixed]))
    #expect(await SessionFeature.repairMissingMedia([kept], server: server, client: client) == .intact)

    var cold = lost
    cold.data = Data()
    #expect(await SessionFeature.repairMissingMedia([cold], server: server, client: client) == .missing)

    client.uploadMedia = nil
    var inline = lost
    inline.mediaHash = nil
    #expect(await SessionFeature.repairMissingMedia([lost], server: server, client: client) == .repaired([inline]))
  }

  @Test func uploadAnswerDecodesTheContract() throws {
    let answer = try JSONDecoder().decode(OpenCodeMediaUpload.self, from: Data(#"""
    {"hash":"\#(hash(10))","mime":"image/png","bytes":123456,"width":1568,"height":1176}
    """#.utf8))
    #expect(answer == OpenCodeMediaUpload(hash: hash(10), mime: "image/png", bytes: 123456, width: 1568, height: 1176))
    let unsized = try JSONDecoder().decode(OpenCodeMediaUpload.self, from: Data(#"{"hash":"\#(hash(11))","mime":"image/heic","bytes":9}"#.utf8))
    #expect(unsized.width == nil && unsized.height == nil)
    #expect(OpenCodeClient.mediaUploadFailureMessage(status: 413) == "This photo is too large for the server.")
  }

  @Test func uploadPutsTheBytesWithTheirType() async throws {
    let answer = #"{"hash":"\#(hash(10))","mime":"image/png","bytes":3}"#
    let fixture = WireFixture { request in
      request.route == "PUT /api/experimental/media" ? .json(status: 200, body: answer) : .status(404)
    }
    defer { fixture.close() }
    let upload = try #require(OpenCodeClient.liveValue.uploadMedia)

    var last: OpenCodeMediaUploadEvent?
    for try await event in upload(fixture.server, Data([1, 2, 3]), "image/png") { last = event }

    #expect(last == .finished(OpenCodeMediaUpload(hash: hash(10), mime: "image/png", bytes: 3)))
    let put = try #require(fixture.requests.first { $0.route == "PUT /api/experimental/media" })
    #expect(put.headers["Content-Type"] == "image/png")
    #expect(put.headers["Authorization"] == fixture.server.basicAuthorization)
    if !put.body.isEmpty { #expect(put.body == Data([1, 2, 3])) }
  }

  @Test(arguments: [(404, true), (405, true), (501, true), (413, false), (415, false)])
  func uploadRefusalsTellAMissingRouteApart(status: Int, unsupported: Bool) async throws {
    let fixture = WireFixture { _ in .json(status: status, body: #"{"error":"No"}"#) }
    defer { fixture.close() }
    let upload = try #require(OpenCodeClient.liveValue.uploadMedia)

    await #expect {
      for try await _ in upload(fixture.server, Data([1]), "image/jpeg") {}
    } throws: { error in
      (error as? OpenCodeClientError)?.isUnsupported == unsupported
    }
  }

  @Test func existenceIsAHeadOfTheMedia() async throws {
    let present = "HEAD /api/experimental/media/\(hash(1))"
    let fixture = WireFixture { request in request.route == present ? .status(200) : .status(404) }
    defer { fixture.close() }

    #expect(try await OpenCodeClient.liveValue.mediaExists(fixture.server, hash(1)))
    #expect(try await OpenCodeClient.liveValue.mediaExists(fixture.server, hash(2)) == false)
  }

  @Test func onlyContractImageTypesUpload() {
    #expect(photo(1).needsMediaUpload)
    #expect(!OpenCodeOutgoingAttachment(data: Data([1]), mime: "image/svg+xml").needsMediaUpload)
    #expect(!OpenCodeOutgoingAttachment(data: Data([1]), mime: "application/pdf").needsMediaUpload)
    #expect(!OpenCodeOutgoingAttachment(data: Data(), mime: "image/png").needsMediaUpload)
    var referenced = photo(2)
    referenced.mediaHash = hash(2)
    #expect(!referenced.needsMediaUpload)
  }
}
