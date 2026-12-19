import ComposableArchitecture
import Foundation
import Intents
import Testing
@testable import OpenCode

// The share sheet (OC-218): what it offers, what it hands the app, the app
// taking those over, and Send to moving them into another session's draft.

nonisolated private let server = OpenCodeServer(
  url: "http://studio.tail1234.ts.net:4096", username: "opencode", password: "secret",
  alternateURLs: ["http://192.168.1.20:4096"], headers: [.init(name: "CF-Access-Client-Id", value: "abc")]
)

// MARK: Targets

struct ShareTargetsPublishingTests {
  /// Leaving the app republishes the share sheet's sessions, usually the
  /// ones already written: those aren't written again.
  @Test func republishingTheSameTargetsWritesOnce() throws {
    let directory = FileManager.default.temporaryDirectory.appending(component: "share-targets-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(component: "share-targets.json")
    let queue = DispatchQueue(label: "share-test")
    let inbox = ShareInboxClient.live(queue: queue, targetsURL: url)
    let session = OpenCodeSession(id: "ses_1", title: "One", projectID: "p", directory: "/work", updatedAt: Date(timeIntervalSince1970: 10))
    let publication = ShareTargetsPublication(
      hasConnected: true, server: server, sessions: [session], projects: [],
      pinnedSessionKeys: [], lastViewedSessionID: nil, draftProject: nil
    )
    inbox.publishTargets(publication)
    queue.sync {}
    #expect(ShareTargets.load(from: url) == publication.targets())
    // Gone from disk, an unchanged publish doesn't bring it back: it wrote
    // nothing. Nor does a run's activity, which moves the session's time only.
    ShareTargets.remove(at: url)
    for _ in 0..<3 { inbox.publishTargets(publication) }
    var touched = publication
    for tick in 1...20 {
      touched.sessions[0].updatedAt = Date(timeIntervalSince1970: 10 + Double(tick))
      inbox.publishTargets(touched)
    }
    queue.sync {}
    #expect(ShareTargets.load(from: url) == nil)
    var renamed = publication
    renamed.sessions[0].title = "Renamed"
    inbox.publishTargets(renamed)
    queue.sync {}
    #expect(ShareTargets.load(from: url) == renamed.targets())
    // Removing the server forgets what was written, so it's written again.
    inbox.removeTargets(server.persistenceID)
    inbox.publishTargets(renamed)
    queue.sync {}
    #expect(ShareTargets.load(from: url) == renamed.targets())
  }

  /// The extension only hands shares to the app: it keeps the Share Sheet
  /// suggestions and asks for no network or microphone.
  @Test func extensionDeclaresSuggestionsAndNoNetworkAccess() throws {
    let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(component: "OpenCodeShare.appex"))
    let share = try #require(Bundle(url: appex))
    #expect(share.object(forInfoDictionaryKey: "NSAppTransportSecurity") == nil)
    #expect(share.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") == nil)
    #expect(share.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") == nil)
    let attributes = share.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
    let intents = (attributes?["NSExtensionAttributes"] as? [String: Any])?["IntentsSupported"] as? [String]
    #expect(intents == ["INSendMessageIntent"])
  }
}

// MARK: Handoff format

struct ShareHandoffDeliveryTests {
  @Test func sharesFromBeforeTheSheetSentStayDrafts() throws {
    let json = #"{"version":1,"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","createdAt":0,"serverID":"s","target":{"newSession":{"projectID":"p"}},"text":"hi","images":[]}"#
    let handoff = try JSONDecoder().decode(ShareHandoff.self, from: Data(json.utf8))
    #expect(handoff.resolvedDelivery == .draft)
    #expect(handoff.messageID == nil)
  }

  @Test func targetsFromBeforeProjectsAndDirectoriesStillDecode() throws {
    let json = #"{"version":1,"serverID":"s","serverName":"Studio","newSessionProject":{"id":"p","name":"Work"},"pinned":[],"recents":[{"id":"ses_1","title":"T","projectID":"p","projectName":"Work"}]}"#
    let targets = try JSONDecoder().decode(ShareTargets.self, from: Data(json.utf8))
    #expect(targets.newSessionProjects == [.init(id: "p", name: "Work")])
    #expect(targets.recents.first?.directory == nil)
  }
}

// MARK: The sheet's decisions

