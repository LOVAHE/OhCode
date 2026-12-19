import ComposableArchitecture
import SwiftUI

extension View {
  func sendToSheet(_ store: StoreOf<HomeFeature>) -> some View {
    modifier(SendToSheetModifier(store: store))
  }
}

private struct SendToSheetModifier: ViewModifier {
  @Bindable var store: StoreOf<HomeFeature>

  func body(content: Content) -> some View {
    content.sheet(item: $store.scope(\.sendTo, action: \.sendTo)) { sendToStore in
      SendToSheet(store: sendToStore, server: store.server)
    }
  }
}

struct SendToSheet: View {
  @Bindable var store: StoreOf<SendToFeature>
  let server: OpenCodeServer

  @Environment(\.accessibilityReduceMotion) private var reducedMotion
  @FocusState private var isSearchFocused: Bool
  @Namespace private var glassNamespace
  @ScaledMetric(relativeTo: .body) private var iconSide: CGFloat = 28

  private static let searchSize: CGFloat = 44

  var body: some View {
    NavigationStack {
      TimelineView(.everyMinute) { context in
        list(now: context.date)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        searchControl
          .padding(.horizontal, 16)
          .padding(.bottom, 8)
      }
      .navigationTitle("Send to")
      .screenName("Send to")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button(role: .close) { store.send(.closeTapped) }
            .accessibilityIdentifier("send-to-close")
        }
      }
    }
    .presentationDragIndicator(.visible)
    .accessibilityIdentifier("send-to-sheet")
  }

  private func list(now: Date) -> some View {
    let rows = store.rows
    let pinned = rows.filter(\.isPinned)
    let recents = rows.filter { !$0.isPinned }
    return List {
      SendToPreviewCard(preview: store.preview, server: server)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      if !pinned.isEmpty {
        Section("Pinned") {
          ForEach(pinned) { row($0, now: now) }
        }
      }
      if !recents.isEmpty {
        Section("Recents") {
          ForEach(recents) { row($0, now: now) }
        }
      }
      if rows.isEmpty {
        Group {
          if store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView("No Sessions", systemImage: "bubble.left.and.bubble.right")
          } else {
            ContentUnavailableView.search(text: store.query)
          }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.interactively)
    .animation(Motion.layout.animation(reduceMotion: reducedMotion), value: rows.map(\.id))
    .accessibilityIdentifier("send-to-list")
  }

  private func row(_ row: SendToFeature.Row, now: Date) -> some View {
    let age = InboxSidebarRow.age(of: row.updatedAt, now: now)
    return Button {
      store.send(.sessionTapped(row.id))
    } label: {
      HStack(spacing: 12) {
        Group {
          if let project = row.project {
            ProjectIconTile(project: project, server: server, side: iconSide)
          } else {
            Image(systemName: "bubble.left")
              .font(.body)
              .foregroundStyle(.secondary)
          }
        }
        .frame(width: iconSide, height: iconSide)
        .accessibilityHidden(true)
        Text(row.title)
          .font(.body)
          .foregroundStyle(.primary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(age)
          .font(.footnote)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(row.title)
    .accessibilityValue([row.project?.name, age].compactMap { $0 }.joined(separator: ", "))
    .accessibilityHint("Moves what you shared to this session")
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("send-to-row-\(row.id)")
  }

  private var searchControl: some View {
    let isSearching = store.isSearching
    return GlassEffectContainer(spacing: 12) {
      HStack(spacing: 10) {
        searchCapsule(isSearching: isSearching)
        if isSearching {
          Button {
            endSearch()
          } label: {
            Image(systemName: "xmark")
              .font(.body.weight(.semibold))
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
              .foregroundStyle(.primary)
              .openCodeGlassCircle(Self.searchSize)
              .glassEffectID("cancel", in: glassNamespace)
              .glassEffectTransition(reducedMotion ? .materialize : .matchedGeometry)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Cancel Search")
          .accessibilityIdentifier("send-to-search-cancel")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .tint(.primary)
    .id(reducedMotion ? AnyHashable(isSearching) : AnyHashable("search"))
    .transition(.opacity)
  }

  private func searchCapsule(isSearching: Bool) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.body.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(isSearching ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        .frame(width: 20, height: Self.searchSize)
        .padding(.leading, isSearching ? 14 : (Self.searchSize - 20) / 2)
        .padding(.trailing, isSearching ? 0 : (Self.searchSize - 20) / 2)
        .accessibilityHidden(true)
      if isSearching {
        TextField("Search Sessions", text: $store.query)
          .font(.body)
          .focused($isSearchFocused)
          .submitLabel(.search)
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never)
          .padding(.trailing, 14)
          .frame(maxWidth: .infinity)
          .transition(.opacity)
          .accessibilityIdentifier("send-to-search-field")
      }
    }
    .frame(height: Self.searchSize)
    .clipShape(.capsule)
    .openCodeGlass(in: .capsule, interactive: true)
    .glassEffectID("search", in: glassNamespace)
    .glassEffectTransition(reducedMotion ? .materialize : .matchedGeometry)
    .openCodeTapTarget(minSize: Self.searchSize)
    .onTapGesture { beginSearch() }
    .accessibilityElement(children: isSearching ? .contain : .ignore)
    .accessibilityLabel(isSearching ? "" : "Search Sessions")
    .accessibilityAddTraits(isSearching ? [] : .isButton)
    .accessibilityAction { if !isSearching { beginSearch() } }
    .accessibilityIdentifier(isSearching ? "send-to-search-pill" : "send-to-search")
  }

  private func beginSearch() {
    guard !store.isSearching else {
      isSearchFocused = true
      return
    }
    store.send(.searchTapped, animation: Motion.panelOpen.animation(.enter, reduceMotion: reducedMotion))
    isSearchFocused = true
  }

  private func endSearch() {
    isSearchFocused = false
    store.send(.searchEnded, animation: Motion.panelOpen.animation(.exit, reduceMotion: reducedMotion))
  }
}

private struct SendToPreviewCard: View {
  let preview: SendToFeature.Preview
  let server: OpenCodeServer

  @ScaledMetric(relativeTo: .body) private var thumbnail: CGFloat = 56

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !preview.images.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            ForEach(preview.images) { image in
              CachedImage(
                id: image.id.uuidString,
                data: image.data,
                mediaHash: image.mediaHash,
                name: image.name,
                server: server,
                compact: true
              )
              .frame(width: thumbnail, height: thumbnail)
              .clipShape(.rect(cornerRadius: TranscriptMetrics.controlCornerRadius))
              .overlay {
                RoundedRectangle(cornerRadius: TranscriptMetrics.controlCornerRadius)
                  .strokeBorder(.quaternary, lineWidth: 0.5)
              }
            }
          }
        }
        .scrollIndicators(.hidden)
      }
      ForEach(preview.chips) { chip in
        Label(chip.title, systemImage: chip.systemImage)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      if !preview.text.isEmpty {
        Text(preview.text)
          .font(.callout)
          .foregroundStyle(.primary)
          .lineLimit(4)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilitySummary)
    .accessibilityIdentifier("send-to-preview")
  }

  private var accessibilitySummary: String {
    var parts: [String] = []
    if !preview.images.isEmpty {
      parts.append(preview.images.count == 1 ? "1 image" : "\(preview.images.count) images")
    }
    parts.append(contentsOf: preview.chips.map(\.title))
    if !preview.text.isEmpty { parts.append(preview.text) }
    return "What you shared: " + parts.joined(separator: ", ")
  }
}
