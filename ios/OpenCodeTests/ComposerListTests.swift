import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct ComposerListTests {
  private let server = OpenCodeServer(url: "https://list.example", username: "", password: "")
  private let session = OpenCodeSession(id: "ses_list", title: "List", projectID: "proj", directory: "/tmp/list", updatedAt: .now)

  private func makeStore(
    _ persistence: ComposerPersistence = .inMemory(debounce: .seconds(60)),
    sent: LockIsolated<[String]> = LockIsolated([])
  ) -> TestStoreOf<SessionFeature> {
    let store = TestStore(initialState: SessionFeature.State(server: server, session: session, cachedItems: [])) {
      SessionFeature()
    } withDependencies: {
      $0.uuid = .incrementing
      $0.composerPersistence = persistence
      $0.openCodeClient.sendPrompt = { _, _, text, _, _, _, _ in sent.withValue { $0.append(text) } }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
  }

  @Test func sendKeepsAddingUntilTheListGoesOut() async {
    let sent = LockIsolated<[String]>([])
    let store = makeStore(sent: sent)
    await store.send(.binding(.set(\.draft, "First")))
    await store.send(.list(.addTapped))
    for text in ["Second", "Third"] {
      await store.send(.binding(.set(\.draft, text)))
      await store.send(.sendTapped)
      #expect(store.state.draft.isEmpty)
    }
    #expect(store.state.list.items.map(\.draft.text) == ["First", "Second", "Third"])
    #expect(store.state.sendGeneration == 0)
    #expect(store.state.items.isEmpty)
    #expect(!store.state.isAwaitingReply)

    await store.send(.binding(.set(\.draft, "Half typed")))
    await store.send(.list(.sendAllTapped(withDraft: false)))
    #expect(store.state.list == ComposerList())
    #expect(store.state.draft == "Half typed")
    #expect(store.state.sendGeneration == 1)
    while sent.value.isEmpty { await Task.yield() }
    #expect(sent.value == ["1. First\n\n2. Second\n\n3. Third"])
    #expect(!store.state.addsToList)
    await store.skipInFlightEffects()
  }

  @Test func anEditedMessageGoesBackToItsPlace() async {
    let store = makeStore()
    for text in ["First", "Second", "Third"] {
      await store.send(.binding(.set(\.draft, text)))
      await store.send(.list(.addTapped))
    }
    await store.send(.list(.itemEditTapped(store.state.list.items[1].id)))
    #expect(store.state.draft == "Second")
    await store.send(.binding(.set(\.draft, "Changed")))
    await store.send(.sendTapped)
    #expect(store.state.list.items.map(\.draft.text) == ["First", "Changed", "Third"])
    await store.send(.list(.itemsMoved([2], 0)))
    #expect(store.state.list.items.map(\.draft.text) == ["Third", "First", "Changed"])
    for item in store.state.list.items { await store.send(.list(.itemRemoved(item.id))) }
    #expect(!store.state.addsToList)
    await store.skipInFlightEffects()
  }

  @Test func theListSurvivesARelaunch() async {
    let directory = FileManager.default.temporaryDirectory.appending(path: "composer-list-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = OpenCodeOutgoingAttachment(data: Data("photo".utf8), mime: "image/jpeg")
    let list = ComposerList(items: [.init(id: UUID(), draft: .init(text: "Look", attachments: [photo]))], isOpen: true)
    let first = ComposerPersistence.make(storage: .live(directory), debounce: .seconds(60))
    first.scheduleSessionState(server.persistenceID, session.id, .init(list: list))
    first.scheduleSessionState(server.persistenceID, session.id, .init())
    await first.flush()

    let relaunched = ComposerPersistence.make(storage: .live(directory), debounce: .seconds(60))
    #expect(relaunched.loadList(server.persistenceID, session.id) == list)
    relaunched.scheduleSessionState(server.persistenceID, session.id, .init(list: ComposerList()))
    #expect(relaunched.loadSessionState(server.persistenceID, session.id) == nil)
  }

  @Test func eachMessageNamesItsOwnAttachments() {
    func item(_ text: String, images: Int = 0) -> ComposerList.Item {
      let photos = (0..<images).map { _ in OpenCodeOutgoingAttachment(data: Data([1]), mime: "image/png") }
      return .init(id: UUID(), draft: .init(text: text, attachments: photos))
    }
    let merged = ComposerList.message(of: [item("Fix this", images: 2), item("And this"), item("", images: 1)])
    #expect(merged.text == "1. Fix this\n[Image 1] [Image 2]\n\n2. And this\n\n3. [Image 3]")
    #expect(merged.attachments.count == 3)
    #expect(ComposerList.message(of: [item("Alone", images: 1)]).text == "Alone")
  }
}
