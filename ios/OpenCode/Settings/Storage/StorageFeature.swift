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
    var isEditing = false
    var selectedRows: Set<String> = []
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
      return selectedCategories.reduce(0) { $0 + report.bytes($1) }
    }

    var listIsEmpty: Bool {
      switch list {
      case .sessions: report?.sessions.isEmpty ?? true
      case .images: report?.images.isEmpty ?? true
      case .files: report?.files.isEmpty ?? true
      }
    }

    var selectedRowBytes: Int64 {
      guard let report else { return 0 }
      switch list {
      case .sessions: return report.sessions.filter { selectedRows.contains($0.id) }.reduce(0) { $0 + $1.total }
      case .images: return report.images.filter { selectedRows.contains($0.id) }.reduce(0) { $0 + $1.bytes }
      case .files: return report.files.filter { selectedRows.contains($0.id) }.reduce(0) { $0 + $1.bytes }
      }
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
    case deleteRows(List, ids: Set<String>, bytes: Int64)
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
    case editTapped
    case rowSelectionChanged(Set<String>)
    case deleteSelectedTapped
    case rowsDeleted(Set<String>)
  }

  nonisolated enum CancelID: Hashable, Sendable { case measure, enforce }

  @Dependency(\.storage) var storage

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .task:
        guard state.report == nil else { return .none }
        return measure(&state)

      case .refresh:
        return measure(&state)

      case let .reportLoaded(report):
        state.isMeasuring = false
        state.report = report
        state.selectedRows = state.selectedRows.filter { id in
          report.sessions.contains { $0.id == id } || report.images.contains { $0.id == id } || report.files.contains { $0.id == id }
        }
        return .none

      case let .categoryToggled(category):
        if state.selectedCategories.contains(category) {
          state.selectedCategories.remove(category)
        } else {
          state.selectedCategories.insert(category)
        }
        return .none

      case .clearSelectedTapped:
        guard !state.selectedCategories.isEmpty, state.selectedBytes > 0, !state.isClearing else { return .none }
        state.confirmation = .clearSelected(state.selectedCategories, bytes: state.selectedBytes)
        return .none

      case .confirmationDismissed:
        state.confirmation = nil
        return .none

      case .confirmed:
        guard let confirmation = state.confirmation else { return .none }
        state.confirmation = nil
        switch confirmation {
        case let .clearSelected(categories, _):
          return clear(categories, &state)
        case let .deleteRows(list, ids, _):
          state.isEditing = false
          state.selectedRows = []
          return delete(ids, in: list, &state)
        }

      case .cleared:
        state.isClearing = false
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
        state.isEditing = false
        state.selectedRows = []
        return .none

      case .editTapped:
        state.isEditing.toggle()
        if !state.isEditing { state.selectedRows = [] }
        return .none

      case let .rowSelectionChanged(ids):
        state.selectedRows = ids
        return .none

      case .deleteSelectedTapped:
        guard !state.selectedRows.isEmpty else { return .none }
        state.confirmation = .deleteRows(state.list, ids: state.selectedRows, bytes: state.selectedRowBytes)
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
    return .run { send in
      await send(.reportLoaded(await storage.report(titles)))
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
    if categories.contains(.conversations) {
      removeTranscripts(Set(state.transcripts.entries.map(\.key)), &state)
    }
    let storage = storage
    return .run { send in
      await storage.clear(categories)
      await send(.cleared)
    }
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
