import SwiftUI
import UIKit

/// What the drawer's collection view shows, built from Home's state in one
/// pass. Cells get these values, never a store.
nonisolated enum DrawerListSection: Hashable, Sendable {
  case top, pinned, recents
}

nonisolated enum DrawerListItem: Hashable, Sendable {
  case catchUp
  case deletionError
  case header(DrawerSectionHeaderKind)
  case session(String)
  case empty
  /// Under the last row while more sessions can be read (`DrawerListFooter`).
  case footer
  /// After every row is read: opens the Archived page.
  case archived
  /// Server Flow: a row's place while the server picked answers.
  case ghost(Int)
  /// Server Flow: a switch went back on its own.
  case serverNote

  nonisolated var isSession: Bool {
    if case .session = self { return true }
    return false
  }

  nonisolated var isGhost: Bool {
    if case .ghost = self { return true }
    return false
  }
}

/// How a drawer list snapshot update transitions on screen.
nonisolated enum DrawerListTransition: Equatable, Sendable {
  /// Snap the snapshot in place (`animatingDifferences: false`).
  case none
  /// Title Leads server swap (`swapRows(from:snapshot)`).
  case serverSwap
  /// Server arrival or ghost-to-live cross-fade (`Motion.swap.crossDissolve`).
  case swapCrossDissolve
  /// Reduce Motion structural cross-fade (`Motion.reduced.crossDissolve`).
  case reducedCrossDissolve
  /// Smooth structural reorder, insert, or delete (`Motion.layout.animate`).
  case animate
}

/// The structural slice of `DrawerListModel` used to pick a `DrawerListTransition`.
nonisolated struct DrawerListStructure: Equatable, Sendable {
  var sections: [DrawerListSection: [DrawerListItem]] = [:]
  var serverID = ""
  var search = ""
  var footer: DrawerListFooter?
}

/// One session row, compared to decide which cells to reconfigure.
struct DrawerListRow: Equatable {
  var session: OpenCodeSession
  var isPinnedSection: Bool
  var selected: Bool
  var indicator: HomeFeature.State.Indicator
  var muted: Bool
  /// Hidden from the list; it shows only in search results.
  var hidden = false
  var unread: Bool
  var isLifted: Bool
  var time: String
  var project: OpenCodeProject?
  var server: OpenCodeServer
  var reducedMotion: Bool
  var increasedContrast: Bool
  var style: DrawerListStyle
  var groupedTitle: String? = nil
  var snippet: SessionContentSnippet? = nil
  var matchCount = 0
  var deletedOnServer = false

  var title: String { groupedTitle ?? session.title }

  var accessibilityValue: String {
    var parts: [String] = []
    if deletedOnServer { parts.append("Deleted on server") }
    if let snippet {
      parts.append(snippet.text)
      if matchCount > 1 { parts.append("\(matchCount) matches") }
    }
    if isPinnedSection { parts.append("Pinned") }
    if muted { parts.append("Muted") }
    if hidden { parts.append("Hidden") }
    let status = switch indicator {
    case .attention: "Needs your input"
    case .running: "Working"
    case .unread: "Unread"
    case .none: ""
    }
    if !status.isEmpty { parts.append(status) }
    if !time.isEmpty { parts.append(time) }
    return parts.joined(separator: ", ")
  }
}

struct DrawerProjectHeader: Equatable {
  var title: String
  var colorKey: String?
  var collapsed = false
  var hiddenCount = 0

  var tint: UIColor? { Self.tint(for: colorKey) }

  static func tint(for colorKey: String?) -> UIColor? {
    switch colorKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "orange": .systemOrange
    case "yellow": .systemYellow
    case "green", "lime": .systemGreen
    case "mint": .systemMint
    case "cyan": .systemCyan
    case "teal": .systemTeal
    case "blue": .systemBlue
    case "indigo": .systemIndigo
    case "purple": .systemPurple
    case "pink": .systemPink
    case "red": .systemRed
    case "brown": .systemBrown
    default: nil
    }
  }
}

enum DrawerProjectCollapse {
  static let defaultsKey = "drawer.collapsedProjects"

