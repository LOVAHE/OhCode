import ComposableArchitecture
import Foundation

@Reducer
struct StorageFeature {
  @ObservableState
  struct State: Equatable {
    var report: StorageReport?
    var isMeasuring = false
    var isClearing = false
    var selectedCategories: Set<StorageCategory> = StorageCategory.clearedByDefault
    var list: List = .sessions
    var confirmation: Confirmation?
    @Shared(.storageCacheLimit) var cacheLimit = StorageCacheLimit.defaultValue
    @Shared(.storageAutoRemove(.images)) var imagesAutoRemove = StorageCategory.images.defaultAutoRemove
    @Shared(.storageAutoRemove(.files)) var filesAutoRemove = StorageCategory.files.defaultAutoRemove
    @Shared(.storageAutoRemove(.conversations)) var conversationsAutoRemove = StorageCategory.conversations.defaultAutoRemove
    @Shared(.storageAutoRemove(.linkPreviews)) var linkPreviewsAutoRemove = StorageCategory.linkPreviews.defaultAutoRemove
    @Shared(.cachedTranscriptSnapshots) var transcripts: CachedTranscriptSnapshots
    @Shared(.storageClearedSessions) var clearedSessions: Set<StorageSessionKey> = []
    @SharedReader(.cachedHomeSnapshots) var homeSnapshots: [String: CachedHomeSnapshot]

    init() {}

    func autoRemove(_ category: StorageCategory) -> StorageAutoRemove {
      switch category {
      case .images: imagesAutoRemove
      case .files: filesAutoRemove
      case .conversations: conversationsAutoRemove
      case .linkPreviews: linkPreviewsAutoRemove
      default: .never
      }
    }

    var selectedBytes: Int64 {
      guard let report else { return 0 }
      return selectedCategories.filter(\.isClearable).reduce(0) { $0 + report.bytes($1) }
    }

    var sessionTitles: [StorageSessionKey: String] {
      var titles: [StorageSessionKey: String] = [:]
      for (serverID, cached) in homeSnapshots {
        for session in cached.snapshot.sessions {
          titles[StorageSessionKey(serverID: serverID, sessionID: session.id)] = session.title
        }
      }
      return titles
    }
  }

  enum List: String, CaseIterable, Equatable, Identifiable, Sendable {
    case sessions, images, files

    var id: String { rawValue }

    var title: String {
      switch self {
      case .sessions: "Sessions"
      case .images: "Images"
      case .files: "Files"
      }
    }
  }

  enum Confirmation: Equatable, Sendable {
    case clearSelected(Set<StorageCategory>, bytes: Int64)
  }

  enum Action: Equatable {
    case task
    case refresh
    case reportLoaded(StorageReport)
    case categoryToggled(StorageCategory)
    case clearSelectedTapped
    case confirmed
    case confirmationDismissed
    case cleared
    case autoRemoveChanged(StorageCategory, StorageAutoRemove)
    case cacheLimitChanged(StorageCacheLimit)
    case listChanged(List)
    case rowsDeleted(Set<String>)
  }

  nonisolated enum CancelID: Hashable, Sendable { case measure, enforce }

  @Dependency(\.storage) var storage
  private let openDrafts: @MainActor @Sendable () -> Set<ComposerDraftKey>

  init(openDrafts: @escaping @MainActor @Sendable () -> Set<ComposerDraftKey> = { [] }) {
    self.openDrafts = openDrafts
  }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .task:
        guard state.report == nil else { return .none }
        return measure(&state)

      case .refresh:
        guard !state.isClearing else { return .none }
        return measure(&state)

      case let .reportLoaded(report):
        guard !state.isClearing || state.isMeasuring else { return .none }
        state.isMeasuring = false
        state.isClearing = false
        state.report = report
        return .none

      case let .categoryToggled(category):
        guard category.isClearable else { return .none }
        if state.selectedCategories.contains(category) {
          state.selectedCategories.remove(category)
        } else {
          state.selectedCategories.insert(category)
        }
        return .none

