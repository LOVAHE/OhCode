import ComposableArchitecture
import SwiftUI

struct SessionTabReselect: Equatable {
  var tab: SessionTabBarTab?
  var count = 0

  mutating func request(_ tab: SessionTabBarTab) {
    self.tab = tab
    count += 1
  }
}

extension SettingsNavigator {
  static func tabPage() -> SettingsNavigator {
    let navigator = SettingsNavigator()
    navigator.swipeCloses = false
    return navigator
  }
}

struct TabPageSessionsButton: View {
  let sidebarShown: Bool?
  let badge: DrawerBadge?
  let action: () -> Void

  var body: some View {
    let size = HeaderBlurTunables.buttonSize.value
    if sidebarShown != nil {
      Button(action: action) {
        Image(systemName: "sidebar.left")
          .font(.body.weight(.semibold))
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .foregroundStyle(.primary)
          .openCodeGlassCircle(size)
          .overlay(alignment: .topTrailing) { DrawerBadgeDot(badge: badge) }
      }
      .buttonStyle(.plain)
      .accessibilityLabel(sidebarShown == true ? "Hide sidebar" : "Show sidebar")
    } else {
      DrawerButton(badge: badge, notice: nil, maxWidth: size, size: size, onOpenSessions: action, onNoticeTapped: { _ in })
    }
  }
}

extension View {
  func tabPageRoot(navigator: SettingsNavigator, sessionsButton: TabPageSessionsButton) -> some View {
    toolbar {
      ToolbarItem(placement: .topBarLeading) {
        sessionsButton
      }
      .sharedBackgroundVisibility(.hidden)
    }
    .background { SettingsNavigationReader(navigator: navigator).frame(width: 0, height: 0) }
  }

  func tabPageRoot(navigator: SettingsNavigator, sidebarShown: Bool?, onOpenSessions: @escaping () -> Void) -> some View {
    tabPageRoot(
      navigator: navigator,
      sessionsButton: TabPageSessionsButton(sidebarShown: sidebarShown, badge: nil, action: onOpenSessions)
    )
  }
}

private struct SessionSearchRow: Identifiable {
  var id: String
  var title: String
  var detail: String?
}

struct SessionSearchResults: View {
  let store: StoreOf<HomeFeature>
  let scope: SessionSearchScope
  let sessionsButton: TabPageSessionsButton
  let onOpen: (String) -> Void

  private static let recentLimit = 30

  var body: some View {
    NavigationStack {
      results
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            sessionsButton
          }
          .sharedBackgroundVisibility(.hidden)
        }
    }
    .screenName("Search")
  }

  private var query: String { store.search.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var rows: [SessionSearchRow] {
    switch scope {
    case .sessions:
      let sessions = store.visibleSessions.sorted { $0.updatedAt > $1.updatedAt }
      let shown = query.isEmpty ? Array(sessions.prefix(Self.recentLimit)) : sessions
      return shown.map { SessionSearchRow(id: $0.id, title: $0.title, detail: nil) }
    case .messages:
      guard !query.isEmpty else { return [] }
      return store.contentSearchResults.map {
        SessionSearchRow(id: $0.session.id, title: $0.session.title, detail: $0.snippet?.text)
      }
    case .projects:
      guard !query.isEmpty else { return [] }
      let projects = store.projects
      return store.sessions
        .filter { $0.parentID == nil && !$0.isArchived }
        .sorted { $0.updatedAt > $1.updatedAt }
        .compactMap { session in
          guard let project = SessionListContext.project(for: session, in: projects),
                project.name.localizedCaseInsensitiveContains(query)
                  || project.directory.localizedCaseInsensitiveContains(query) else { return nil }
          return SessionSearchRow(id: session.id, title: session.title, detail: project.name)
        }
    }
  }

  private var results: some View {
    let rows = rows
    return List(rows) { row in
      Button {
        onOpen(row.id)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(row.title)
            .foregroundStyle(.primary)
            .lineLimit(1)
          if let detail = row.detail {
            Text(detail)
              .font(.footnote)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .listRowBackground(Color.clear)
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.immediately)
    .background(ThemePalette.canvas.ignoresSafeArea())
    .overlay {
      if rows.isEmpty {
        if query.isEmpty {
          Text(scope == .messages ? "Search the messages on this iPhone" : "Search your projects")
            .foregroundStyle(.secondary)
        } else {
          ContentUnavailableView.search(text: query)
        }
      }
    }
  }
}