  static func projects(server: String, defaults: UserDefaults = .standard) -> Set<String> {
    let prefix = server + "|"
    let stored = defaults.stringArray(forKey: defaultsKey) ?? []
    return Set(stored.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil })
  }

  static func set(_ project: String, collapsed: Bool, server: String, defaults: UserDefaults = .standard) {
    let key = server + "|" + project
    var stored = (defaults.stringArray(forKey: defaultsKey) ?? []).filter { $0 != key }
    if collapsed { stored.append(key) }
    defaults.set(stored, forKey: defaultsKey)
  }
}

struct DrawerProjectDragLayout: Equatable {
  var recentIDs: [String]
  var insertionIndex: Int
  var anchors: [String: Int]
  var draggedGroup: String?
}

/// A session row's tunables.
struct DrawerRowStyleSnapshot: Equatable {
  var rowGap: CGFloat = DrawerTunables.rowGap.value
  var selection: DrawerSelectionStyle = DrawerTunables.selection.value
  var selectionOpacity: Double = DrawerTunables.selectionOpacity.value
  var projectIconGap: CGFloat = DrawerTunables.projectIconGap.value
  var projectIconSize: CGFloat = DrawerTunables.projectIconSize.value
  var projectTile = DrawerProjectTileStyle()
  var rowFont: DrawerTextStyle = DrawerTunables.rowFont.value
  var titleFade: CGFloat = DrawerTunables.titleFade.value
  var statusGap: CGFloat = DrawerTunables.statusGap.value
  var revealFadeRamp: CGFloat = DrawerTunables.revealFadeRamp.value
  /// Multiple Windows (iPad): rows drag out into windows of their own.
  var opensWindows: Bool = SceneWindows.isSupported
}

/// Every tunable the list draws with, snapshotted once per update so cells
/// never read `TuningStore` while scrolling.
struct DrawerListStyle: Equatable {
  var row = DrawerRowStyleSnapshot()
  var rowHeight = DrawerMetrics.rowHeight
  var rowEdge = DrawerMetrics.rowEdge
  var textInset = DrawerMetrics.textInset
  var trailingInset = DrawerMetrics.trailingInset
  var cornerRadius = DrawerMetrics.rowCornerRadius
  var unreadWeight = DrawerTunables.unreadWeight.value
  var readWeight = DrawerTunables.readWeight.value
  var readOpacity = DrawerTunables.readOpacity.value
  var unreadTone = DrawerTunables.unreadTone.value
  var sectionBreak = DrawerTunables.sectionBreak.value
  var sectionAbove = DrawerTunables.sectionAbove.value
  var sectionHeight = DrawerTunables.sectionHeight.value
  var sectionBelow = DrawerTunables.sectionBelow.value
  var sectionGap = DrawerTunables.sectionGap.value
  var sectionFont = DrawerTunables.sectionFont.value
  var sectionTone = DrawerTunables.sectionTone.value
  var headerWeight = DrawerTunables.headerWeight.value
  var headerCase = DrawerTunables.headerCase.value
  var headerTracking = DrawerTunables.headerTracking.value
  var shortcutsTop = DrawerTunables.shortcutsTop.value
  var shortcutsBelow = DrawerTunables.shortcutsBelow.value
}

/// What the list shows besides its rows.
struct DrawerListShortcuts: Equatable {
  var catchUpCount = 0
  /// Catch Up just finished with nothing left: the row reads All Caught Up.
  /// The finish's identity (`CatchUpFeature.State.finishes`), played once.
  var catchUpFinish: Int?
  var canMarkAllRead = false
  var catchUpMounted = false

  var catchUpFinished: Bool { catchUpFinish != nil }
  var showsCatchUp: Bool { catchUpCount > 0 || catchUpFinished }
}

struct DrawerListModel: Equatable {
  var sections: [DrawerListSection: [DrawerListItem]] = [:]
  var rows: [String: DrawerListRow] = [:]
  var headerFollows: [DrawerSectionHeaderKind: Bool] = [:]
  var projectHeaders: [String: DrawerProjectHeader] = [:]
  var sessionGroups: [String: String] = [:]
  var shortcuts = DrawerListShortcuts()
  /// A failed Delete or Archive, above the sections.
  var deletionError: String?
  var serverNote: ServerSwitchNote?
  var search = ""
  var footer: DrawerListFooter?
  /// Page answers read: each one checks the footer again.
  var pagesRead = 0
  var serverID = ""
  var reducedMotion = false
  var style = DrawerListStyle()

  nonisolated static let order: [DrawerListSection] = [.top, .pinned, .recents]
  static let ghostCount = 5

