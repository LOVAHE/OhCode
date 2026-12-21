import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
extension SessionFeatureTests {
  private var gapA: OpenCodeTranscriptItem { .userText(id: "msg_a", text: "A") }
  private var gapAReply: OpenCodeTranscriptItem {
    .assistantMarkdown(id: "msg_a_reply-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Used 3 tools"))
  }
  private var gapMiddle: [OpenCodeTranscriptItem] {
    ["b1", "b2", "b3"].flatMap { name -> [OpenCodeTranscriptItem] in
      [
        .userText(id: "msg_\(name)", text: name.uppercased()),
        .assistantMarkdown(id: "msg_\(name)_reply-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "After \(name)")),
      ]
    }
  }
  private var gapD: OpenCodeTranscriptItem { .userText(id: "msg_d", text: "D") }
  private var gapDTool: OpenCodeTranscriptItem {
    .tool(id: "msg_d_reply-tool-call_1", call: OpenCodeToolCall(
      callID: "call_1", messageID: "msg_d_reply", name: "read", status: .completed,
      input: .object([:]), output: ["Done"], error: nil, metadata: [:]
    ))
  }

  @Test func reopeningFromHomesCacheNotesTheGapTheOpenReadMustJoin() {
    let session = testSession(id: "ses_gap", title: "Gap")
    var home = HomeFeature.State(server: testServer, snapshot: .init(projects: [], sessions: [session], activeSessionIDs: []))
    let cached = home.makeDetail(for: session, cachedItems: [gapA, gapAReply])
    #expect(cached.missedEvents == SessionFeature.State.MissedEvents(itemID: gapAReply.id, messageID: "msg_a_reply", refreshID: 0))
    #expect(home.makeDetail(for: session).missedEvents == nil)
  }

  @Test func aSettlementWhileAStreamGapIsOpenReadsThePageAndRestoresTheMiddle() async {
    let session = testSession(id: "ses_gap", title: "Gap")
    let cached = [gapA, gapAReply]
    let server = cached + gapMiddle + [gapD, gapDTool]
    var state = makeState(session: session, cachedItems: cached, isRunning: true)
    state.streamIsHealthy = true
    state.nextRefreshID = 1
    state.refresh = .init(id: 1, reason: .resume)
    let pageReads = LockIsolated(0)
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.message = { _, _, _ in
        Issue.record("A settlement across a stream gap must read the page")
        return []
      }
      $0.openCodeClient.transcript = { _, _, _ in
        pageReads.withValue { $0 += 1 }
        return server
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.eventStreamConnected(testServer))
    #expect(store.state.missedEvents == SessionFeature.State.MissedEvents(itemID: gapAReply.id, messageID: "msg_a_reply", refreshID: 1))
    #expect(store.state.refresh?.id == 1, "The page read already out isn't started again")

    await store.send(.refreshResponse(
      sessionID: session.id, requestID: 1,
      .success(.init(observed: session, items: cached, scope: .page))
    ))
    #expect(store.state.missedEvents != nil, "A read sent before the stream connected can't vouch for what followed")

    await store.send(.contentBatch(sessionID: session.id, events: [
      .toolInputStarted(messageID: "msg_d_reply", toolID: "call_1", name: "read"),
      .toolSucceeded(messageID: "msg_d_reply", toolID: "call_1", output: ["Done"], metadata: [:]),
      .stepEnded(messageID: "msg_d_reply"),
    ]))
    #expect(store.state.items.map(\.id) == [gapA.id, gapAReply.id, gapDTool.id])
    #expect(store.state.cacheableItems == cached, "Home never caches rows across the gap")

    await store.receive(.refreshRequested(.settlement(messageID: "msg_d_reply")))
    await store.receive(\.refreshResponse)
    #expect(pageReads.value == 1)
    #expect(store.state.items.map(\.id) == server.map(\.id))
    #expect(store.state.missedEvents == nil)
    #expect(store.state.cacheableItems.map(\.id) == server.map(\.id))
    await store.skipInFlightEffects()
  }

  @Test func anOpenReadThatCannotReachTheCachedRowsReplacesThemAndHistoryRestoresTheMiddle() async {
    let session = testSession(id: "ses_gap", title: "Gap")
    let cached = [gapA, gapAReply]
    let skipped = Array(gapMiddle.prefix(4))
    let window = Array(gapMiddle.suffix(2)) + [gapD, gapDTool]
    var state = makeState(session: session, cachedItems: cached)
    state.noteMissedEvents()
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.message = { _, _, _ in
        Issue.record("Opening reads the page")
        return []
      }
      $0.openCodeClient.transcript = { _, _, _ in window }
      $0.openCodeClient.historyPage = { _, _, _ in .init(items: cached + skipped + window, next: nil) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == window, "The cached rows never sit straight above a window that skipped past them")
    #expect(store.state.missedEvents == nil)
    #expect(store.state.earlierHistory == .unknownEdge)

    await store.send(.showEarlierTapped)
    await store.receive(\.earlierHistoryResponse)
    #expect(store.state.items == cached + skipped + window)
    #expect(store.state.earlierHistory == .exhausted)
    await store.skipInFlightEffects()
  }

  @Test func aReturnReadThatBeatsTheStreamReplacesRowsItCannotReach() async {
    let session = testSession(id: "ses_gap", title: "Gap")
    let window = Array(gapMiddle.suffix(2)) + [gapD, gapDTool]
    var state = makeState(session: session, cachedItems: [gapA, gapAReply], hasRenderedFirstContentFrame: true)
    state.isSceneActive = false
    state.isBackgrounded = true
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in window }
      $0.openCodeClient.contextUsage = { _, _ in .empty }
      $0.openCodeClient.sessionFamily = { _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sceneActiveChanged(true))
    #expect(store.state.missedEvents == SessionFeature.State.MissedEvents(itemID: gapAReply.id, messageID: "msg_a_reply", refreshID: 0))
    await store.send(.visibilityChanged(true))
    await store.receive(.refreshRequested(.resume))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == window)
    #expect(store.state.missedEvents == nil)

    await store.send(.eventStreamConnected(testServer))
    await store.receive(.refreshRequested(.reconnect))
    await store.receive(\.refreshResponse)
    #expect(store.state.items == window)
    #expect(store.state.missedEvents == nil)
    await store.skipInFlightEffects()
  }

  @Test func aStaleUnfinishedRowPastTheBoundaryGoesWithTheRowsTheWindowCannotReach() async {
    let session = testSession(id: "ses_gap", title: "Gap")
    let stale = OpenCodeTranscriptItem.assistantMarkdown(
      id: "msg_a2-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Half a"), inProgress: true
    )
    let fresh = OpenCodeTranscriptItem.assistantMarkdown(
      id: "msg_e-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Now"), inProgress: true
    )
    let window = Array(gapMiddle.suffix(2)) + [gapD, gapDTool]
    var state = makeState(session: session, cachedItems: [gapA, gapAReply, stale, fresh], isRunning: true)
    state.noteMissedEvents()
    state.liveText = [stale.id: "Half a", fresh.id: "Now"]
    #expect(state.missedEvents?.itemID == gapAReply.id)
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ in window }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(store.state.items.map(\.id) == window.map(\.id) + [fresh.id])
    #expect(store.state.liveText[stale.id] == nil)
    #expect(store.state.liveText[fresh.id] == "Now")
    await store.skipInFlightEffects()
  }

  @Test func aStreamThatConnectsUnderAMessageReadStillReadsThePage() async {
    let session = testSession(id: "ses_gap", title: "Gap")
    var state = makeState(session: session, cachedItems: [gapA, gapAReply])
    state.nextRefreshID = 1
    state.refresh = .init(id: 1, reason: .settlement(messageID: "msg_a_reply"))
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.openCodeClient.runningShells = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.eventStreamConnected(testServer))
    await store.receive(.refreshRequested(.reconnect))
    #expect(store.state.refresh?.followup == .reconnect)
    #expect(store.state.missedEvents == SessionFeature.State.MissedEvents(itemID: gapAReply.id, messageID: "msg_a_reply", refreshID: 1))
    await store.skipInFlightEffects()
  }

  @Test func showEarlierAdvancesPastLargeToolGroupAndFetchesOlderPage() async {
    let session = testSession(id: "ses_tools_gap", title: "Tools")
    let prefix = (0..<10).map { OpenCodeTranscriptItem.userText(id: "msg_\($0)", text: "Message \($0)") }
    let tools = (0..<65).map {
      OpenCodeTranscriptItem.tool(id: "msg_tools-tool-\($0)", call: .test(callID: "c\($0)", name: "read"))
    }
    let tail = (75..<90).map { OpenCodeTranscriptItem.userText(id: "msg_\($0)", text: "Message \($0)") }
    let oldest = OpenCodeTranscriptItem.userText(id: "msg_prev", text: "Yesterday")
    let cursors = LockIsolated<[String?]>([])
    var state = makeState(session: session, cachedItems: prefix + tools + tail, hasRenderedFirstContentFrame: true)
    state.initialTranscriptIsFresh = true
    state.earlierHistory = .paging(cursor: "cur_0")
    state.earlierHistoryInsertionID = prefix[0].id
    #expect(state.windowStart == 10)
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, cursor in
        cursors.withValue { $0.append(cursor) }
        return .init(items: [oldest], next: nil)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.showEarlierTapped)
    await store.receive(\.earlierHistoryResponse)
    #expect(cursors.value == ["cur_0"])
    #expect(store.state.items.first == oldest)
    #expect(store.state.earlierHistory == .exhausted)
    await store.finish()
  }

  @Test func earlierHistoryDecodingErrorSurfacesRetryableErrorInsteadOfHangingSilently() async {
    let session = testSession(id: "ses_decode_err", title: "Decode")
    let items = (0..<30).map { OpenCodeTranscriptItem.userText(id: "msg_\($0)", text: "Message \($0)") }
    let decodeError = OpenCodeClientError(message: "The transcript does not match the current OpenCode V2 contract.")
    var state = makeState(session: session, cachedItems: items, hasRenderedFirstContentFrame: true)
    state.initialTranscriptIsFresh = true
    state.earlierHistory = .paging(cursor: "cur_0")
    state.earlierHistoryInsertionID = items[0].id
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, _ throws(OpenCodeClientError) in throw decodeError }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.showEarlierTapped)
    await store.receive(\.earlierHistoryResponse)
    #expect(store.state.earlierHistoryError == decodeError.message)
    #expect(!store.state.earlierHistoryRetriesOnReconnect)
    await store.finish()
  }

  @Test func wireDecodedSelectedTranscriptAfterFirstFrameStillMarksTranscriptFreshForOlderPaging() async {
    let session = testSession(id: "ses_cold_race", title: "Cold")
    let older = OpenCodeTranscriptItem.userText(id: "msg_0", text: "Yesterday")
    let window = [
      OpenCodeTranscriptItem.userText(id: "msg_1", text: "One"),
      OpenCodeTranscriptItem.userText(id: "msg_2", text: "Two"),
    ]
    let cursors = LockIsolated<[String?]>([])
    var state = makeState(session: session, cachedItems: window, initialTranscriptRequestIsExternal: true, hasRenderedFirstContentFrame: false)
    state.models = [OpenCodeModel(modelID: "m", providerID: "p", name: "Model")]
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.dictation.prepare = {}
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Offline")
      }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.historyPage = { _, _, cursor in
        cursors.withValue { $0.append(cursor) }
        return .init(items: [older], next: nil)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.firstContentFrameRendered)
    await store.receive(.refreshRequested(.open))
    await store.receive(\.refreshResponse)
    #expect(!store.state.initialTranscriptIsFresh)

    await store.send(.transcriptResponse(
      sessionID: session.id,
      .success(window),
      pageCursor: .init(next: "cur_1", watermark: 1_000)
    ))
    #expect(store.state.initialTranscriptIsFresh)
    #expect(store.state.earlierHistory == .paging(cursor: "cur_1"))
    #expect(store.state.hasEarlierItems)

    await store.send(.showEarlierTapped)
    await store.receive(\.earlierHistoryResponse)
    #expect(cursors.value == ["cur_1"])
    #expect(store.state.items.map(\.id) == ["msg_0", "msg_1", "msg_2"])
    await store.skipInFlightEffects()
  }

  @Test func completeServerWindowRemovesDeletedHistoryAndRetiresItsInFlightCursor() async {
    let session = testSession(id: "ses_cleared", title: "Cleared")
    var state = makeState(session: session, cachedItems: [gapA, gapAReply], hasRenderedFirstContentFrame: true)
    state.earlierHistory = .loading(cursor: "stale", reachedLoadedItems: true)
    state.earlierHistoryInsertionID = gapA.id
    let store = TestStore(initialState: state) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.transcriptResponse(sessionID: session.id, .success([]), pageCursor: .init(next: nil, watermark: 2_000)))
    await store.receive(.acceptedTranscriptUpdated(sessionID: session.id, items: []))
    #expect(store.state.earlierHistory == .exhausted)
    #expect(!store.state.hasEarlierItems)
    await store.send(.earlierHistoryResponse(
      sessionID: session.id, generation: 0, cursor: "stale", .success(.init(items: [gapD], next: nil))
    ))
    #expect(store.state.items.isEmpty)
    #expect(store.state.cacheableItems.isEmpty)
    await store.finish()
  }

  @Test func expandedWindowAfterDeleteDropsDeletedRowAndAdoptsPageCursor() async {
    let session = testSession(id: "ses_delete_cursor", title: "Delete")
    let m07 = OpenCodeTranscriptItem.userText(id: "msg_07", text: "Seven")
    let m08 = OpenCodeTranscriptItem.userText(id: "msg_08", text: "Eight")
    let m09 = OpenCodeTranscriptItem.userText(id: "msg_09", text: "Nine")
    let m10 = OpenCodeTranscriptItem.userText(id: "msg_10", text: "Ten")
    let m11Deleted = OpenCodeTranscriptItem.userText(id: "msg_11", text: "Deleted")
    let m12 = OpenCodeTranscriptItem.userText(id: "msg_12", text: "Twelve")
    let cursors = LockIsolated<[String?]>([])
    var state = makeState(session: session, cachedItems: [m10, m11Deleted, m12], hasRenderedFirstContentFrame: true)
    state.initialTranscriptIsFresh = true
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.historyPage = { _, _, cursor in
        cursors.withValue { $0.append(cursor) }
        return .init(items: [m07], next: nil)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.transcriptResponse(
      sessionID: session.id,
      .success([m08, m09, m10, m12]),
      pageCursor: .init(next: "cur_08", watermark: 2_000)
    ))
    #expect(store.state.items.map(\.id) == ["msg_08", "msg_09", "msg_10", "msg_12"])
    #expect(store.state.earlierHistory == .paging(cursor: "cur_08"))
    #expect(store.state.earlierHistoryInsertionID == "msg_08")

    await store.send(.showEarlierTapped)
    await store.receive(\.earlierHistoryResponse)
    #expect(cursors.value == ["cur_08"])
    #expect(store.state.items.map(\.id) == ["msg_07", "msg_08", "msg_09", "msg_10", "msg_12"])
    await store.finish()
  }

  @Test func offWindowCommittedRevertDropsStaleRowsAndKeepsPageCursor() async {
    let session = testSession(id: "ses_off_revert", title: "Revert")
    let stale = [
      OpenCodeTranscriptItem.userText(id: "msg_100", text: "Undone 1"),
      OpenCodeTranscriptItem.userText(id: "msg_101", text: "Undone 2"),
    ]
    let payload = Data(#"""
    {"data":[
      {"id":"msg_049","type":"user","text":"Kept 49"},
      {"id":"msg_020","type":"user","text":"Kept 20"}
    ],"cursor":{"next":"cur_020"},"watermark":2000}
    """#.utf8)
    var state = makeState(session: session, cachedItems: stale, hasRenderedFirstContentFrame: true)
    state.initialTranscriptIsFresh = true
    state.noteTranscriptWatermark(1_000)
    state.earlierHistory = .paging(cursor: "cur_100")
    state.earlierHistoryInsertionID = "msg_100"
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcript = { _, _, _ throws(OpenCodeClientError) in
        try OpenCodeClient.decodeTranscript(payload)
      }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        Issue.record("Committed revert must read a page")
        return nil
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.revertChanged(sessionID: session.id, messageID: nil, committed: true))
    await store.receive(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items.map(\.id) == ["msg_020", "msg_049"])
    #expect(store.state.earlierHistory == .paging(cursor: "cur_020"))
    #expect(store.state.earlierHistoryInsertionID == "msg_020")
    await store.finish()
  }

  @Test func interiorGapTriggersFillEarlierHistoryWhenVisibleWindowReachesInsertionBoundary() async {
    let session = testSession(id: "ses_interior_gap", title: "Interior")
    let all = (0..<180).map { OpenCodeTranscriptItem.userText(id: String(format: "msg_%03d", $0), text: "Message \($0)") }
    let gapped = Array(all[0..<50]) + Array(all[150..<180])
    let cursors = LockIsolated<[String?]>([])
    var state = makeState(session: session, cachedItems: gapped, hasRenderedFirstContentFrame: true)
    state.initialTranscriptIsFresh = true
    state.visibleLimit = 60
    state.earlierHistory = .unknownEdge
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, cursor in
        cursors.withValue { $0.append(cursor) }
        switch cursor {
        case nil: return .init(items: Array(all[100..<180]), next: "cur_100")
        case "cur_100": return .init(items: Array(all[20..<100]), next: "cur_020")
        default: return .init(items: Array(all[0..<20]), next: nil)
        }
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.showEarlierTapped)
    await store.receive(\.earlierHistoryResponse)
    await store.receive(.fillEarlierHistory)
    await store.receive(\.earlierHistoryResponse)
    #expect(cursors.value == [nil, "cur_100"])
    #expect(store.state.items == all)
    #expect(store.state.visibleItems.map(\.id) == Array(all[80..<180]).map(\.id))
    await store.finish()
  }

  @Test func updatingOldestMessagePreservesInsertionAnchorAndAnchoredSeqNewerMessage() async {
    let session = testSession(id: "ses_anchor_update", title: "Anchor")
    let textRow = OpenCodeTranscriptItem.assistantMarkdown(
      id: "msg_100-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Answer")
    )
    let toolRow = OpenCodeTranscriptItem.tool(
      id: "msg_100-tool-1",
      call: OpenCodeToolCall(
        callID: "1", messageID: "msg_100", name: "read", status: .completed,
        input: .null, output: [], error: nil, metadata: [:]
      )
    )
    let nextRow = OpenCodeTranscriptItem.userText(id: "msg_101", text: "Next")
    let queuedOlderID = OpenCodeTranscriptItem.userText(id: "msg_050", text: "/ask queued", aside: true)
    let older = OpenCodeTranscriptItem.userText(id: "msg_099", text: "Before")
    var state = makeState(session: session, cachedItems: [textRow, nextRow], hasRenderedFirstContentFrame: true)
    state.initialTranscriptIsFresh = true
    state.noteTranscriptWatermark(1_000)
    state.earlierHistory = .paging(cursor: "cur_100")
    state.earlierHistoryInsertionID = textRow.id
    let store = TestStore(initialState: state) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.transcriptUpdates = { _, _, _, _ in
        OpenCodeTranscriptUpdates(messages: [
          .init(id: "msg_100", items: [toolRow, textRow]),
          .init(id: "msg_050", items: [queuedOlderID]),
        ], watermark: 2_000, hasMore: false)
      }
      $0.openCodeClient.historyPage = { _, _, cursor in
        #expect(cursor == "cur_100")
        return .init(items: [older], next: nil)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.refreshRequested(.invalidation))
    await store.receive(\.refreshResponse)
    #expect(store.state.items.map(\.id) == ["msg_100-tool-1", "msg_100-text-0", "msg_101", "msg_050"])
    #expect(store.state.earlierHistoryInsertionID == "msg_100-tool-1")

    await store.send(.showEarlierTapped)
    await store.receive(\.earlierHistoryResponse)
    #expect(store.state.items.map(\.id) == ["msg_099", "msg_100-tool-1", "msg_100-text-0", "msg_101", "msg_050"])
    await store.finish()
  }
}