struct ShareCompositionTests {
  private let key = ShareConversation.serverKey(for: server.persistenceID)
  private let work = ShareTargets.Project(id: "proj", name: "Work", directory: "/work")
  private let pinned = ShareTargets.Session(id: "ses_pin", title: "Pinned", projectID: "proj", projectName: "Work", directory: "/work")
  private let recent = ShareTargets.Session(id: "ses_recent", title: "Recent", projectID: "proj", projectName: "Work", directory: "/work")

  private var targets: ShareTargets {
    ShareTargets(
      serverID: server.persistenceID, serverName: "Studio", lastViewedSessionID: recent.id,
      newSessionProject: work, pinned: [pinned], recents: [recent], projects: [work]
    )
  }

  @Test func sharesLandInASuggestedSessionElseTheNewSessionDraft() {
    let named = ShareConversation.identifier(serverKey: key, sessionID: pinned.id)
    #expect(ShareComposition.target(targets, conversation: named) == .session(id: pinned.id, projectID: "proj"))
    // A bare session ID without a server key still resolves on the active server.
    #expect(ShareComposition.target(targets, conversation: pinned.id) == .session(id: pinned.id, projectID: "proj"))
    // Another server's session isn't on offer here; the last viewed one never decides.
    #expect(ShareComposition.target(targets, conversation: "beef01:\(pinned.id)") == .newSession(projectID: "proj"))
    #expect(ShareComposition.target(targets, conversation: nil) == .newSession(projectID: "proj"))
    var empty = targets
    empty.projects = nil
    empty.newSessionProject = nil
    #expect(ShareComposition.target(empty, conversation: nil) == .newSession(projectID: nil))
  }

  @Test func handoffsOpenInTheComposer() {
    let handoff = ShareComposition.handoff(
      serverID: targets.serverID, target: .newSession(projectID: "proj"), text: "https://x.dev",
      imageIDs: [UUID(1)], files: []
    )
    #expect(handoff.serverID == server.persistenceID)
    #expect(handoff.target == .newSession(projectID: "proj"))
    #expect(handoff.resolvedDelivery == .openInComposer)
    #expect(handoff.images.map(\.fileName) == ["image-0.jpg"])
    #expect(handoff.files == nil)
    #expect(handoff.messageID == nil && handoff.newSessionID == nil)
  }

  @MainActor @Test func sharesJoiningOneComposerSendOnlyWhenAllAskTo() {
    func draft(_ text: String, send: SharedComposerDraft.Send? = nil) -> SharedComposerDraft {
      var draft = SharedComposerDraft(text: text)
      draft.send = send
      return draft
    }
    var two = draft("a", send: .init(messageID: "msg_1", sessionID: nil))
    two.append(draft("b", send: .init(messageID: "msg_2", sessionID: nil)))
    #expect(two.text == "a\n\nb")
    #expect(two.send == .init(messageID: nil, sessionID: nil), "One message now: neither tried ID")
    var mixed = draft("typed")
    mixed.append(draft("shared", send: .init(messageID: "msg_3", sessionID: nil)))
    #expect(mixed.send == nil)
    #expect(mixed.focusesComposer, "A Send Later that stays a draft gets the keyboard")
    var lone = SharedComposerDraft()
    lone.append(draft("alone", send: .init(messageID: "msg_4", sessionID: "ses_4")))
    #expect(lone.send == .init(messageID: "msg_4", sessionID: "ses_4"))
  }

