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

  @Test(arguments: ["unknown", "revert", "gap", "otherServer", "resumeAfterRevert", "unsettledRunState"])
  func withoutAUsableWatermarkTheRefreshReadsThePage(condition: String) async {
    var initial = state()
    var reason = SessionFeature.RefreshReason.invalidation
    switch condition {
    case "unknown": initial.transcriptWatermark = nil
    case "revert": initial.session?.revertMessageID = "msg_002"
    case "gap": initial.missedEvents = .init(itemID: "msg_003", messageID: "msg_003", refreshID: 0)
    case "otherServer": initial.transcriptWatermark?.serverID = "elsewhere"
    case "resumeAfterRevert":
      initial.session?.revertMessageID = "msg_002"
      initial.transcriptWatermark?.revertMessageID = "msg_002"
      reason = .resume
    default:
      initial.initialTranscriptIsFresh = false
      reason = .runState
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

  @Test(arguments: [SessionFeature.RefreshReason.resume, .reconnect, .runState, .watchdog, .snapshot])
  func wholeWindowReadsAskOnlyWhatChangedSinceTheWatermark(reason: SessionFeature.RefreshReason) async {
    let edited = markdown("msg_002-text-0", "Edited")
    let since = LockIsolated<[Int64]>([])
    let pages = LockIsolated(0)
    var initial = state()
    if reason == .reconnect || reason == .resume {
      initial.missedEvents = .init(itemID: second.id, messageID: second.id, refreshID: 0)
    }
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return [first, edited, second]
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        since.withValue { $0.append(watermark) }
        return OpenCodeTranscriptUpdates(messages: [.init(id: "msg_002", items: [edited])], watermark: 2_000, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(reason))
    await store.receive(\.refreshResponse)
    #expect(since.value == [1_000])
    #expect(pages.value == 0)
    #expect(store.state.items == [first, edited, second])
    #expect(store.state.transcriptWatermark?.value == 2_000)
    #expect(store.state.missedEvents == nil)
    await store.skipInFlightEffects(strict: false)
  }

  @Test(arguments: [400, 404, 401])
  func aServerThatRefusesUpdatedSinceIsReadByPage(status: Int) async {
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state()) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return [first, reply, second]
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "The server returned HTTP \(status).", statusCode: status)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.runState))
    await store.receive(\.refreshResponse)
    #expect(pages.value == (status == 401 ? 0 : 1))
    #expect(store.state.refreshFailed == (status == 401))
    await store.skipInFlightEffects(strict: false)
  }

  @Test func theRunsEndUnderAReadInFlightReadsOnceMore() async {
    let gate = AsyncStream<Void>.makeStream()
    let pages = LockIsolated(0)
    var initial = state(watermark: nil)
    initial.isExternallyActive = true
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        let count = pages.withValue { $0 += 1; return $0 }
        if count == 1 { for await _ in gate.stream { break } }
        return [first, reply, second]
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.invalidation))
    await store.send(.externalRunStateChanged(isRunning: false))
    #expect(store.state.refresh?.followup == .runState)
    gate.continuation.yield(); gate.continuation.finish()
    await store.receive(\.refreshResponse)
    await store.receive(.refreshRequested(.runState))
    await store.receive(\.refreshResponse)
    await store.finish()
    #expect(pages.value == 2)
  }

  @Test(arguments: ["covered", "cutShort", "silent"])
  func aReturnToAStreamThatStayedOpenReadsNothing(condition: String) async {
    var initial = state()
    initial.streamIsHealthy = true
    initial.streamSupportsProjection = true
    initial.hasRenderedFirstContentFrame = true
    initial.isBackgrounded = true
    initial.isSceneActive = false
    initial.isVisible = false
    if condition == "cutShort" { initial.owedReads.owe(.transcript) }
    let pages = LockIsolated(0)
    let updates = LockIsolated(0)
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.serverLink.streamIsOpen = { _ in true }
      $0.serverLink.streamSilence = { _ in condition == "silent" ? .seconds(90) : .seconds(1) }
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.viewSession = { _, _, _ in }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return [first, reply, second]
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        updates.withValue { $0 += 1 }
        return OpenCodeTranscriptUpdates(messages: [], watermark: watermark, hasMore: false)
      }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sceneActiveChanged(true))
    await store.send(.visibilityChanged(true))
    if condition == "covered" {
      #expect(store.state.missedEvents == nil)
      #expect(store.state.refresh == nil)
    } else {
      await store.receive(.refreshRequested(.resume))
      await store.receive(\.refreshResponse)
    }
    await store.skipInFlightEffects(strict: false)
    #expect(pages.value == 0)
    #expect(updates.value == (condition == "covered" ? 0 : 1))
  }

  @Test func onlyAClientErrorOtherThanAuthOrThrottlingMeansUpdatesAreUnsupported() {
    #expect(SessionFeature.updatesAreUnsupported(.init(message: "", statusCode: 400)))
    #expect(SessionFeature.updatesAreUnsupported(.init(message: "", statusCode: 404)))
    #expect(SessionFeature.updatesAreUnsupported(.init(message: "", isUnsupported: true)))
    #expect(!SessionFeature.updatesAreUnsupported(.init(message: "", statusCode: 401)))
    #expect(!SessionFeature.updatesAreUnsupported(.init(message: "", statusCode: 429)))
    #expect(!SessionFeature.updatesAreUnsupported(.init(message: "", statusCode: 500)))
    #expect(!SessionFeature.updatesAreUnsupported(.unreachable(.timedOut)))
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

@MainActor
struct AsideMessageTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let session = OpenCodeSession(id: "ses_aside", title: "Aside", projectID: "p", directory: "/project", updatedAt: .distantPast)

  @Test func pageReadsCarryTheAsideFlagOntoBothRowsOfTheExchange() throws {
    let page = try OpenCodeClient.decodeTranscriptPage(Data(#"""
    {"data":[
      {"id":"msg_aside_004","type":"assistant","aside":true,"content":[{"type":"text","text":"It’s 42."}]},
      {"id":"msg_aside_003","type":"user","aside":true,"text":"/ask what is it?"},
      {"id":"msg_aside_002","type":"assistant","content":[{"type":"text","text":"Done."}]},
      {"id":"msg_aside_001","type":"user","text":"Build it"}
    ],"cursor":{"next":null}}
    """#.utf8))
    #expect(page.items == [
      .userText(id: "msg_aside_001", text: "Build it"),
      .assistantMarkdown(id: "msg_aside_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Done.")),
      .userText(id: "msg_aside_003", text: "/ask what is it?", aside: true),
      .assistantMarkdown(id: "msg_aside_004-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "It’s 42."), aside: true),
    ])
    #expect(page.items.map(\.isAside) == [false, false, true, true])
  }

  @Test func anAbsentFalseOrUnreadableFlagLeavesAMessageOrdinary() throws {
    let page = try OpenCodeClient.decodeTranscriptPage(Data(#"""
    {"data":[
      {"id":"msg_plain_003","type":"assistant","aside":"yes","content":[{"type":"text","text":"Three"}]},
      {"id":"msg_plain_002","type":"user","aside":false,"text":"Two"},
      {"id":"msg_plain_001","type":"user","text":"One"}
    ],"cursor":{"next":null}}
    """#.utf8))
    #expect(page.items == [
      .userText(id: "msg_plain_001", text: "One"),
      .userText(id: "msg_plain_002", text: "Two"),
      .assistantMarkdown(id: "msg_plain_003-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Three")),
    ])
    #expect(page.items.allSatisfy { !$0.isAside })
  }

  @Test func updatedSinceAndSingleMessageReadsCarryTheFlag() throws {
    let updates = try #require(try OpenCodeClient.decodeTranscriptUpdates(Data(#"""
    {"data":[
      {"id":"msg_upd_001","type":"user","aside":true,"text":"/ask why?"},
      {"id":"msg_upd_002","type":"assistant","aside":true,"content":[{"type":"text","text":"Because."}]},
      {"id":"msg_upd_003","type":"user","text":"Carry on"}
    ],"watermark":3000}
    """#.utf8)))
    #expect(updates.messages.map { $0.items.map(\.isAside) } == [[true], [true], [false]])

    let single = try JSONDecoder().decode(
      OpenCodeClient.DataPayload<OpenCodeClient.MessagePayload>.self,
      from: Data(#"{"data":{"id":"msg_one_001","type":"assistant","aside":true,"content":[{"type":"text","text":"Yes."}]}}"#.utf8)
    ).data
    #expect(OpenCodeClient.parsedItems(for: single) == [
      .assistantMarkdown(id: "msg_one_001-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Yes."), aside: true),
    ])
  }

  @Test func theFlagSurvivesTheTranscriptCacheAndOrdinaryRowsEncodeWithoutIt() throws {
    let items: [OpenCodeTranscriptItem] = [
      .userText(id: "msg_cache_001", text: "/ask how?", aside: true),
      .assistantMarkdown(id: "msg_cache_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Like so."), aside: true),
      .userText(id: "msg_cache_003", text: "Thanks"),
    ]
    let restored = try JSONDecoder().decode([OpenCodeTranscriptItem].self, from: JSONEncoder().encode(items))
    #expect(restored == items)
    let plain = try String(decoding: JSONEncoder().encode(OpenCodeTranscriptItem.userText(id: "msg_cache_003", text: "Thanks")), as: UTF8.self)
    #expect(!plain.contains("aside"))
  }

  @Test func theUserMessageOfAnAsideIsMarkedAndNotEditable() throws {
    let entries = TranscriptEntry.build(from: [
      .userText(id: "msg_row_001", text: "Build it"),
      .assistantMarkdown(id: "msg_row_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Done.")),
      .userText(id: "msg_row_003", text: "/ask what is it?", aside: true),
    ])
    let users = entries.filter { $0.userMessageID != nil }
    #expect(users.compactMap { TranscriptUserMessage(entry: $0)?.isAside } == [false, true])
    #expect(users.map(TranscriptUserMessage.isEditableUserEntry) == [true, false])
  }

  @Test func streamedAsideTextIsMarkedFromItsFirstDeltaAndKeepsTheMarkWhenRestLands() async {
    let prompt = OpenCodeTranscriptItem.userText(id: "msg_live_001", text: "/ask what now?", aside: true)
    let settled = OpenCodeTranscriptItem.assistantMarkdown(
      id: "msg_live_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "This, then that."), aside: true
    )
    var initial = SessionFeature.State(server: server, session: session, cachedItems: [prompt])
    initial.initialTranscriptIsFresh = true
    initial.transcriptWatermark = .init(serverID: server.persistenceID, sessionID: session.id, revertMessageID: nil, value: 1_000)
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { [session] _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in [prompt, settled] }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        OpenCodeTranscriptUpdates(messages: [.init(id: "msg_live_002", items: [settled])], watermark: 2_000, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.contentBatch(sessionID: session.id, events: [
      .textStarted(messageID: "msg_live_002", ordinal: 0, aside: true),
      .textDelta(messageID: "msg_live_002", ordinal: 0, delta: "This", aside: true),
      .textDelta(messageID: "msg_live_004", ordinal: 0, delta: "Main reply"),
    ]))
    #expect(store.state.items.map(\.id) == ["msg_live_001", "msg_live_002-text-0", "msg_live_004-text-0"])
    #expect(store.state.items.map(\.isAside) == [true, true, false])

    await store.send(.contentBatch(sessionID: session.id, events: [
      .textDelta(messageID: "msg_live_002", ordinal: 0, delta: ", then"),
    ]))
    #expect(store.state.items.first { $0.id == "msg_live_002-text-0" }?.isAside == true)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items.first { $0.id == "msg_live_002-text-0" }?.isAside == true)
    #expect(store.state.items.first { $0.id == "msg_live_004-text-0" }?.isAside != true)
    await store.skipInFlightEffects()
  }
}

@MainActor
struct CachedOpenUpdatesTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let session = OpenCodeSession(id: "ses_cached", title: "Cached", projectID: "p", directory: "/project", updatedAt: .distantPast)
  private let first = OpenCodeTranscriptItem.userText(id: "msg_001", text: "Start")
  private let reply = OpenCodeTranscriptItem.assistantMarkdown(id: "msg_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Old"))
  private let second = OpenCodeTranscriptItem.userText(id: "msg_003", text: "More")

  private func markdown(_ id: String, _ text: String, aside: Bool = false) -> OpenCodeTranscriptItem {
    .assistantMarkdown(id: id, blocks: OpenCodeMarkdownBlock.blocks(from: text), aside: aside ? true : nil)
  }

  private func opening(_ items: [OpenCodeTranscriptItem]? = nil, watermark: Int64? = 1_000) -> SessionFeature.State {
    var state = SessionFeature.State(server: server, session: session, cachedItems: items ?? [first, reply, second])
    state.noteMissedEvents()
    state.noteTranscriptWatermark(watermark)
    return state
  }

  @Test func openingACachedCopyReadsOnlyWhatChangedSinceItsWatermark() async {
    let edited = markdown("msg_002-text-0", "Edited")
    let asked = OpenCodeTranscriptItem.userText(id: "msg_004", text: "/ask why?", aside: true)
    let answer = markdown("msg_005-text-0", "Because.", aside: true)
    let since = LockIsolated<[Int64]>([])
    let pages = LockIsolated(0)
    let contextReads = LockIsolated(0)
    let usage = OpenCodeContextUsage(tokens: 1_200, model: OpenCodeModelRef(id: "m", providerID: "p"))
    let store = TestStore(initialState: opening()) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { [session] _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return []
      }
      $0.openCodeClient.contextUsage = { _, _ in
        contextReads.withValue { $0 += 1 }
        return .measured(usage)
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        since.withValue { $0.append(watermark) }
        return OpenCodeTranscriptUpdates(messages: [
          .init(id: "msg_002", items: [edited]),
          .init(id: "msg_004", items: [asked]),
          .init(id: "msg_005", items: [answer]),
        ], watermark: 3_000, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    #expect(store.state.missedEvents != nil)

    await store.send(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == [first, edited, second, asked, answer])
    #expect(store.state.items.map(\.isAside) == [false, false, false, true, true])
    #expect(store.state.initialTranscriptIsFresh)
    #expect(store.state.missedEvents == nil)
    #expect(store.state.transcriptWatermark?.value == 3_000)
    #expect(store.state.contextUsage == usage)
    #expect(since.value == [1_000])
    #expect(pages.value == 0)
    #expect(contextReads.value == 1)
    await store.skipInFlightEffects()
  }

  @Test(arguments: ["hasMore", "oldServer", "regression"])
  func anOpenWhoseChangesCantBeReadAloneReadsThePageInTheSameRequest(condition: String) async {
    let page = [first, markdown("msg_002-text-0", "Edited"), second]
    let updates = LockIsolated(0)
    let pages = LockIsolated(0)
    let store = TestStore(initialState: opening()) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { [session] _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return page
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        updates.withValue { $0 += 1 }
        if condition == "regression" { return OpenCodeTranscriptUpdates(messages: [], watermark: 900, hasMore: false) }
        return condition == "hasMore"
          ? OpenCodeTranscriptUpdates(messages: [.init(id: "msg_002", items: [page[1]])], watermark: 2_000, hasMore: true)
          : nil
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(updates.value == 1)
    #expect(pages.value == 1)
    #expect(store.state.items == page)
    #expect(store.state.initialTranscriptIsFresh)
    await store.finish()
  }

  @Test(arguments: ["noWatermark", "revert", "runningCompaction", "empty"])
  func anOpenWithoutATrustworthyCopyReadsThePage(condition: String) async {
    var initial: SessionFeature.State
    switch condition {
    case "noWatermark":
      initial = opening(watermark: nil)
    case "revert":
      initial = opening()
      initial.session?.revertMessageID = "msg_002"
    case "runningCompaction":
      initial = opening([first, reply, .compaction(id: "msg_003", info: OpenCodeCompaction(status: .running))])
    default:
      initial = opening([])
    }
    let updates = LockIsolated(0)
    let pages = LockIsolated(0)
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { [session] _, _ in session }
      $0.openCodeClient.transcript = { [first, reply, second] _, _, _ in
        pages.withValue { $0 += 1 }
        return [first, reply, second]
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        updates.withValue { $0 += 1 }
        return OpenCodeTranscriptUpdates(messages: [], watermark: watermark, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(updates.value == 0)
    #expect(pages.value == 1)
    await store.skipInFlightEffects()
  }

  @Test(arguments: ["compaction", "unplaceable", "unreportedAfterGap"])
  func anOpenWhoseChangesCantBeMergedReadsThePageNext(condition: String) async {
    let streaming = OpenCodeTranscriptItem.assistantMarkdown(
      id: "msg_004-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Half"), inProgress: true
    )
    let cached: [OpenCodeTranscriptItem] = switch condition {
    case "unplaceable": [first, second]
    case "unreportedAfterGap": [first, reply, streaming]
    default: [first, reply, second]
    }
    let reported: OpenCodeTranscriptUpdates = switch condition {
    case "compaction":
      OpenCodeTranscriptUpdates(messages: [.init(id: "msg_004", items: [.compaction(id: "msg_004")])], watermark: 2_000, hasMore: false)
    case "unplaceable":
      OpenCodeTranscriptUpdates(messages: [.init(id: "msg_002", items: [reply])], watermark: 2_000, hasMore: false)
    default:
      OpenCodeTranscriptUpdates(messages: [.init(id: "msg_005", items: [markdown("msg_005-text-0", "Next")])], watermark: 2_000, hasMore: false)
    }
    let page = [first, reply, second]
    let pages = LockIsolated(0)
    let store = TestStore(initialState: opening(cached)) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { [session] _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return page
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in reported }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == cached)
    #expect(store.state.transcriptWatermark == nil)
    #expect(!store.state.initialTranscriptIsFresh)
    await store.receive(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(pages.value == 1)
    #expect(store.state.items.map(\.id) == page.map(\.id))
    #expect(store.state.initialTranscriptIsFresh)
    await store.skipInFlightEffects()
  }

  @Test func mergingIntoACachedCopyReplacesInsertsAndAppendsByMessage() {
    let edited = markdown("msg_002-text-0", "Edited")
    let between = OpenCodeTranscriptItem.userText(id: "msg_0025", text: "Between")
    let next = markdown("msg_004-text-0", "Next", aside: true)
    let notice = OpenCodeTranscriptItem.info(id: "info-1", text: "Note")
    let merged = SessionFeature.mergingTranscriptUpdates(
      OpenCodeTranscriptUpdates(messages: [
        .init(id: "msg_000", items: [.userText(id: "msg_000", text: "Older than the copy")]),
        .init(id: "msg_002", items: [edited]),
        .init(id: "msg_0025", items: [between]),
        .init(id: "msg_003", items: [second]),
        .init(id: "msg_004", items: [next]),
      ], watermark: 2_000, hasMore: false),
      into: [first, reply, second, notice]
    )
    #expect(merged == [first, edited, between, second, next, notice])
    #expect(merged?.last(where: { $0.id == "msg_004-text-0" })?.isAside == true)

    let more = OpenCodeTranscriptUpdates(messages: [.init(id: "msg_004", items: [next])], watermark: 2_000, hasMore: true)
    #expect(SessionFeature.mergingTranscriptUpdates(more, into: [first]) == nil)
    let compacted = OpenCodeTranscriptUpdates(messages: [.init(id: "msg_004", items: [.compaction(id: "msg_004")])], watermark: 2_000, hasMore: false)
    #expect(SessionFeature.mergingTranscriptUpdates(compacted, into: [first]) == nil)
    let running = [first, OpenCodeTranscriptItem.compaction(id: "msg_002", info: OpenCodeCompaction(status: .running))]
    #expect(SessionFeature.mergingTranscriptUpdates(
      OpenCodeTranscriptUpdates(messages: [], watermark: 2_000, hasMore: false), into: running
    ) == nil)
  }
}

@MainActor
struct CachedTranscriptWatermarkTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let first = OpenCodeTranscriptItem.userText(id: "msg_001", text: "Start")
  private let reply = OpenCodeTranscriptItem.assistantMarkdown(id: "msg_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Old"))

  private func session(_ id: String, updated: TimeInterval) -> OpenCodeSession {
    OpenCodeSession(
      id: id, title: id, projectID: "p", directory: "/project",
      updatedAt: Date(timeIntervalSince1970: updated), idleMilliseconds: 1_000, viewedMilliseconds: 1_000
    )
  }

  private func home(watermark: Int64?, stale: Bool = true) -> HomeFeature.State {
    let open = session("open", updated: 30), other = session("other", updated: 20)
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [open, other], activeSessionIDs: []))
    state.connectionStatus = .connected
    state.sessionDetail = state.makeDetail(for: open, cachedItems: [.userText(id: "msg_m1", text: "Open")])
    state.publishTranscript(sessionID: "other", items: [first, reply], watermark: watermark)
    if stale { state.dirtyCachedTranscriptIDs = ["other"] }
    return state
  }

  @Test func theDrawerBringsAStaleCopyUpToDateFromItsWatermark() async {
    let edited = OpenCodeTranscriptItem.assistantMarkdown(id: "msg_002-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Edited"))
    let next = OpenCodeTranscriptItem.userText(id: "msg_003", text: "/ask more", aside: true)
    let since = LockIsolated<[Int64]>([])
    let pages = LockIsolated(0)
    let store = TestStore(initialState: home(watermark: 1_000)) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return []
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        since.withValue { $0.append(watermark) }
        return OpenCodeTranscriptUpdates(messages: [
          .init(id: "msg_002", items: [edited]),
          .init(id: "msg_003", items: [next]),
        ], watermark: 2_000, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.drawerRowPressed("other"))
    await store.receive(\.cachedTranscriptRefreshed, timeout: .seconds(1))
    #expect(store.state.transcriptCache["other"] == [first, edited, next])
    #expect(store.state.transcriptWatermarks["other"] == 2_000)
    #expect(store.state.dirtyCachedTranscriptIDs.isEmpty)
    #expect(since.value == [1_000])
    #expect(pages.value == 0)
    await store.skipInFlightEffects()
  }

  @Test(arguments: ["hasMore", "oldServer", "noWatermark"])
  func theDrawerReadsThePageWhenItCantMergeTheChanges(condition: String) async {
    let page = [first, reply, OpenCodeTranscriptItem.userText(id: "msg_003", text: "More")]
    let updates = LockIsolated(0)
    let pages = LockIsolated(0)
    let store = TestStore(initialState: home(watermark: condition == "noWatermark" ? nil : 1_000)) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return page
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        updates.withValue { $0 += 1 }
        return condition == "hasMore"
          ? OpenCodeTranscriptUpdates(messages: [.init(id: "msg_003", items: [page[2]])], watermark: 2_000, hasMore: true)
          : nil
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.drawerRowPressed("other"))
    await store.receive(\.cachedTranscriptRefreshed, timeout: .seconds(1))
    #expect(store.state.transcriptCache["other"] == page)
    #expect(store.state.transcriptWatermarks["other"] == nil)
    #expect(updates.value == (condition == "noWatermark" ? 0 : 1))
    #expect(pages.value == 1)
    await store.skipInFlightEffects()
  }

  @Test func openingACachedCopyCarriesItsWatermarkOnlyWhenTheRowsMatch() {
    var state = home(watermark: 1_000, stale: false)
    let other = state.sessions.first { $0.id == "other" }!
    #expect(state.makeDetail(for: other, cachedItems: [first, reply]).transcriptWatermark?.value == 1_000)
    #expect(state.makeDetail(for: other, cachedItems: [first]).transcriptWatermark == nil)
    state.publishTranscript(sessionID: "other", items: [first, reply])
    #expect(state.makeDetail(for: other, cachedItems: [first, reply]).transcriptWatermark == nil)
  }

  @Test func theWatermarkIsSavedWithTheCopyAndComesBackOnLaunch() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sessions = [session("open", updated: now.timeIntervalSince1970), session("other", updated: now.timeIntervalSince1970)]
    let snapshot = CachedTranscriptSnapshots(entries: [
      .init(serverID: server.persistenceID, sessionID: "other", updatedAt: now, items: [first, reply], watermark: 1_234),
      .init(serverID: server.persistenceID, sessionID: "open", updatedAt: now, items: [first]),
    ])
    let storage = ProtectedFileStorage.inMemory()
    storage.set(try #require(snapshot.encodedForPersistence()))
    let persistence = TranscriptCachePersistence.make(storage: storage)
    let reloaded = try #require(persistence.load())
    #expect(reloaded.entries.first { $0.sessionID == "other" }?.watermark == 1_234)
    #expect(reloaded.entries.first { $0.sessionID == "open" }?.watermark == nil)
    withDependencies {
      $0.transcriptCachePersistence = persistence
      $0.homeSnapshotDate = .constant(now)
    } operation: {
      var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: sessions, activeSessionIDs: []))
      state.restoreTranscriptCache()
      #expect(state.transcriptWatermarks["other"] == 1_234)
      #expect(state.cachedTranscriptWatermark(for: sessions[1], items: [first, reply]) == 1_234)
      state.publishTranscript(sessionID: "other", items: [first, reply], watermark: 5_678)
      state.persistTranscriptCache(including: "other")
      #expect(state.cachedTranscriptSnapshots.entries.first { $0.sessionID == "other" }?.watermark == 5_678)
    }
  }

  @Test(arguments: ["append", "racedEcho", "earlierQueued"])
  func streamConnectingMidResumeOnlyAdvancesPastPlacedUpdates(condition: String) async {
    let target = session("ses_resume", updated: 30)
    let added = OpenCodeTranscriptItem.userText(id: condition == "earlierQueued" ? "msg_000" : "msg_003", text: "New")
    let echo = OpenCodeTranscriptItem.userText(id: "msg_004", text: "Later")
    let page = [first, reply, added] + (condition == "racedEcho" ? [echo] : [])
    let gate = AsyncStream<Void>.makeStream()
    let since = LockIsolated<[Int64]>([])
    let pages = LockIsolated(0)
    var initial = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    initial.initialTranscriptIsFresh = true
    initial.hasRenderedFirstContentFrame = true
    initial.isVisible = true
    initial.streamIsHealthy = true
    initial.noteMissedEvents()
    initial.noteTranscriptWatermark(1_000)
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.serverLink.streamIsOpen = { _ in false }
      $0.serverLink.streamSilence = { _ in nil }
      $0.openCodeClient.getSession = { _, _ in target }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.transcript = { _, _, _ in
        pages.withValue { $0 += 1 }
        return page
      }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        let call = since.withValue { $0.append(watermark); return $0.count }
        if call == 1 {
          for await _ in gate.stream { break }
          return OpenCodeTranscriptUpdates(messages: [.init(id: added.id, items: [added])], watermark: 2_000, hasMore: false)
        }
        return OpenCodeTranscriptUpdates(messages: [], watermark: 2_500, hasMore: false)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.resume))
    await store.send(.eventStreamConnected(server))
    #expect(store.state.missedEvents?.refreshID == 1)
    if condition == "racedEcho" {
      await store.send(.inputEnqueued(.init(id: echo.id, text: "Later", delivery: .steer)))
      #expect(store.state.echoedPromptIDs.contains(echo.id))
    }
    let before = store.state.items
    gate.continuation.yield()
    gate.continuation.finish()
    await store.receive(\.refreshResponse)
    #expect(store.state.missedEvents != nil)
    if condition == "append" {
      #expect(store.state.items == page)
      #expect(store.state.transcriptWatermark?.value == 2_000)
      await store.receive(.refreshRequested(.reconnect))
      await store.receive(\.refreshResponse)
      #expect(store.state.transcriptWatermark?.value == 2_500)
      #expect(since.value == [1_000, 2_000])
      #expect(pages.value == 0)
    } else {
      #expect(store.state.items == before)
      #expect(store.state.transcriptWatermark == nil)
      await store.receive(.refreshRequested(.invalidation))
      await store.receive(\.refreshResponse)
      #expect(since.value == [1_000])
      #expect(pages.value == 1)
    }
    #expect(store.state.missedEvents == nil)
    #expect(store.state.items == page)
    await store.finish()
  }

  @Test func optimisticViewedTimeDoesNotSuppressAReceiptButAnAcknowledgementDoes() async {
    let target = session("ses_receipt", updated: 30)
    var initial = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    initial.isVisible = true
    initial.initialTranscriptIsFresh = true
    initial.hasRenderedFirstContentFrame = true
    let receipts = LockIsolated<[Int64]>([])
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.openCodeClient.getSession = { _, _ in
        var unread = target
        unread.viewedMilliseconds = 500
        return unread
      }
      $0.openCodeClient.transcript = { _, _, _ in [first, reply] }
      $0.openCodeClient.viewSession = { _, _, idle in receipts.withValue { $0.append(idle) } }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    await store.receive(.viewAcknowledged(sessionID: target.id, idle: 1_000))
    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    await store.finish()
    #expect(receipts.value == [1_000])
    #expect(store.state.session?.viewedMilliseconds == 1_000)
  }

  @Test func runningCompactionSkipsUpdatesWatermarkForInvalidation() {
    let target = session("ses_compact", updated: 30)
    let running = OpenCodeTranscriptItem.compaction(id: "msg_003", info: OpenCodeCompaction(status: .running))
    var state = SessionFeature.State(server: server, session: target, cachedItems: [first, reply, running])
    state.initialTranscriptIsFresh = true
    state.noteTranscriptWatermark(1_000)
    #expect(state.updatesWatermark(for: .invalidation) == nil)
    #expect(state.updatesWatermark(for: .settlement(messageID: "msg_002")) == nil)
  }

  @Test func switchSnapshotRestoresOnlyAMatchingExhaustedEdgeAndNeverAStaleCursor() {
    let target = session("ses_switch", updated: 30)
    var exhausted = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    exhausted.earlierHistory = .exhausted
    let exhaustedSnapshot = SessionFeature.SwitchSnapshot(exhausted)!

    var reopenedSame = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    exhaustedSnapshot.restore(into: &reopenedSame)
    #expect(reopenedSame.earlierHistory == .exhausted)

    var reopenedTruncated = SessionFeature.State(server: server, session: target, cachedItems: [reply])
    exhaustedSnapshot.restore(into: &reopenedTruncated)
    #expect(reopenedTruncated.earlierHistory == .unknownEdge)

    var paging = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    paging.earlierHistory = .paging(cursor: "cur_1")
    paging.earlierHistoryInsertionID = first.id
    let pagingSnapshot = SessionFeature.SwitchSnapshot(paging)!

    var reopenedPaging = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    pagingSnapshot.restore(into: &reopenedPaging)
    reopenedPaging.refresh = .init(id: 1, reason: .open)
    #expect(reopenedPaging.earlierHistory == .unknownEdge)
    #expect(reopenedPaging.earlierHistoryInsertionID == nil)
    #expect(!reopenedPaging.hasEarlierItems)
  }

  @Test func restartingStreamSkipsPreConnectFamilyWalk() async {
    let target = session("ses_family", updated: 30)
    let families = LockIsolated(0)
    var state = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    state.streamIsHealthy = true
    state.initialTranscriptIsFresh = true
    state.hasRenderedFirstContentFrame = true
    state.noteTranscriptWatermark(1_000)
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 150)
      $0.serverLink.streamIsOpen = { _ in false }
      $0.serverLink.streamSilence = { _ in nil }
      $0.openCodeClient.getSession = { _, _ in target }
      $0.openCodeClient.transcriptUpdates = { _, _, watermark, _ in
        OpenCodeTranscriptUpdates(messages: [], watermark: watermark, hasMore: false)
      }
      $0.openCodeClient.sessionFamily = { _, root in
        families.withValue { $0 += 1 }
        return .init(sessions: [root], activeSessionIDs: [])
      }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.resume))
    await store.receive(\.refreshResponse)
    #expect(families.value == 0)
    await store.finish()
  }

  @Test func unrelatedActivityDoesNotRepeatTheVisitsFamilyWalkOnFirstFrame() async {
    let target = session("ses_family", updated: 30)
    let families = LockIsolated(0)
    var initial = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    initial.initialTranscriptIsFresh = true
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 150)
      $0.dictation.prepare = {}
      $0.openCodeClient.sessionFamily = { _, root in
        families.withValue { $0 += 1 }
        return .init(sessions: [root], activeSessionIDs: ["unrelated"])
      }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.task)
    await store.receive(\.familyResponse)
    #expect(store.state.activeFamilySessionIDs == ["unrelated"])
    await store.send(.firstContentFrameRendered)
    await store.send(.requestsConnectionChanged(false))
    await store.finish()
    #expect(families.value == 1)
  }

  @Test(arguments: [true, false])
  func liveStreamReusesAFamilySnapshotOnlyWhenEveryActiveSessionIsListed(unlisted: Bool) async {
    let target = session("ses_family", updated: 30)
    let child = OpenCodeSession(
      id: "ses_child", title: "Child", projectID: "p", directory: "/project",
      updatedAt: .distantPast, parentID: target.id
    )
    let families = LockIsolated(0)
    let requests = LockIsolated<[[String]]>([])
    var warm = SessionFeature.State(server: server, session: target, cachedItems: [first, reply])
    warm.streamIsHealthy = true
    warm.initialTranscriptIsFresh = true
    warm.familyReadAt = Date(timeIntervalSince1970: 100)
    if !unlisted { warm.familySessions.append(child) }
    warm.activeFamilySessionIDs = [child.id]
    let warmStore = TestStore(initialState: warm) { SessionFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 150)
      $0.serverLink.streamIsOpen = { _ in true }
      $0.serverLink.streamSilence = { _ in .seconds(1) }
      $0.dictation.prepare = {}
      $0.openCodeClient.sessionFamily = { _, root in
        families.withValue { $0 += 1 }
        return .init(sessions: [root, child], activeSessionIDs: [child.id])
      }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, ids, _ in
        requests.withValue { $0.append(ids) }
        return .init(permissions: [], forms: [])
      }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    warmStore.exhaustivity = .off(showSkippedAssertions: false)
    await warmStore.send(.firstContentFrameRendered)
    await warmStore.receive(\.pendingRequestsResponse)
    #expect(families.value == (unlisted ? 1 : 0))
    #expect(requests.value == [[target.id, child.id]])
    await warmStore.send(.requestsConnectionChanged(false))
    await warmStore.finish()
  }
}