      case .clearSelectedTapped:
        guard state.selectedBytes > 0, !state.isClearing, !state.isMeasuring else { return .none }
        state.confirmation = .clearSelected(state.selectedCategories.filter(\.isClearable), bytes: state.selectedBytes)
        return .none

      case .confirmationDismissed:
        state.confirmation = nil
        return .none

      case .confirmed:
        guard case let .clearSelected(categories, _) = state.confirmation else { return .none }
        state.confirmation = nil
        return clear(categories, &state)

      case .cleared:
        return measure(&state)

      case let .autoRemoveChanged(category, value):
        switch category {
        case .images: if state.imagesAutoRemove != value { state.$imagesAutoRemove.withLock { $0 = value } }
        case .files: if state.filesAutoRemove != value { state.$filesAutoRemove.withLock { $0 = value } }
        case .conversations: if state.conversationsAutoRemove != value { state.$conversationsAutoRemove.withLock { $0 = value } }
        case .linkPreviews: if state.linkPreviewsAutoRemove != value { state.$linkPreviewsAutoRemove.withLock { $0 = value } }
        default: return .none
        }
        return enforce()

      case let .cacheLimitChanged(limit):
        guard state.cacheLimit != limit else { return .none }
        state.$cacheLimit.withLock { $0 = limit }
        return enforce()

      case let .listChanged(list):
        guard state.list != list else { return .none }
        state.list = list
        return .none

      case let .rowsDeleted(ids):
        return delete(ids, in: state.list, &state)
      }
    }
  }

  private func measure(_ state: inout State) -> Effect<Action> {
    state.isMeasuring = true
    let titles = state.sessionTitles
    let storage = storage
    return .run { [openDrafts] send in
      await send(.reportLoaded(await storage.report(titles, openDrafts())))
    }
    .cancellable(id: CancelID.measure, cancelInFlight: true)
  }

  private func enforce() -> Effect<Action> {
    let storage = storage
    return .run { send in
      await storage.enforce()
      await send(.refresh)
    }
    .cancellable(id: CancelID.enforce, cancelInFlight: true)
  }

  private func clear(_ categories: Set<StorageCategory>, _ state: inout State) -> Effect<Action> {
    state.isClearing = true
    state.isMeasuring = false
    if categories.contains(.conversations) {
      removeTranscripts(Set(state.transcripts.entries.map(\.key)), &state)
    }
    let storage = storage
    return .concatenate(
      .cancel(id: CancelID.measure),
      .run { [openDrafts] send in
        await storage.clear(categories, openDrafts())
        await send(.cleared)
      }
    )
  }

  private func delete(_ ids: Set<String>, in list: List, _ state: inout State) -> Effect<Action> {
    guard let report = state.report, !ids.isEmpty else { return .none }
    let storage = storage
    switch list {
    case .sessions:
      let sessions = report.sessions.filter { ids.contains($0.id) }
      removeTranscripts(Set(sessions.compactMap(\.key)), &state)
      let keys = Set(sessions.map(\.key))
      state.report?.sessions.removeAll { ids.contains($0.id) }
      return .run { send in
        await storage.removeMedia(keys)
        await send(.refresh)
      }
    case .images, .files:
      let items = (list == .images ? report.images : report.files).filter { ids.contains($0.id) }
      if list == .images { state.report?.images.removeAll { ids.contains($0.id) } } else { state.report?.files.removeAll { ids.contains($0.id) } }
      return .run { send in
        await storage.removeItems(items)
        await send(.refresh)
      }
    }
  }

  private func removeTranscripts(_ keys: Set<StorageSessionKey>, _ state: inout State) {
    let present = keys.filter { key in state.transcripts.entries.contains { $0.key == key } }
    guard !present.isEmpty else { return }
    state.$transcripts.withLock { $0.removeEntries(present) }
    if !present.isSubset(of: state.clearedSessions) {
      state.$clearedSessions.withLock { $0.formUnion(present) }
    }
  }
}