  @Test func sharedURLDeduplicationDropsSafariTrackingDuplicates() {
    let clean = "https://www.google.com/search?q=swift+concurrency&client=safari"
    let tracked = "https://www.google.com/search?q=swift+concurrency&client=safari&utm_campaign=safari_share_1"
    let reorderedTracked = "https://WWW.Google.com:443/search/?utm_campaign=safari_share_1&client=safari&q=swift+concurrency&utm_source=safari"

    // Tracked first, clean second: collapses to the cleaner URL.
    var trackedFirst: [String] = []
    ShareComposition.appendSharedText(tracked, to: &trackedFirst)
    ShareComposition.appendSharedText(clean, to: &trackedFirst)
    #expect(trackedFirst == [clean])

    // Clean first, tracked second: keeps the clean URL.
    var cleanFirst: [String] = []
    ShareComposition.appendSharedText(clean, to: &cleanFirst)
    ShareComposition.appendSharedText(tracked, to: &cleanFirst)
    #expect(cleanFirst == [clean])

    // Case, default port, trailing slash, query order, and extra tracking params also collapse.
    #expect(ShareComposition.text(shared: [reorderedTracked, tracked, "Check this"]) == "\(tracked)\n\nCheck this")
    #expect(ShareComposition.text(shared: [reorderedTracked, clean]) == clean)

    // Single tracked URL is kept as shared (never silently rewritten when unique).
    #expect(ShareComposition.text(shared: [tracked]) == tracked)

    // Distinct queries, distinct fragments, and distinct plain text all stay.
    let otherSearch = "https://www.google.com/search?q=rust+async&client=safari&utm_campaign=safari_share_1"
    let fragA = "https://example.com/docs#intro"
    let fragB = "https://example.com/docs#api"
    var distinct: [String] = []
    for item in [clean, otherSearch, fragA, fragB, "plain note", "  plain note  ", ""] {
      ShareComposition.appendSharedText(item, to: &distinct)
    }
    #expect(distinct == [clean, otherSearch, fragA, fragB, "plain note"])
  }

  @Test func conversationsAndNotificationsNameServerAndSession() {
    let id = ShareConversation.identifier(serverKey: key, sessionID: "ses_1")
    #expect(ShareConversation.parse(id)?.serverKey == key)
    #expect(ShareConversation.parse(id)?.sessionID == "ses_1")
    #expect(ShareConversation.parse("ses_bare")?.serverKey == nil)
    #expect(ShareConversation.parse("nonsense") == nil)
    #expect(SessionDirectory.serverKey(for: server.persistenceID) == key)
    let userInfo: [AnyHashable: Any] = [ShareConversation.notificationKey: ["server": key, "session": "ses_1"]]
    #expect(ShareConversation.destination(in: userInfo)?.serverKey == key)
    #expect(ShareConversation.destination(in: userInfo)?.sessionID == "ses_1")
    #expect(ShareConversation.destination(in: ["opencode-share": ["server": key, "session": "../etc"]]) == nil)
    // Continue's link opens the app and routes nowhere: the share does.
    #expect(SystemAction(url: ShareConversation.continueURL) == nil)
  }

  @Test func suggestionsAreOutgoingMessagesToTheSession() {
    let intent = ShareSuggestion.intent(serverKey: key, sessionID: "ses_1", title: "Fix flaky upload test")
    #expect(intent.conversationIdentifier == "\(key):ses_1")
    #expect(intent.speakableGroupName?.spokenPhrase == "Fix flaky upload test")
    #expect(intent.outgoingMessageType == .outgoingMessageText)
  }
}

// MARK: The app taking a share over

@MainActor
struct ShareComposerAppTests {
  private let project = OpenCodeProject(id: "proj", name: "Work", directory: "/work")
  private let current = OpenCodeSession(
    id: "ses_current", title: "Current", projectID: "proj", directory: "/work", updatedAt: Date(timeIntervalSince1970: 30)
  )
  private let target = OpenCodeSession(
    id: "ses_target", title: "Target", projectID: "proj", directory: "/work", updatedAt: Date(timeIntervalSince1970: 20)
  )

  private func share(_ delivery: ShareHandoff.Delivery, to sessionID: String, text: String, messageID: String? = nil) -> ReceivedShare {
    ReceivedShare(handoff: .init(
      id: UUID(), createdAt: Date(timeIntervalSince1970: 100), serverID: server.persistenceID,
      target: .session(id: sessionID, projectID: "proj"), text: text, delivery: delivery, messageID: messageID
    ), images: [])
  }

