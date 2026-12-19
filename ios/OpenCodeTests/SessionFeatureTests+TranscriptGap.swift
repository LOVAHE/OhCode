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
}
