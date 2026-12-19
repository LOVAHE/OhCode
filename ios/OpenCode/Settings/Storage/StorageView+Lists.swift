import ComposableArchitecture
import SwiftUI
import UniformTypeIdentifiers

struct StorageBreakdownSection: View {
  let store: StoreOf<StorageFeature>

  var body: some View {
    Section {
      Picker("Show", selection: Binding(get: { store.list }, set: { store.send(.listChanged($0)) })) {
        ForEach(StorageFeature.List.allCases) { list in
          Text(list.title).tag(list)
        }
      }
      .pickerStyle(.segmented)
      .listRowInsets(EdgeInsets())
      .listRowBackground(Color.clear)
      .accessibilityIdentifier("storage-list-picker")
      if let report = store.report {
        rows(report)
      }
    } footer: {
      if store.list == .sessions, store.report?.sessions.contains(where: { $0.key == nil }) == true {
        Text("Unknown Session holds images and files cached before OhCode recorded where they came from.")
      }
    }
  }

  @ViewBuilder
  private func rows(_ report: StorageReport) -> some View {
    switch store.list {
    case .sessions:
      if report.sessions.isEmpty {
        empty("No Sessions on This iPhone")
      } else {
        ForEach(report.sessions) { session in
          row(id: session.id) {
            StorageSessionRow(session: session)
          }
        }
      }
    case .images:
      if report.images.isEmpty {
        empty("No Images on This iPhone")
      } else {
        let titles = sessionTitles(report)
        ForEach(report.images) { item in
          row(id: item.id) {
            StorageItemRow(item: item, sessionTitle: item.session.flatMap { titles[$0] })
          }
        }
      }
    case .files:
      if report.files.isEmpty {
        empty("No Files on This iPhone")
      } else {
        let titles = sessionTitles(report)
        ForEach(report.files) { item in
          row(id: item.id) {
            StorageItemRow(item: item, sessionTitle: item.session.flatMap { titles[$0] })
          }
        }
      }
    }
  }

  private func row(id: String, @ViewBuilder content: () -> some View) -> some View {
    let isSelected = store.selectedRows.contains(id)
    return HStack(spacing: 12) {
      if store.isEditing {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .font(.title3)
          .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
          .accessibilityHidden(true)
      }
      content()
    }
    .contentShape(.rect)
    .onTapGesture {
      guard store.isEditing else { return }
      var selection = store.selectedRows
      if isSelected { selection.remove(id) } else { selection.insert(id) }
      store.send(.rowSelectionChanged(selection))
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(store.isEditing ? (isSelected ? [.isButton, .isSelected] : [.isButton]) : [])
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      if !store.isEditing {
        Button("Delete", systemImage: "trash", role: .destructive) {
          store.send(.rowsDeleted([id]))
        }
      }
    }
  }

  private func empty(_ title: String) -> some View {
    Text(title)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .center)
  }

  private func sessionTitles(_ report: StorageReport) -> [StorageSessionKey: String] {
    Dictionary(report.sessions.compactMap { session in session.key.map { ($0, session.title) } }, uniquingKeysWith: { first, _ in first })
  }
}

struct StorageSessionRow: View {
  let session: StorageSessionUsage

  var body: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(session.title)
          .lineLimit(1)
        Text(detail)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      Text(StorageFormat.bytes(session.total))
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
  }

  private var detail: String {
    var parts: [String] = []
    if session.isDeletedOnServer { parts.append("Deleted on server") }
    if session.conversationBytes > 0 { parts.append("Conversation \(StorageFormat.bytes(session.conversationBytes))") }
    if session.imageBytes > 0 { parts.append("Images \(StorageFormat.bytes(session.imageBytes))") }
    if session.fileBytes > 0 { parts.append("Files \(StorageFormat.bytes(session.fileBytes))") }
    return parts.joined(separator: " · ")
  }
}

struct StorageItemRow: View {
  let item: StorageItem
  let sessionTitle: String?

  var body: some View {
    HStack(spacing: 12) {
      StorageItemThumbnail(item: item)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.name)
          .lineLimit(1)
          .truncationMode(.middle)
        Text(sessionTitle ?? "Unknown Session")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      Text(StorageFormat.bytes(item.bytes))
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
  }
}

struct StorageItemThumbnail: View {
  let item: StorageItem
  @State private var image: UIImage?
  @Environment(\.displayScale) private var displayScale

  private static let side: CGFloat = 40

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 8)
        .fill(Color(.tertiarySystemFill))
      if let image {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
      } else {
        Image(systemName: symbol)
          .font(.system(size: 17, weight: .medium))
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: Self.side, height: Self.side)
    .clipShape(.rect(cornerRadius: 8))
    .accessibilityHidden(true)
    .task(id: item.url) {
      guard item.kind == .image || UTType(filenameExtension: item.url.pathExtension)?.conforms(to: .image) == true else { return }
      image = await StorageThumbnails.load(item.url, pixels: Int(Self.side * displayScale))
    }
  }

  private var symbol: String {
    guard item.kind == .file, let type = UTType(filenameExtension: item.url.pathExtension) else { return "photo" }
    if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
    if type.conforms(to: .audio) { return "waveform" }
    if type.conforms(to: .pdf) { return "doc.richtext" }
    if type.conforms(to: .sourceCode) || type.conforms(to: .text) { return "doc.text" }
    if type.conforms(to: .archive) { return "doc.zipper" }
    return "doc"
  }
}
