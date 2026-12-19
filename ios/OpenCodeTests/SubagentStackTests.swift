import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

/// Opening a subagent pushes it over its parent; going back pops it.
@MainActor
struct SubagentStackTests {
  private let server = OpenCodeServer(url: "https://stack.example", username: "", password: "")

  private func session(_ id: String, parent: String? = nil) -> OpenCodeSession {
    .init(id: id, title: id, projectID: "project", directory: "/project", updatedAt: Date(timeIntervalSince1970: 10), parentID: parent)
  }

  private var root: OpenCodeSession { session("root") }
  private var child: OpenCodeSession { session("child", parent: "root") }
  private var grandchild: OpenCodeSession { session("grandchild", parent: "child") }

  private func home(listingChild: Bool = false) -> HomeFeature.State {
    let listed = [root, session("other")] + (listingChild ? [child] : [])
    var home = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: listed, activeSessionIDs: []))
    home.transcriptCache = [root.id: [.userText(id: "root-message", text: "Inspect the build")], "other": []]
    home.sessionDetail = home.makeDetail(for: root, cachedItems: home.transcriptCache[root.id])
    home.sessionDetail?.familySessions = [root, child, grandchild]
    home.sessionDetail?.familyReadAt = Date(timeIntervalSince1970: 50)
    home.sessionDetail?.familyTranscriptCache[child.id] = [.userText(id: "child-message", text: "Explore the repo")]
    home.sessionDetail?.draft = "A draft for the parent"
    home.sessionDetail?.hasLoadedPendingRequests = true
    home.sessionDetail?.permissionRequests = [
      .init(id: "root-permission", sessionID: root.id, action: "read", resources: ["/project/a"]),
      .init(id: "grandchild-permission", sessionID: grandchild.id, action: "shell", resources: ["ls"]),
    ]
    return home
  }

  private func store(_ state: HomeFeature.State) -> TestStoreOf<HomeFeature> {
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.uuid = .incrementing
      $0.openCodeClient.getSession = { _, id in await self.session(id) }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: [], defaultModel: nil) }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.runningShells = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
  }

  /// Taps a subagent's card on the screen on top and lets Home push it.
  private func open(_ id: String, in store: TestStoreOf<HomeFeature>) async {
    if let top = store.state.subagentStack.last?.id {
      await store.send(.subagentStack(.element(id: top, action: .subagentTapped(id))))
      await store.receive(\.subagentStack)
    } else {
      await store.send(.sessionDetail(.presented(.subagentTapped(id))))
      await store.receive(\.sessionDetail.presented.delegate)
    }
  }

  @Test func openingASubagentPushesItOverTheUntouchedParent() async throws {
    let store = store(home())
    let parentID = try #require(store.state.sessionDetail?.navigationID)
    await store.send(.sessionDetail(.presented(.subagentTapped("child"))))
    await store.receive(\.sessionDetail.presented.delegate.openSubagent)

    #expect(store.state.subagentStack.count == 1)
    let pushed = try #require(store.state.subagentStack.last)
    #expect(pushed.session?.id == "child")
    #expect(pushed.navigationID != parentID, "a screen of its own")
    #expect(pushed.items.map(\.id) == ["child-message"], "its first frame comes from what the parent cached")
    #expect(pushed.familySessions.map(\.id) == ["child", "grandchild"], "its own subagents, known already")
    #expect(pushed.permissionRequests.map(\.id) == ["grandchild-permission"], "its family's requests only")
    // The parent is exactly as it was, live underneath.
    #expect(store.state.sessionDetail?.navigationID == parentID)
    #expect(store.state.sessionDetail?.session?.id == "root")
    #expect(store.state.sessionDetail?.draft == "A draft for the parent")
    #expect(store.state.sessionDetail?.items.map(\.id) == ["root-message"])
    #expect(store.state.topDetail?.session?.id == "child")
    // The drawer and its notices still follow the root.
    #expect(store.state.openSessionIDs == ["root"])
    await store.skipInFlightEffects()
  }

  /// A request in the child's family docks from the push; going back parks
  /// the message waiting beside it, never the bar's answer.
  @Test func goingBackWhileAnsweringParksTheMessageNotTheAnswer() async throws {
    var state = home()
    state.sharedDrafts[SharedDraftTarget(sessionID: "child")] = SharedComposerDraft(text: "Half a reply")
    let store = store(state)
    await open("child", in: store)
    let childID = try #require(store.state.subagentStack.last?.id)
    #expect(store.state.subagentStack.last?.isAnsweringRequest == true, "the grandchild's request docks at once")
    #expect(store.state.subagentStack.last?.parkedComposer?.text == "Half a reply")
    await store.send(\.subagentStack[id: childID].binding.draft, "Only in the workspace")
    await store.send(.subagentsPopped(toDepth: 0))
    #expect(store.state.sharedDrafts[SharedDraftTarget(sessionID: "child")]?.text == "Half a reply")
    await store.skipInFlightEffects()
  }

  @Test func goingBackPopsInstantlyAndKeepsTheChildsWorkForNextTime() async throws {
    // No request in the child's family, so its composer is a message.
    var state = home()
    state.sessionDetail?.permissionRequests.removeAll { $0.sessionID == "grandchild" }
    let store = store(state)
    await open("child", in: store)
    let childID = try #require(store.state.subagentStack.last?.id)
    await store.send(\.subagentStack[id: childID].binding.draft, "Half a reply")
    await store.send(.subagentsPopped(toDepth: 0))

    #expect(store.state.subagentStack.isEmpty)
    #expect(store.state.sessionDetail?.draft == "A draft for the parent")
    #expect(store.state.sessionDetail?.items.map(\.id) == ["root-message"], "nothing reloads")
    #expect(store.state.sharedDrafts[SharedDraftTarget(sessionID: "child")]?.text == "Half a reply")
    // Pushed again: the parked draft comes back.
    await open("child", in: store)
    #expect(store.state.subagentStack.last?.draft == "Half a reply")
    await store.skipInFlightEffects()
  }

  @Test func nestedSubagentsPushFurtherAndPopOneAtATime() async throws {
    let store = store(home())
    await open("child", in: store)
    let childID = try #require(store.state.subagentStack.last?.id)
    await open("grandchild", in: store)
    #expect(store.state.subagentStack.map { $0.session?.id } == ["child", "grandchild"])
    #expect(store.state.subagentStack.last?.permissionRequests.map(\.id) == ["grandchild-permission"])
    // Only the top screen announces a request's arrival with a haptic.
    #expect(store.state.sessionDetail?.isCovered == true)
    #expect(store.state.subagentStack.map(\.isCovered) == [true, false])

    await store.send(.subagentsPopped(toDepth: 1))
    #expect(store.state.subagentStack.map { $0.session?.id } == ["child"])
    #expect(store.state.subagentStack.last?.id == childID, "the parent subagent is the same live screen")
    #expect(store.state.subagentStack.map(\.isCovered) == [false])
    await store.send(.subagentsPopped(toDepth: 0))
    #expect(store.state.subagentStack.isEmpty)
    #expect(store.state.sessionDetail?.isCovered == false)
    await store.skipInFlightEffects()
  }

  @Test func switchingSessionsFromTheDrawerResetsTheStack() async throws {
    let store = store(home())
    await open("child", in: store)
    await store.send(.sessionTapped("other"))
    #expect(store.state.subagentStack.isEmpty)
    #expect(store.state.sessionDetail?.session?.id == "other")

    // The row for the session on screen goes back to it, keeping it.
    await store.send(.sessionTapped("root"))
    await open("child", in: store)
    let rootID = store.state.sessionDetail?.navigationID
    await store.send(.sessionTapped("root"))
    #expect(store.state.subagentStack.isEmpty)
    #expect(store.state.sessionDetail?.navigationID == rootID)
    await store.skipInFlightEffects()
  }

  @Test func aLinkToASubagentLandsWithItsParentUnderneath() async throws {
    var state = home(listingChild: true)
    state.sessionDetail = state.makeDetail(for: session("other"), cachedItems: [])
    let store = store(state)
    await store.send(.sessionTapped("child"))
    await store.receive(\.sessionTapped)
    #expect(store.state.sessionDetail?.session?.id == "root")
    #expect(store.state.subagentStack.map { $0.session?.id } == ["child"])
    #expect(store.state.lastViewedSessionIDs[server.persistenceID] == "root")
    await store.skipInFlightEffects()
  }

  @Test func rePushingASubagentAfterApplyingOrChangingItsModelDoesNotRestoreStaleFamilyPendingModel() async throws {
    let staleModel = OpenCodeModel(modelID: "gpt-5.4", providerID: "openai", name: "GPT-5.4")
    let newerModel = OpenCodeModel(modelID: "claude-opus-4", providerID: "anthropic", name: "Claude Opus 4")
    var state = home(listingChild: true)
    state.sessionDetail?.familyPendingModels[child.id] = staleModel.ref

    let store = store(state)
    await open("child", in: store)
    let firstChildID = try #require(store.state.subagentStack.last?.id)
    #expect(store.state.subagentStack.last?.pendingModel == staleModel.ref)

    // Changing the model on the pushed subagent and applying it forwards to
    // noteModel and sessionDetail, updating sessions.
    await store.send(.subagentStack(.element(id: firstChildID, action: .modelPicked(newerModel))))
    await store.send(.subagentStack(.element(id: firstChildID, action: .modelApplied(sessionID: "child", newerModel.ref))))
    #expect(store.state.subagentStack.last?.pendingModel == nil)
    #expect(store.state.subagentStack.last?.currentModel == newerModel.ref)
    #expect(store.state.sessions.first(where: { $0.id == "child" })?.model == newerModel.ref)
    #expect(store.state.sessionDetail?.familyPendingModels[child.id] == staleModel.ref)

    // Popping and re-pushing the subagent uses its snapshot (currentModel == newerModel.ref,
    // pendingModel == nil) instead of restoring parent.familyPendingModels[child.id].
    await store.send(.subagentsPopped(toDepth: 0))
    await open("child", in: store)
    #expect(store.state.subagentStack.last?.currentModel == newerModel.ref)
    #expect(store.state.subagentStack.last?.pendingModel == nil)
    await store.skipInFlightEffects()
  }

  @Test func aPushedSubagentThatGoesAwayReturnsToItsParent() async throws {
    let store = store(home())
    await open("child", in: store)
    await store.send(.serverEvent(.sessionDeleted(sessionID: "child")))
    #expect(store.state.subagentStack.isEmpty)
    #expect(store.state.sessionDetail?.session?.id == "root")
    #expect(store.state.sessionSnapshots["child"] == nil, "popping a deleted subagent never saves it again")
    await store.skipInFlightEffects()
  }

  /// Opening a subagent already pushed (a link) goes back
  /// to it; the root is never rebuilt as that subagent.
  @Test func openingAPushedSubagentAgainGoesBackToIt() async throws {
    let store = store(home(listingChild: true))
    let rootID = store.state.sessionDetail?.navigationID
    await open("child", in: store)
    await open("grandchild", in: store)
    #expect(store.state.subagentStack.map { $0.session?.id } == ["child", "grandchild"])
    await store.send(.sessionTapped("child"))
    #expect(store.state.subagentStack.map { $0.session?.id } == ["child"])
    #expect(store.state.sessionDetail?.session?.id == "root")
    #expect(store.state.sessionDetail?.navigationID == rootID)
    await store.send(.sessionTapped("child"))
    #expect(store.state.subagentStack.map { $0.session?.id } == ["child"], "the top again: nothing changes")
    #expect(store.state.sessionDetail?.session?.id == "root")
    await store.skipInFlightEffects()
  }

  @Test func aCoveredParentKeepsReceivingItsLiveEvents() async throws {
    let store = store(home())
    await open("child", in: store)
    await store.send(.serverEvent(.inputQueueChanged(sessionID: "root", inputID: nil)))
    await store.receive(\.sessionDetail.presented.inputQueueChanged)
    await store.send(.serverEvent(.inputQueueChanged(sessionID: "child", inputID: nil)))
    await store.receive(\.subagentStack)
    await store.skipInFlightEffects()
  }

  @Test func catchUpCardsStillSwapTheirFamilyInPlace() async throws {
    var state = home()
    state.catchUp = .init(queue: ["root"], returnSessionID: nil, returnComposer: .init())
    let store = store(state)
    await store.send(.sessionDetail(.presented(.subagentTapped("child"))))
    await store.receive(\.sessionDetail.presented.familyPicked)
    #expect(store.state.subagentStack.isEmpty)
    #expect(store.state.sessionDetail?.session?.id == "child")
    await store.skipInFlightEffects()
  }

  /// A popped subagent's view stays in `SessionPageStack` for its pop
  /// animation and fires `onDisappear` / async UI callbacks after its state
  /// has already left `subagentStack`; late element actions must be ignored
  /// without trapping in `.forEach`, while in-flight subagent effects still
  /// cancel on pop.
  @Test func lateElementActionsAfterPopOrSessionSwitchDoNotTrapForEach() async throws {
    let childSession = child
    let transcriptStarted = AsyncStream.makeStream(of: Void.self)
    let transcriptCancelled = LockIsolated(false)
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.getSession = { _, _ in childSession }
      $0.openCodeClient.contextUsage = { _, _ in .inconclusive }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: [], defaultModel: nil) }
      $0.openCodeClient.transcript = { _, sessionID, _ in
        if sessionID == "child" {
          transcriptStarted.continuation.yield()
          await withTaskCancellationHandler {
            try? await Task.sleep(for: .seconds(60))
          } onCancel: {
            transcriptCancelled.setValue(true)
          }
        }
        return []
      }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.runningShells = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await open("child", in: store)
    let childID = try #require(store.state.subagentStack.last?.id)
    await store.send(.subagentStack(.element(id: childID, action: .task)))
    await store.send(.subagentStack(.element(id: childID, action: .firstContentFrameRendered)))
    var iterator = transcriptStarted.stream.makeAsyncIterator()
    _ = await iterator.next()

    await store.send(.subagentsPopped(toDepth: 0))
    #expect(store.state.subagentStack.isEmpty)
    #expect(transcriptCancelled.value, "popping the subagent cancels its in-flight effects")
    #expect(store.state.sessionSnapshots["child"]?.seenItemIDs == ["child-message"])

    // Late actions from the departing subagent view or queued forwards:
    await store.send(.subagentStack(.element(id: childID, action: .visibilityChanged(false))))
    await store.send(.subagentStack(.element(id: childID, action: .firstContentFrameRendered)))
    await store.send(.subagentStack(.element(id: childID, action: .workingRunElapsed(1))))
    #expect(store.state.subagentStack.isEmpty)

    // Same when a drawer session switch clears the subagent stack:
    await open("child", in: store)
    #expect(store.state.subagentStack.last?.newMessagesBaseline == ["child-message"])
    let secondChildID = try #require(store.state.subagentStack.last?.id)
    await store.send(.sessionTapped("other"))
    #expect(store.state.subagentStack.isEmpty)
    await store.send(.subagentStack(.element(id: secondChildID, action: .visibilityChanged(false))))
    #expect(store.state.subagentStack.isEmpty)
    await store.skipInFlightEffects()
  }

  /// Family navigation and sheet/call dismissals clear child state while views
  /// or debounced tasks finish tearing down; late child actions must not trap
  /// `.ifLet`.
  @Test func lateChildActionsAfterFamilySwitchOrDismissalDoNotTrapIfLet() async throws {
    let clock = TestClock()
    var state = home()
    var detail = try #require(state.sessionDetail)
    detail.sessionSheet = SessionSheetFeature.State(server: server, sessionID: "root")
    detail.shellOutput = ShellOutputFeature.State(
      server: server,
      directory: "/project",
      shell: .init(id: "sh_1", command: "ls", sessionID: "root")
    )
    detail.folderBrowser = FolderBrowserFeature.State(server: server)
    state.sessionDetail = detail

    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.uuid = .incrementing
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.getSession = { _, id in await self.session(id) }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.runningShells = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    // Open the browser, then switch family member (which clears
    // sessionSheet and shellOutput).
    await store.send(.sessionDetail(.presented(.browser(.open(URL(string: "https://example.com")!)))))
    await store.send(.sessionDetail(.presented(.familyPicked("child"))))
    #expect(store.state.sessionDetail?.sessionSheet == nil)
    #expect(store.state.sessionDetail?.shellOutput == nil)

    // Clear folderBrowser, then advance and send late child and dismiss
    // actions for each cleared child.
    await store.send(.sessionDetail(.presented(.projectPickerDismissed)))
    #expect(store.state.sessionDetail?.folderBrowser == nil)
    await clock.advance(by: .milliseconds(700))

    await store.send(.sessionDetail(.presented(.sessionSheet(.failureDismissed))))
    await store.send(.sessionDetail(.presented(.shellOutput(.presented(.task)))))
    await store.send(.sessionDetail(.presented(.shellOutput(.dismiss))))
    await store.send(.sessionDetail(.presented(.folderBrowser(.presented(.routesChanged([]))))))
    await store.send(.sessionDetail(.presented(.folderBrowser(.dismiss))))
    await store.skipInFlightEffects()
  }

  @Test func backRulesLetTheEdgeWinAndContentKeepItsClaims() {
    typealias Rules = BackSwipeRules
    // Too little travel: wait.
    #expect(Rules.decision(dx: 3, dy: 2, atEdge: false, claimed: false, heldFor: 0, holdBegan: false) == .wait)
    // Plain content: a rightward drag goes back; leftward or vertical never.
    #expect(Rules.decision(dx: 20, dy: 2, atEdge: false, claimed: false, heldFor: 0.05, holdBegan: false) == .begin)
    #expect(Rules.decision(dx: -20, dy: 2, atEdge: false, claimed: false, heldFor: 0, holdBegan: false) == .fail)
    #expect(Rules.decision(dx: 9, dy: 12, atEdge: false, claimed: false, heldFor: 0, holdBegan: false) == .fail)
    // A scroller or control under the finger keeps it, except from the edge.
    #expect(Rules.decision(dx: 20, dy: 2, atEdge: false, claimed: true, heldFor: 0, holdBegan: false) == .fail)
    #expect(Rules.decision(dx: 20, dy: 2, atEdge: true, claimed: true, heldFor: 0, holdBegan: false) == .begin)
    // A rested finger keeps its hold, except from the edge.
    #expect(Rules.decision(dx: 20, dy: 2, atEdge: false, claimed: false, heldFor: 0.6, holdBegan: false) == .fail)
    #expect(Rules.decision(dx: 20, dy: 2, atEdge: false, claimed: false, heldFor: 0.1, holdBegan: true) == .fail)
    #expect(Rules.decision(dx: 20, dy: 2, atEdge: true, claimed: false, heldFor: 0.6, holdBegan: true) == .begin)
    // The drawer's release rule.
    #expect(BackSwipeSpring.goesBack(offset: 250, width: 440, velocity: 0))
    #expect(!BackSwipeSpring.goesBack(offset: 150, width: 440, velocity: 0))
    #expect(BackSwipeSpring.goesBack(offset: 40, width: 440, velocity: 900))
    #expect(!BackSwipeSpring.goesBack(offset: 400, width: 440, velocity: -900))
  }

  @Test func descendantsFollowTheFamilyTree() {
    let family = [root, child, grandchild, session("sibling", parent: "root")]
    #expect(SessionActivity.descendants(of: "child", in: family).map(\.id) == ["grandchild"])
    #expect(SessionActivity.descendants(of: "root", in: family).map(\.id) == ["child", "grandchild", "sibling"])
    #expect(SessionActivity.descendants(of: "grandchild", in: family).isEmpty)
  }
}