  private func home(typed: String = "") -> HomeFeature.State {
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [project], sessions: [current, target], activeSessionIDs: []))
    state.transcriptCache = [current.id: [], target.id: []]
    state.sessionDetail = state.makeDetail(for: current, cachedItems: [])
    state.sessionDetail?.draft = typed
    return state
  }

  @Test func sendLaterSendsWhenItsComposerHasItUnderTheTriedID() async {
    let sent = LockIsolated<[(String, String, String)]>([])
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.uuid = .incrementing
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
      $0.openCodeClient.message = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Missing", statusCode: 404)
      }
      $0.openCodeClient.sendPrompt = { _, sessionID, text, _, _, messageID, _ in
        sent.withValue { $0.append((sessionID, text, messageID)) }
      }
      $0.openCodeClient.waitForIdle = { _, _ in
        let (stream, _) = AsyncStream<Void>.makeStream()
        for await _ in stream {}
      }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([share(.send, to: target.id, text: "Ship it", messageID: "msg_tried")]))
    await store.receive(\.sessionTapped)
    await store.receive(\.sessionDetail.presented.sharedSendRequested)
    await store.receive(\.sessionDetail.presented.promptAdmitted)
    #expect(sent.value.map(\.0) == [target.id])
    #expect(sent.value.map(\.1) == ["Ship it"])
    #expect(sent.value.map(\.2) == ["msg_tried"])
    #expect(store.state.sessionDetail?.draft == "")
    #expect(store.state.sessionDetail?.sharedMessageID == nil)
    await store.skipInFlightEffects()
  }

  @Test func sendLaterIntoAComposerWithWordsStaysADraft() async {
    let store = TestStore(initialState: home(typed: "Half a thought")) { HomeFeature() } withDependencies: {
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([share(.send, to: current.id, text: "the share")]))
    #expect(store.state.sessionDetail?.draft == "Half a thought\n\nthe share")
    #expect(store.state.sessionDetail?.sharedSend == nil)
    #expect(store.state.sessionDetail?.composerFocusRequest == 1)
    await store.skipInFlightEffects()
  }

  @Test func continueOpensTheSessionWithTheDraftAndTheKeyboard() async {
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([share(.openInComposer, to: target.id, text: "More to say")]))
    await store.receive(\.sessionTapped)
    #expect(store.state.sessionDetail?.session?.id == target.id)
    #expect(store.state.sessionDetail?.draft == "More to say")
    #expect(store.state.sessionDetail?.composerFocusRequest == 1)
    #expect(store.state.sessionDetail?.sharedSend == nil)
    await store.skipInFlightEffects()
  }

  @Test func sendLaterToANewSessionCreatesTheOneTheSheetTried() async {
    let created = LockIsolated<[String]>([])
    let handoff = ReceivedShare(handoff: .init(
      id: UUID(), createdAt: Date(timeIntervalSince1970: 100), serverID: server.persistenceID,
      target: .newSession(projectID: "proj"), text: "Start here", delivery: .send,
      messageID: "msg_tried", newSessionID: "ses_tried"
    ), images: [])
    let haptics = LockIsolated<[String]>([])
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.uuid = .incrementing
      $0.haptics = .recording(haptics)
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
      $0.openCodeClient.createSession = { _, directory, id in
        created.withValue { $0.append(id ?? "none") }
        return OpenCodeSession(id: id ?? "ses_x", title: "New session", projectID: "proj", directory: directory, updatedAt: Date())
      }
      $0.openCodeClient.getSession = { _, id in
        OpenCodeSession(id: id, title: "New session", projectID: "proj", directory: "/work", updatedAt: Date())
      }
      $0.openCodeClient.message = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Missing", statusCode: 404)
      }
      $0.openCodeClient.sendPrompt = { _, _, _, _, _, _, _ in }
      $0.openCodeClient.waitForIdle = { _, _ in
        let (stream, _) = AsyncStream<Void>.makeStream()
        for await _ in stream {}
      }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([handoff]))
    await store.receive(\.sessionDetail.presented.sharedSendRequested)
    try? await Task.sleep(for: .milliseconds(300))
    #expect(created.value == ["ses_tried"])
    #expect(!haptics.value.contains { $0.contains("tap") }, "No finger asked for it: no tap")
    await store.skipInFlightEffects()
  }

  @Test func sharesForTheComposerOnScreenWaitWhileAnotherSessionOpens() async {
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([
      share(.draft, to: current.id, text: "for the open one"),
      share(.openInComposer, to: target.id, text: "newest"),
    ]))
    // Not absorbed into the composer about to be replaced.
    #expect(store.state.sharedDrafts[.session(current.id)]?.text == "for the open one")
    await store.receive(\.sessionTapped)
    #expect(store.state.sessionDetail?.session?.id == target.id)
    #expect(store.state.sessionDetail?.draft == "newest")
    #expect(store.state.shareNavigationTarget == nil)
    await store.send(.sessionTapped(current.id))
    #expect(store.state.sessionDetail?.draft == "for the open one")
    await store.skipInFlightEffects()
  }

  @Test func openingASessionOffersItInTheShareSheet() async {
    let donated = LockIsolated<[String]>([])
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
      $0.shareInbox.donateSuggestion = { _, sessionID, title in donated.withValue { $0.append("\(sessionID) \(title)") } }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped(target.id))
    #expect(donated.value == ["\(target.id) Target"])
    await store.skipInFlightEffects()
  }

  private func sharedToNewSession(text: String, image: ReceivedShare.Image? = nil) -> ReceivedShare {
    ReceivedShare(handoff: .init(
      id: UUID(), createdAt: Date(timeIntervalSince1970: 100), serverID: server.persistenceID,
      target: .newSession(projectID: "proj"), text: text,
      images: image.map { [.init(id: $0.id, fileName: "image-0.jpg", mime: $0.mime)] } ?? [], delivery: .openInComposer
    ), images: image.map { [$0] } ?? [])
  }

  private func draftHome() -> HomeFeature.State {
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [project], sessions: [current, target], activeSessionIDs: []))
    state.transcriptCache = [current.id: [], target.id: []]
    state.sessionDetail = state.makeDraft(reason: "a test opened it")
    return state
  }

  @Test func aShareInTheNewSessionDraftOffersSendTo() async {
    let store = TestStore(initialState: draftHome()) { HomeFeature() } withDependencies: {
      $0.composerPersistence = .inMemory()
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([sharedToNewSession(text: "https://example.com/post")]))
    #expect(store.state.sessionDetail?.isDraft == true)
    #expect(store.state.sessionDetail?.draft == "https://example.com/post")
    #expect(store.state.sessionDetail?.composerFocusRequest == 1)
    #expect(store.state.sessionDetail?.offersSendTo == true)
    await store.send(.sessionDetail(.presented(.sendToTapped)))
    await store.receive(\.sessionDetail.presented.delegate.sendToRequested)
    #expect(store.state.sendTo?.preview.text == "https://example.com/post")
    #expect(store.state.sendTo?.sessions.map(\.id) == [current.id, target.id])
    await store.send(.sendTo(.presented(.binding(.set(\.query, "targ")))))
    #expect(store.state.sendTo?.rows.map(\.id) == [target.id])
    await store.skipInFlightEffects()
  }

  @Test func typedWordsAloneNeverOfferSendTo() async {
    var state = draftHome()
    state.sessionDetail?.draft = "Just typing"
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.composerPersistence = .inMemory()
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    #expect(store.state.sessionDetail?.offersSendTo == false)
    await store.send(.sessionDetail(.presented(.sendToTapped)))
    #expect(store.state.sendTo == nil)
    await store.skipInFlightEffects()
  }

  @Test func pinnedSessionsComeFirstInSendTo() {
    var state = draftHome()
    state.$pinnedSessionKeys.withLock { $0 = [state.sessionKey(target.id)] }
    defer { state.$pinnedSessionKeys.withLock { $0 = [] } }
    #expect(state.sendToRows.map(\.id) == [target.id, current.id])
    #expect(state.sendToRows.map(\.isPinned) == [true, false])
  }

  @Test func sendToMovesTheDraftIntoTheSessionsOwnDraft() async {
    let persistence = ComposerPersistence.inMemory()
    let earlier = OpenCodeOutgoingAttachment(id: UUID(1), data: Data([0xFF, 0xD8, 0x01]), mime: "image/jpeg")
    let shared = ReceivedShare.Image(id: UUID(2), data: Data([0xFF, 0xD8, 0x02]), mime: "image/jpeg")
    persistence.scheduleDraft(server.persistenceID, target.id, nil, .init(text: "Earlier thought", attachments: [earlier]))
    let store = TestStore(initialState: draftHome()) { HomeFeature() } withDependencies: {
      $0.composerPersistence = persistence
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([sharedToNewSession(text: "Why does this fail?", image: shared)]))
    await store.send(.sessionDetail(.presented(.sendToTapped)))
    await store.receive(\.sessionDetail.presented.delegate.sendToRequested)
    await store.send(.sendTo(.presented(.sessionTapped(target.id))))
    await store.receive(\.sendTo.presented.delegate.picked)
    #expect(store.state.sendTo == nil)
    await store.receive(\.sessionTapped)
    let detail = store.state.sessionDetail
    #expect(detail?.session?.id == target.id)
    #expect(detail?.draft == "Earlier thought\n\nWhy does this fail?", "Joined after what was there, never over it")
    #expect(detail?.pendingAttachments.map(\.id) == [earlier.id, shared.id], "Every attachment kept, in order")
    #expect((detail?.composerFocusRequest ?? 0) > 0, "The keyboard comes up")
    #expect(detail?.offersSendTo == false)
    #expect(persistence.loadDraft(server.persistenceID, nil) == nil, "The New Session draft is empty")
    #expect(persistence.sharedDraft(server.persistenceID, nil) == nil)
    #expect(persistence.loadDraft(server.persistenceID, current.id) == nil, "Other sessions' drafts are untouched")
    await store.skipInFlightEffects()
  }

  @Test func sendToCanMoveTheShareAgain() async {
    let persistence = ComposerPersistence.inMemory()
    let store = TestStore(initialState: draftHome()) { HomeFeature() } withDependencies: {
      $0.composerPersistence = persistence
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sharesReceived([sharedToNewSession(text: "Why does this fail?")]))
    await store.send(.sessionDetail(.presented(.sendToTapped)))
    await store.receive(\.sessionDetail.presented.delegate.sendToRequested)
    await store.send(.sendTo(.presented(.sessionTapped(target.id))))
    await store.receive(\.sessionTapped)
    #expect(store.state.sessionDetail?.session?.id == target.id)
    #expect(store.state.sessionDetail?.offersSendTo == true, "Still the share, so it can move on")
    await store.send(.sessionDetail(.presented(.sendToTapped)))
    await store.receive(\.sessionDetail.presented.delegate.sendToRequested)
    #expect(store.state.sendTo?.sessions.map(\.id) == [current.id], "Never offers the session it's in")
    await store.send(.sendTo(.presented(.sessionTapped(current.id))))
    await store.receive(\.sessionTapped)
    let detail = store.state.sessionDetail
    #expect(detail?.session?.id == current.id)
    #expect(detail?.draft == "Why does this fail?")
    #expect(detail?.offersSendTo == true)
    #expect(persistence.loadDraft(server.persistenceID, target.id) == nil, "Nothing left behind")
    await store.skipInFlightEffects()
  }

  @Test func filesStillUploadingMoveToUploadAgain() {
    let staged = ComposerStagedFile(id: UUID(3), name: "report.pdf", mime: "application/pdf", size: 12, url: URL(filePath: "/tmp/report.pdf"))
    let uploaded = ComposerFileAttachment(id: UUID(4), uploaded: .init(name: "notes.txt", mime: "text/plain", path: "/work/notes.txt"))
    let moved = SharedComposerDraft(moving: .init(text: "Look", files: [ComposerFileAttachment(staged), uploaded]))
    #expect(moved.text == "Look")
    #expect(moved.files == [staged])
    #expect(moved.parkedFiles == [uploaded])
    #expect(moved.focusesComposer)
  }
}

// MARK: Motion roles

struct ShareMotionRoleTests {
  /// The extension can't compile `Motion`, so it keeps a copy of the roles'
  /// defaults; a role retuned without it fails here.
  @Test func theSheetsRolesAreTheAppsDefaults() {
    typealias Roles = ShareComposition.Roles
    #expect(Roles.swapInDuration == Motion.swapInDuration.defaultValue)
    #expect(Roles.swapOutDuration == Motion.swapOutDuration.defaultValue)
    #expect(Roles.swapScale == Motion.swapScale.defaultValue)
    #expect(Roles.blurSubtle == Motion.blurSubtle.defaultValue)
    #expect(Roles.reducedDuration == Motion.reducedDuration.defaultValue)
    // The roles' curves are still the shapes the copy builds.
    #expect(MotionRole.swap.curve() == .easeOut(duration: Motion.swapInDuration.defaultValue))
    #expect(MotionRole.swap.curve(.exit) == .easeOut(duration: Motion.swapOutDuration.defaultValue))
    #expect(MotionRole.reduced.curve() == .easeInOut(duration: Motion.reducedDuration.defaultValue))
  }
}
