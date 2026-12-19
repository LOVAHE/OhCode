import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct TranscriptUpdatesTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let session = OpenCodeSession(id: "ses_updates", title: "Updates", projectID: "p", directory: "/project", updatedAt: .distantPast)
  private let first = OpenCodeTranscriptItem.userText(id: "msg_001", text: "Start")
  private let reply = OpenCodeTranscriptItem.assistantMarkdown(id: "msg_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Old"))
  private let second = OpenCodeTranscriptItem.userText(id: "msg_003", text: "More")

  private func markdown(_ id: String, _ text: String) -> OpenCodeTranscriptItem {
    .assistantMarkdown(id: id, blocks: OpenCodeMarkdownBlock.blocks(from: text))
  }

  private func state(
    items: [OpenCodeTranscriptItem]? = nil,
    watermark: Int64? = 1_000
  ) -> SessionFeature.State {
    var state = SessionFeature.State(server: server, session: session, cachedItems: items ?? [first, reply, second])
    state.initialTranscriptIsFresh = true
    if let watermark {
      state.transcriptWatermark = .init(
        serverID: server.persistenceID, sessionID: session.id, revertMessageID: nil, value: watermark
      )
    }
    return state
  }

  @Test func anInvalidationMergesOnlyTheChangedMessagesIntoTheWindow() async {
    let edited = markdown("msg_002-text-0", "Edited")
    let next = markdown("msg_004-text-0", "New")
    let since = LockIsolated<[Int64]>([])
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state()) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return []
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        since.withValue { $0.append(watermark) }
        return OpenCodeTranscriptUpdates(messages: [
          .init(id: "msg_000", items: [.userText(id: "msg_000", text: "Before the window")]),
          .init(id: "msg_002", items: [edited]),
          .init(id: "msg_003", items: [second]),
          .init(id: "msg_004", items: [next]),
        ], watermark: 2_000, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == [first, edited, second, next])
    #expect(store.state.transcriptWatermark?.value == 2_000)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == [first, edited, second, next], "Messages reported again replace their rows, never repeat them")
    #expect(since.value == [1_000, 2_000])
    #expect(pages.value == 0)
    await store.finish()
  }

  @Test func aSettlementOutsideTheWindowReadsOnlyWhatChanged() async {
    let next = markdown("msg_004-text-0", "Done")
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state()) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return []
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        OpenCodeTranscriptUpdates(messages: [.init(id: "msg_004", items: [next])], watermark: 1_500, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.settlement(messageID: "msg_004")))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == [first, reply, second, next])
    #expect(pages.value == 0)
    await store.finish()
  }

  @Test func aNewMessageReportedBeforeAHeldOneGoesAboveIt() async {
    let between = markdown("msg_002-text-0", "Between")
    let store = TestStore(initialState: state(items: [first, second])) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        OpenCodeTranscriptUpdates(messages: [
          .init(id: "msg_002", items: [between]),
          .init(id: "msg_003", items: [second]),
        ], watermark: 1_500, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == [first, between, second])
    await store.finish()
  }

  @Test(arguments: [true, false])
  func moreChangesThanOneReadOrAnOldServerReadTheWholePage(hasMore: Bool) async {
    let page = [first, markdown("msg_002-text-0", "Edited"), second]
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state()) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return page
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        hasMore
          ? OpenCodeTranscriptUpdates(messages: [.init(id: "msg_002", items: [page[1]])], watermark: 2_000, hasMore: true)
          : nil
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(pages.value == 1)
    #expect(store.state.items == page)
    await store.finish()
  }

  @Test(arguments: ["unknown", "revert", "gap", "otherServer", "open"])
  func withoutAUsableWatermarkTheRefreshReadsThePage(condition: String) async {
    var initial = state()
    var reason = SessionFeature.RefreshReason.invalidation
    switch condition {
    case "unknown": initial.transcriptWatermark = nil
    case "revert": initial.session?.revertMessageID = "msg_002"
    case "gap": initial.missedEvents = .init(itemID: "msg_003", messageID: "msg_003", refreshID: 0)
    case "otherServer": initial.transcriptWatermark?.serverID = "elsewhere"
    default: reason = .open
    }
    let updates = LockIsolated(0)
    let pages = LockIsolated(0)
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return [first, reply, second]
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        updates.withValue { $0 += 1 }
        return OpenCodeTranscriptUpdates(messages: [], watermark: watermark, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(reason))
    await store.receive(\.refreshResponse)
    #expect(updates.value == 0)
    #expect(pages.value == 1)
    await store.skipInFlightEffects()
  }

  @Test func aMessageThatCantBePlacedFallsBackToThePage() async {
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state(items: [first, second])) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return [first, reply, second]
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        OpenCodeTranscriptUpdates(messages: [.init(id: "msg_002", items: [reply])], watermark: 1_500, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == [first, second])
    #expect(store.state.transcriptWatermark == nil)
    await store.receive(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(pages.value == 1)
    #expect(store.state.items == [first, reply, second])
    await store.finish()
  }

  @Test(arguments: [true, false])
  func aPageReadKeepsTheServersWatermarkForTheNextRefresh(serverReportsIt: Bool) async {
    let json = #"{"data":[{"id":"msg_003","type":"user","text":"More"},{"id":"msg_001","type":"user","text":"Start"}],"cursor":{"next":null}"#
      + (serverReportsIt ? #","watermark":1234}"# : "}")
    let since = LockIsolated<[Int64]>([])
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state(watermark: nil)) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ throws(OpenCodeClientError) in
        pages.withValue { $0 += 1 }
        return try OpenCodeClient.decodeTranscript(Data(json.utf8))
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        since.withValue { $0.append(watermark) }
        return OpenCodeTranscriptUpdates(messages: [], watermark: watermark, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items.map(\.id) == ["msg_001", "msg_003"])
    #expect(store.state.transcriptWatermark?.value == (serverReportsIt ? Int64(1_234) : nil))

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(since.value == (serverReportsIt ? [Int64(1_234)] : []))
    #expect(pages.value == (serverReportsIt ? 1 : 2))
    await store.finish()
  }

  @Test func decodingUpdatesKeepsServerOrderAndTheWatermark() throws {
    let json = #"""
    {"data":[{"id":"msg_001","type":"user","text":"Start"},{"id":"msg_002","type":"assistant","content":[{"type":"text","text":"Hi"}]}],"watermark":2000,"hasMore":true}
    """#
    let updates = try #require(try OpenCodeClient.decodeTranscriptUpdates(Data(json.utf8)))
    #expect(updates.messages.map(\.id) == ["msg_001", "msg_002"])
    #expect(updates.messages[1].items.map(\.id) == ["msg_002-text-0"])
    #expect(updates.watermark == 2_000)
    #expect(updates.hasMore)

    let oldServer = #"{"data":[{"id":"msg_001","type":"user","text":"Start"}],"cursor":{"next":null}}"#
    #expect(try OpenCodeClient.decodeTranscriptUpdates(Data(oldServer.utf8)) == nil)
  }
}