  var transitionStructure: DrawerListStructure {
    DrawerListStructure(sections: sections, serverID: serverID, search: search, footer: footer)
  }
}

/// What the list needs from `HomeView` beyond Home's state: its view-local
/// values (selection, environment, insets), compared before any work.
struct DrawerListInputs: Equatable {
  var selectedSessionID: String?
  var reducedMotion: Bool
  var increasedContrast: Bool
  var isDrawerVisible: Bool
  /// Hides the system's bottom soft edge (`DrawerFooterBackdrop` draws one).
  var customBottom: Bool
  var hardBottomEdge: Bool
  /// Room under the title and above New Session and Settings, beyond the
  /// safe area the header and controls take.
  var topGap: CGFloat
  var bottomGap: CGFloat
  /// How far the footer's glass controls rise above `.safeAreaBar`
  /// (`drawerControlsReach`). Added to `safeArea.bottom` so the list turns
  /// away touches across the buttons' entire height, not just their lower half.
  var footerReach: CGFloat = 0
  var style: DrawerListStyle
  /// Bumped as Catch Up hands back to the drawer: VoiceOver lands on its row.
  var catchUpFocusRequests = 0
  /// Server Flow: the server the drawer shows, which may still be connecting.
  var serverSwap: ServerSwapTarget?
  var listsArchived = true
}

/// What the list does that only `HomeView` can: its navigation and menus.
struct DrawerListActions {
  var select: (String) -> Void
  var menu: (OpenCodeSession, Bool) -> UIMenu
  var openCatchUp: () -> Void
  /// A tap in the footer band that `DrawerListCollectionView` turned away and
  /// that reached the list's container view instead of the SwiftUI buttons:
  /// `x` from the leading edge (flipped in RTL), `y` up from the list's bottom.
  var footerTapped: (CGPoint) -> Void = { _ in }
}

/// Which footer control sits at a drawer-relative point (`x` from the leading
/// edge, `y` up from the drawer's bottom edge). Used when a tap in the footer
/// band reaches `DrawerListController.view` rather than the SwiftUI buttons.
enum DrawerFooterHitTarget: Equatable {
  case newSession
  case settings

  static func target(
    at point: CGPoint,
    drawerWidth: CGFloat,
    rowEdge: CGFloat,
    rowBottom: CGFloat,
    controlsHeight: CGFloat,
    newSessionWidth: CGFloat,
    trailingSlotWidth: CGFloat
  ) -> DrawerFooterHitTarget? {
    guard point.y >= rowBottom, point.y <= rowBottom + controlsHeight else { return nil }
    if newSessionWidth > 0, point.x >= rowEdge, point.x <= rowEdge + newSessionWidth {
      return .newSession
    }
    let settingsMaxX = drawerWidth - rowEdge
    let settingsMinX = settingsMaxX - trailingSlotWidth
    if point.x >= settingsMinX, point.x <= settingsMaxX {
      return .settings
    }
    return nil
  }
}

