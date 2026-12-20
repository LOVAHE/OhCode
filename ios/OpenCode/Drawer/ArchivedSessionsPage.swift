import ComposableArchitecture
import SwiftUI

/// The drawer's session list in a navigation stack whose root hides its
/// bar, so the Archived row pushes the Archived page over the whole
/// drawer, header and controls included. The stack's
/// state is Home's (`ArchivedSessions.isShown`).
struct DrawerNavigation<Root: View>: View {
  let store: StoreOf<HomeFeature>
  let selectedSessionID: String?
  let select: (String) -> Void
  @ViewBuilder let root: Root

  var body: some View {
    NavigationStack {
      root
        .toolbar(.hidden, for: .navigationBar)
        .containerBackground(ThemePalette.canvas, for: .navigation)
        .navigationDestination(
          isPresented: Binding(
            get: { store.archiveStatus.archived.isShown },
            set: { store.send(.archive(.archived(.pageShown($0)))) }
          )
        ) {
          ArchivedSessionsPage(store: store, selectedSessionID: selectedSessionID, select: select)
        }
    }
  }
}

/// The Archived page: the server's archived sessions, newest first, with
/// Search Archived (the server searches past what's loaded, as on desktop).
/// A tap opens one; swiping is Unarchive (all the way) or Delete, which
/// asks first. More load as the last row shows.
struct ArchivedSessionsPage: View {
  let store: StoreOf<HomeFeature>
  let selectedSessionID: String?
  let select: (String) -> Void
  @FocusState private var isSearchFocused: Bool

