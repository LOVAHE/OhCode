import ComposableArchitecture
import Foundation

@Reducer
struct SendToFeature {
  @ObservableState
  struct State: Equatable {
    var preview: Preview
    var sessions: [Row]
    var query = ""
    var isSearching = false

    var rows: [Row] {
      let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty else { return sessions }
      return sessions.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }
  }

  struct Row: Equatable, Identifiable {
    var id: String
    var title: String
    var project: OpenCodeProject?
    var updatedAt: Date
    var isPinned: Bool
  }

  struct Preview: Equatable {
    var text: String
    var images: [OpenCodeOutgoingAttachment]
    var chips: [Chip]

    struct Chip: Equatable, Identifiable {
      var id: String
      var title: String
      var systemImage: String
    }

    init(_ draft: SessionFeature.State.DraftState) {
      text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
      images = draft.attachments.filter { $0.isImage && $0.pastedText == nil }
      var chips: [Chip] = []
      for attachment in draft.attachments where !attachment.isImage || attachment.pastedText != nil {
        let name = attachment.name ?? (attachment.pastedText != nil ? "Pasted Text" : "Attachment")
        chips.append(Chip(
          id: attachment.id.uuidString,
          title: name,
          systemImage: attachment.pastedText != nil ? "doc.plaintext" : AttachmentFileType.symbolName(name: name, mime: attachment.mime)
        ))
      }
      for file in draft.files {
        chips.append(Chip(
          id: file.id.uuidString,
          title: file.name,
          systemImage: AttachmentFileType.symbolName(name: file.name, mime: file.mime)
        ))
      }
      if let location = draft.location {
        chips.append(Chip(id: "location", title: location.place ?? location.address ?? "Location", systemImage: "location"))
      }
      self.chips = chips
    }
  }

  enum Action: BindableAction, Equatable {
    case binding(BindingAction<State>)
    case searchTapped
    case searchEnded
    case sessionTapped(String)
    case closeTapped
    case delegate(Delegate)

    @CasePathable
    enum Delegate: Equatable {
      case picked(String)
    }
  }

  @Dependency(\.dismiss) var dismiss

  var body: some Reducer<State, Action> {
    BindingReducer()
    Reduce { state, action in
      switch action {
      case .searchTapped:
        state.isSearching = true
        return .none
      case .searchEnded:
        state.isSearching = false
        state.query = ""
        return .none
      case let .sessionTapped(id):
        guard state.sessions.contains(where: { $0.id == id }) else { return .none }
        return .send(.delegate(.picked(id)))
      case .closeTapped:
        return .run { _ in await dismiss() }
      case .binding, .delegate:
        return .none
      }
    }
  }
}