extension DrawerListModel {
  /// Home's state as the drawer shows it: shortcuts, then Pinned and Recents
  /// with their headers.
  @MainActor
  static func build(
    state: HomeFeature.State,
    inputs: DrawerListInputs,
    liftedID: String?,
    catchUpMounted: Bool,
    collapsedProjects: Set<String> = [],
    projectColors: [String: String] = [:]
  ) -> DrawerListModel {
    var model = DrawerListModel()
    let style = inputs.style
    model.style = style
    model.reducedMotion = inputs.reducedMotion
    model.search = state.search
    model.serverID = state.server.persistenceID
    model.deletionError = state.deletionError ?? state.archiveStatus.archiveError
    if let swap = inputs.serverSwap {
      model.serverID = swap.id
      if swap.isConnecting {
        // Ghost rows hold the other server's place until it answers.
        model.headerFollows[.recents] = false
        model.sections = [.top: [], .pinned: [], .recents: [.header(.recents)] + (0..<ghostCount).map(DrawerListItem.ghost)]
        return model
      }
      model.serverNote = state.serverSwitchNote
    }
    let status = state.statusSnapshot()
    let archiving = state.archiveStatus.archivedIDs
    let catchUpSessions = state.sessions.filter { !archiving.contains($0.id) && status.needsCatchUp($0) }
    let catchUpCount = catchUpSessions.count
    var shortcuts = DrawerListShortcuts()
    shortcuts.catchUpCount = catchUpCount
    if state.catchUpState.justFinished, catchUpCount == 0 {
      shortcuts.catchUpFinish = state.catchUpState.finishes
    }
    shortcuts.canMarkAllRead = catchUpSessions.contains { status.indicator(for: $0) == .unread }
    if state.search.isEmpty {
      shortcuts.catchUpMounted = catchUpMounted
    }
    model.shortcuts = shortcuts
    let showsShortcuts = shortcuts.catchUpMounted

    var top: [DrawerListItem] = []
    if model.serverNote != nil, state.search.isEmpty { top.append(.serverNote) }
    if shortcuts.catchUpMounted { top.append(.catchUp) }
    if model.deletionError != nil { top.append(.deletionError) }

    // Once per build, not per row: the sessions, the projects by ID and
    // folder, and today.
    let results = state.drawerResults
    let (pinned, recents) = (results.pinned, results.recents)
    let projects = OpenCodeProject.Lookup(state.projects, colors: projectColors)
    let day = DrawerTimestamp.Day(now: .now)
    let hiddenIDs = state.hiddenSessionIDs
    let listedIDs: Set<String> = results.contentHits.isEmpty ? [] : Set(state.sessions.map(\.id))
    func row(_ session: OpenCodeSession, pinned: Bool, groupedTitle: String? = nil) -> DrawerListRow {
      // Every row has a project: a session in the home folder or at the
      // server's root gets one derived from its directory, so its tile is
      // stable from the first frame.
      let project = projects.resolved(for: session)
      let hit = results.contentHits[session.id]
      let deleted = hit?.deletedOnServer ?? false
      let unlisted = hit != nil && !listedIDs.contains(session.id)
      return DrawerListRow(
        session: session,
        isPinnedSection: pinned,
        selected: inputs.selectedSessionID == session.id,
        indicator: unlisted ? .none : status.indicator(for: session),
        muted: !unlisted && status.isMuted(session.id),
        hidden: !hiddenIDs.isEmpty && hiddenIDs.contains(session.id),
        unread: !unlisted && status.isUnread(session),
        isLifted: liftedID == session.id,
        time: day.text(for: session.updatedAt),
        project: project,
        server: state.server,
        reducedMotion: inputs.reducedMotion,
        increasedContrast: inputs.increasedContrast,
        style: style,
        groupedTitle: groupedTitle,
        snippet: hit?.snippet,
        matchCount: hit?.matchCount ?? 0,
        deletedOnServer: deleted
      )
    }

    func header(_ kind: DrawerSectionHeaderKind, follows: Bool) -> [DrawerListItem] {
      model.headerFollows[kind] = follows
      return style.sectionBreak == .header || follows ? [.header(kind)] : []
    }

    var pinnedItems: [DrawerListItem] = []
    if !pinned.isEmpty {
      pinnedItems = header(.pinned, follows: showsShortcuts)
      for session in pinned {
        model.rows[session.id] = row(session, pinned: true)
        pinnedItems.append(.session(session.id))
      }
    }
    var recentItems: [DrawerListItem] = []
    if !recents.isEmpty {
      recentItems = header(.recents, follows: !pinned.isEmpty || showsShortcuts)
      let unique = recents.filter { model.rows[$0.id] == nil }
      if state.search.isEmpty, let groups = projectGroups(unique, projects: projects) {
        for group in groups {
          let collapsed = collapsedProjects.contains(group.key)
          var header = group.header
          header.collapsed = collapsed
          recentItems.append(.header(.project(group.key)))
          for session in group.sessions where model.rows[session.id] == nil {
            model.sessionGroups[session.id] = group.key
            guard !collapsed || inputs.selectedSessionID == session.id else {
              header.hiddenCount += 1
              continue
            }
            let title = strippedTitle(session.title, names: group.names)
            model.rows[session.id] = row(session, pinned: false, groupedTitle: title)
            recentItems.append(.session(session.id))
          }
          model.projectHeaders[group.key] = header
        }
        for session in pinned {
          model.sessionGroups[session.id] = projects.resolved(for: session).id
        }
      } else {
        for session in unique where model.rows[session.id] == nil {
          model.rows[session.id] = row(session, pinned: false)
          recentItems.append(.session(session.id))
        }
      }
    } else if pinned.isEmpty && (!state.search.isEmpty || state.hasConnected || state.snapshotLoaded) && state.drawerListFooter == nil {
      recentItems = [.empty]
    }
    if let footer = state.drawerListFooter {
      model.footer = footer
      model.pagesRead = state.sessionPages.pagesRead
      recentItems.append(.footer)
    } else if inputs.listsArchived, state.search.isEmpty, state.hasConnected || state.snapshotLoaded, state.hasArchivedSessions {
      recentItems.append(.archived)
    }
    model.sections = [.top: top, .pinned: pinnedItems, .recents: recentItems]
    return model
  }