  var body: some View {
    let rows = store.state.archivedSessionRows()
    let archived = store.archiveStatus.archived
    let error = store.archiveStatus.archiveError ?? store.deletionError
    TimelineView(.everyMinute) { context in
      List {
        if let error {
          Text(error)
            .font(.footnote)
            .foregroundStyle(.red)
            .listRowBackground(Color.clear)
        }
        ForEach(rows) { row in
          Button {
            store.send(.archive(.archived(.rowTapped(sessionID: row.id))))
            select(row.id)
          } label: {
            ArchivedSessionRowView(row: row, now: context.date, server: store.server)
          }
          .listRowBackground(row.id == selectedSessionID ? Color.primary.opacity(0.08) : Color.clear)
          .swipeActions(edge: .trailing) {
            Button("Unarchive", systemImage: "tray.and.arrow.down") {
              store.send(.archive(.archived(.unarchiveSwiped(sessionID: row.id))))
            }
            .tint(.indigo)
            Button("Delete", systemImage: "trash") {
              store.send(.archive(.archived(.deleteSwiped(sessionID: row.id))))
            }
            .tint(.red)
          }
          .accessibilityIdentifier("archived-row-\(row.id)")
        }
        if !rows.isEmpty, let footer = store.state.archivedFooter {
          ArchivedSessionsFooter(footer: footer, rowCount: rows.count) { action in
            store.send(.archive(.archived(action)))
          }
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .overlay {
        if rows.isEmpty {
          ArchivedSessionsEmpty(archived: archived) {
            store.send(.archive(.archived(.retryTapped)))
          }
        }
      }
    }
    .background(ThemePalette.canvas.ignoresSafeArea())
    .containerBackground(ThemePalette.canvas, for: .navigation)
    .navigationTitle("Archived")
    .navigationBarTitleDisplayMode(.inline)
    .searchable(
      text: Binding(
        get: { store.archiveStatus.archived.query },
        set: { store.send(.archive(.archived(.searchChanged($0)))) }
      ),
      placement: .navigationBarDrawer(displayMode: .always),
      prompt: "Search Archived"
    )
    .searchFocused($isSearchFocused)
    // Its keyboard belongs to the drawer, never the peeking session card.
    .onChange(of: isSearchFocused) { _, focused in DrawerKeyboardHold.setDrawerSearching(focused) }
    .onDisappear { if isSearchFocused { DrawerKeyboardHold.setDrawerSearching(false) } }
  }
}

/// Under the last row: a spinner that reads the next page as it shows (and
/// again after each page while it still shows), or Try Again after a failed one.
private struct ArchivedSessionsFooter: View {
  let footer: DrawerListFooter
  let rowCount: Int
  let send: (SessionArchiveFeature.ArchivedAction) -> Void

  var body: some View {
    Group {
      switch footer {
      case .loading:
        ProgressView()
          .frame(maxWidth: .infinity)
          .task(id: rowCount) { send(.loadMoreRequested) }
      case .failed:
        HStack {
          Text("Couldn’t load more archived sessions")
            .font(.footnote)
            .foregroundStyle(.secondary)
          Spacer(minLength: 8)
          Button("Try Again") { send(.retryTapped) }
            .buttonStyle(.borderless)
            .font(.footnote.weight(.semibold))
        }
      }
    }
    .listRowBackground(Color.clear)
    .listRowSeparator(.hidden)
  }
}

/// One archived session: its title and age, and its project beneath.
struct ArchivedSessionRowView: View {
  let row: ArchivedSessionRow
  let now: Date
  var server: OpenCodeServer? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline) {
        Text(row.title)
          .font(.body)
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 8)
        Text(SessionAge.short(of: row.updatedAt, now: now))
          .font(.footnote)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      if let project = row.project {
        HStack(spacing: 6) {
          if let server, let resolved = row.resolvedProject {
            ProjectIconTile(project: resolved, server: server, side: 16)
          }
          Text(project)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .padding(.vertical, 2)
    .contentShape(.rect)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(row.title)
    .accessibilityValue(accessibilityValue)
  }

  private var accessibilityValue: String {
    var parts: [String] = []
    if let project = row.project { parts.append(project) }
    parts.append(SessionAge.short(of: row.updatedAt, now: now))
    return parts.joined(separator: ", ")
  }
}

/// A session's age at a glance: “now”, “5m”, “3h”, “2d”, then the date.
nonisolated enum SessionAge {
  static func short(of date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
    let seconds = max(now.timeIntervalSince(date), 0)
    switch seconds {
    case ..<60: return String(localized: "now", locale: locale)
    case ..<3_600: return "\(Int(seconds / 60))m"
    case ..<86_400: return "\(Int(seconds / 3_600))h"
    case ..<604_800: return "\(Int(seconds / 86_400))d"
    default:
      var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
      style.locale = locale
      style.calendar = calendar
      style.timeZone = calendar.timeZone
      return date.formatted(style)
    }
  }
}

/// No rows: reading, a failed read with Try Again, nothing archived, or no
/// matches. A failed read never claims there's nothing.
private struct ArchivedSessionsEmpty: View {
  let archived: ArchivedSessions
  let retry: () -> Void

  var body: some View {
    let query = archived.trimmedQuery
    if query.isEmpty ? archived.sessions == nil && archived.page.failed : archived.search?.page.failed == true {
      ContentUnavailableView {
        Label("Couldn’t load archived sessions", systemImage: "exclamationmark.triangle")
      } actions: {
        Button("Try Again", action: retry)
      }
    } else if query.isEmpty ? archived.sessions == nil : archived.search?.page.isLoading == true {
      ProgressView()
    } else if query.isEmpty {
      ContentUnavailableView("No Archived Sessions", systemImage: "archivebox")
    } else {
      ContentUnavailableView.search(text: query)
    }
  }
}

extension HomeFeature.State {
  /// What the Archived page shows under its last row: a spinner while
  /// there's more to read, or Try Again.
  var archivedFooter: DrawerListFooter? {
    let archived = archiveStatus.archived
    if let search = archived.search {
      if search.page.failed { return .failed }
      return search.page.isLoading || search.page.next != nil ? .loading : nil
    }
    guard archived.trimmedQuery.isEmpty else { return nil }
    if archived.page.failed { return .failed }
    return archived.page.next != nil ? .loading : nil
  }
}