  struct ProjectGroup {
    var key: String
    var header: DrawerProjectHeader
    var names: [String]
    var sessions: [OpenCodeSession]
  }

  static func projectGroups(_ sessions: [OpenCodeSession], projects: OpenCodeProject.Lookup) -> [ProjectGroup]? {
    var groups: [ProjectGroup] = []
    var indices: [String: Int] = [:]
    for session in sessions {
      let project = projects.resolved(for: session)
      if let index = indices[project.id] {
        groups[index].sessions.append(session)
        continue
      }
      let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let folder = ProjectMark.folderName(fromPath: session.directory).trimmingCharacters(in: .whitespacesAndNewlines)
      let title = name.isEmpty ? folder : name
      guard !title.isEmpty else { return nil }
      var names = [title]
      if !folder.isEmpty, folder != title { names.append(folder) }
      indices[project.id] = groups.count
      groups.append(ProjectGroup(
        key: project.id,
        header: DrawerProjectHeader(title: title, colorKey: project.icon?.color),
        names: names,
        sessions: [session]
      ))
    }
    return groups.isEmpty ? nil : groups
  }

  static func strippedTitle(_ title: String, names: [String]) -> String? {
    guard title.hasPrefix("["), let close = title.firstIndex(of: "]") else { return nil }
    let name = title[title.index(after: title.startIndex)..<close].trimmingCharacters(in: .whitespaces)
    guard names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
    let rest = title[title.index(after: close)...]
    guard rest.hasPrefix(" ") else { return nil }
    let stripped = rest.trimmingCharacters(in: .whitespaces)
    return stripped.isEmpty ? nil : stripped
  }

  func projectDragLayout(placing id: String) -> DrawerProjectDragLayout? {
    guard !projectHeaders.isEmpty else { return nil }
    var recentIDs: [String] = []
    var anchors: [String: Int] = [:]
    for item in sections[.recents] ?? [] {
      switch item {
      case let .header(.project(key)): anchors[key] = recentIDs.count
      case let .session(sessionID): recentIDs.append(sessionID)
      default: break
      }
    }
    let group = sessionGroups[id]
    if let index = recentIDs.firstIndex(of: id) {
      return DrawerProjectDragLayout(recentIDs: recentIDs, insertionIndex: index, anchors: anchors, draggedGroup: group)
    }
    var insertion: Int?
    if let group, let updated = rows[id]?.session.updatedAt {
      var groupEnd: Int?
      for (index, other) in recentIDs.enumerated() where sessionGroups[other] == group {
        if let row = rows[other], row.session.updatedAt < updated {
          insertion = index
          break
        }
        groupEnd = index + 1
      }
      if insertion == nil, let groupEnd {
        insertion = groupEnd
      } else if insertion == nil {
        insertion = anchors.values.sorted().first { anchor in
          anchor < recentIDs.count && (rows[recentIDs[anchor]]?.session.updatedAt ?? .distantPast) < updated
        }
      }
    }
    return DrawerProjectDragLayout(
      recentIDs: recentIDs,
      insertionIndex: insertion ?? recentIDs.count,
      anchors: anchors,
      draggedGroup: group
    )
  }

  /// The inputs `DrawerShortcutMotion.sync` takes, derived from the built model.
  func shortcutInputs(isDrawerVisible: Bool) -> DrawerShortcutInputs {
    DrawerShortcutInputs(
      showsCatchUp: shortcuts.showsCatchUp,
      catchUpCount: shortcuts.catchUpCount,
      catchUpFinish: shortcuts.catchUpFinish,
      canMarkAllRead: shortcuts.canMarkAllRead,
      searchIsEmpty: search.isEmpty,
      serverID: serverID,
      isDrawerVisible: isDrawerVisible,
      reducedMotion: reducedMotion
    )
  }
}
