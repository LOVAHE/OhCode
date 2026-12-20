import Charts
import ComposableArchitecture
import SwiftUI

struct StorageSettingsRow: View {
  let home: StoreOf<HomeFeature>

  var body: some View {
    NavigationLink {
      StorageView(home: home)
    } label: {
      SettingsRow(SettingsPage.storage.rawValue, symbol: "internaldrive.fill", color: .gray)
    }
    .accessibilityIdentifier("settings-storage")
  }
}

struct StorageView: View {
  let home: StoreOf<HomeFeature>
  @State private var storeSlot = MadeOnce<StoreOf<StorageFeature>>()
  @State private var limitIndex: Double?

  private var store: StoreOf<StorageFeature> {
    storeSlot.make {
      Store(initialState: StorageFeature.State()) {
        StorageFeature(openDrafts: { [home] in
          var keys = Set<ComposerDraftKey>()
          if let detail = home.sessionDetail {
            keys.insert(ComposerDraftKey(serverID: detail.server.persistenceID, sessionID: detail.session?.id))
          }
          for child in home.subagentStack {
            keys.insert(ComposerDraftKey(serverID: child.server.persistenceID, sessionID: child.session?.id))
          }
          if let catchUp = home.catchUp {
            keys.insert(ComposerDraftKey(serverID: home.server.persistenceID, sessionID: catchUp.composerTargetSessionID))
          }
          return keys
        })
      }
    }
  }

  var body: some View {
    List {
      usageSection
      categoriesSection
      clearSection
      autoRemoveSection
      cacheLimitSection
      StorageBreakdownSection(store: store)
    }
    .listSectionSpacing(.compact)
    .navigationTitle("Storage")
    .screenName("Settings › Storage")
    .navigationBarTitleDisplayMode(.inline)
    .task { await store.send(.task).finish() }
  }


  private var usageSection: some View {
    Section {
      VStack(spacing: 16) {
        StorageDonut(report: store.report)
          .frame(height: 200)
        if let report = store.report {
          VStack(alignment: .leading, spacing: 6) {
            if let disk = report.diskUsage {
              StorageDiskBar(disk: disk)
            }
            if let free = report.freeDiskBytes, free > 0 {
              let share = min(1, Double(report.total) / Double(free))
              Text("OhCode uses \(StorageFormat.percent(share)) of your free disk space")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      .padding(.vertical, 8)
    }
  }


  private var categoriesSection: some View {
    Section {
      ForEach(StorageCategory.allCases) { category in
        StorageCategoryRow(
          category: category,
          bytes: store.report?.bytes(category),
          total: store.report?.total ?? 0,
          isSelected: store.selectedCategories.contains(category)
        ) {
          store.send(.categoryToggled(category))
        }
        .id(category.id)
      }
    } footer: {
      Text("Sessions, images and files download again from your server. Open drafts, pending messages and their attachments are kept. Other includes these items, session settings, Home and usage data, active recordings, temporary files and system caches. It can’t be cleared here.")
    }
  }

  private var clearSection: some View {
    Section {
      Button {
        store.send(.clearSelectedTapped)
      } label: {
        Group {
          if store.isClearing {
            ProgressView()
          } else {
            let title = SettingsField.clearSelected.rawValue
            Text(store.selectedBytes > 0 ? "\(title) (\(StorageFormat.bytes(store.selectedBytes)))" : title)
          }
        }
        .frame(maxWidth: .infinity)
      }
      .openCodePrimaryButton()
      .disabled(store.selectedBytes == 0 || store.isClearing || store.isMeasuring)
      .confirmationDialog(
        confirmationTitle,
        isPresented: Binding(
          get: { store.confirmation != nil },
          set: { if !$0 { store.send(.confirmationDismissed) } }
        ),
        titleVisibility: .visible
      ) {
        Button(confirmationAction, role: .destructive) { store.send(.confirmed) }
      } message: {
        Text("They stay on your server and download again when you open them.")
      }
      .listRowInsets(EdgeInsets())
      .listRowBackground(Color.clear)
      .accessibilityIdentifier("storage-clear-selected")
      .id(SettingsField.clearSelected.rawValue)
    }
  }


  private var autoRemoveSection: some View {
    Section {
      ForEach(StorageCategory.autoRemovable) { category in
        SettingsMenuRow(
          category.title,
          value: store.state.autoRemove(category).title,
          selection: Binding(
            get: { store.state.autoRemove(category) },
            set: { store.send(.autoRemoveChanged(category, $0)) }
          )
        ) {
          ForEach(StorageAutoRemove.allCases) { choice in
            Text(choice.title).tag(choice)
          }
        }
        .id("remove-\(category.id)")
      }
    } header: {
      Text("Auto-Remove")
    } footer: {
      Text("Removes what you haven’t opened for this long.")
    }
  }

  private var cacheLimitSection: some View {
    Section {
      VStack(alignment: .leading, spacing: 10) {
        LabeledContent(SettingsField.cacheLimit.rawValue, value: shownLimit.title)
        Slider(
          value: Binding(
            get: { limitIndex ?? Double(StorageCacheLimit.allCases.firstIndex(of: store.cacheLimit) ?? 0) },
            set: { limitIndex = $0 }
          ),
          in: 0...Double(StorageCacheLimit.allCases.count - 1),
          step: 1
        ) {
          Text("Maximum Cache Size")
        } minimumValueLabel: {
          Text(StorageCacheLimit.allCases[0].title).font(.caption)
        } maximumValueLabel: {
          Text(StorageCacheLimit.allCases[StorageCacheLimit.allCases.count - 1].title).font(.caption)
        } onEditingChanged: { editing in
          guard !editing, let index = limitIndex else { return }
          limitIndex = nil
          store.send(.cacheLimitChanged(StorageCacheLimit.allCases[Int(index.rounded())]))
        }
        .accessibilityValue(shownLimit.title)
      }
      .padding(.vertical, 4)
      .id(SettingsField.cacheLimit.rawValue)
    } footer: {
      Text("When images, files and conversations take more than this, the ones you opened longest ago are removed first. Drafts and diagnostics never are.")
    }
  }

  private var shownLimit: StorageCacheLimit {
    limitIndex.map { StorageCacheLimit.allCases[Int($0.rounded())] } ?? store.cacheLimit
  }


  private var confirmationTitle: String {
    switch store.confirmation {
    case let .clearSelected(categories, _):
      categories.count == 1 ? "Clear \(categories.first?.title ?? "")?" : "Clear \(categories.count) Categories?"
    case nil:
      ""
    }
  }

  private var confirmationAction: String {
    switch store.confirmation {
    case let .clearSelected(_, bytes): "Clear \(StorageFormat.bytes(bytes))"
    case nil: "Clear"
    }
  }
}

private struct StorageDiskBar: View {
  let disk: StorageReport.DiskUsage

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let scale = width / CGFloat(disk.capacity)
      let appWidth = min(width, max(disk.app > 0 ? 3 : 0, CGFloat(disk.app) * scale))
      HStack(spacing: 0) {
        Color.accentColor.frame(width: appWidth)
        Color.gray.frame(width: max(0, CGFloat(disk.used) * scale - appWidth))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(.systemFill))
      .clipShape(.capsule)
    }
    .frame(height: 8)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("iPhone Storage")
    .accessibilityValue("OhCode \(StorageFormat.bytes(disk.app)), other used space \(StorageFormat.bytes(disk.used - disk.app)), free space \(StorageFormat.bytes(disk.capacity - disk.used))")
  }
}

struct StorageCategoryRow: View {
  let category: StorageCategory
  let bytes: Int64?
  let total: Int64
  let isSelected: Bool
  let onToggle: () -> Void

  var body: some View {
    Group {
      if category.isClearable {
        Button(action: onToggle) { label }
          .buttonStyle(.plain)
          .accessibilityAddTraits(isSelected ? [.isSelected] : [])
          .accessibilityHint("Includes it in Clear Selected")
      } else {
        label
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("storage-category-\(category.rawValue)")
  }

  private var label: some View {
    HStack(spacing: 12) {
      Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        .font(.title3)
        .foregroundStyle(isSelected ? AnyShapeStyle(category.color) : AnyShapeStyle(.tertiary))
        .opacity(category.isClearable ? 1 : 0)
        .accessibilityHidden(true)
      SettingsIcon(symbol: category.symbol, color: category.color)
      Text(category.title)
        .foregroundStyle(.primary)
      Spacer(minLength: 8)
      if let bytes {
        VStack(alignment: .trailing, spacing: 2) {
          Text(StorageFormat.bytes(bytes))
            .foregroundStyle(.secondary)
            .monospacedDigit()
          if total > 0 {
            Text(StorageFormat.percent(Double(bytes) / Double(total)))
              .font(.caption)
              .foregroundStyle(.tertiary)
              .monospacedDigit()
          }
        }
      } else {
        ProgressView()
      }
    }
    .contentShape(.rect)
  }
}

struct StorageDonut: View {
  let report: StorageReport?

  var body: some View {
    let slices = StorageCategory.allCases.compactMap { category -> (StorageCategory, Int64)? in
      let bytes = report?.bytes(category) ?? 0
      return bytes > 0 ? (category, bytes) : nil
    }
    Chart {
      if slices.isEmpty {
        SectorMark(angle: .value("Bytes", 1.0), innerRadius: .ratio(0.72), angularInset: 1)
          .foregroundStyle(Color(.systemFill))
      } else {
        ForEach(slices, id: \.0) { category, bytes in
          SectorMark(angle: .value("Bytes", Double(bytes)), innerRadius: .ratio(0.72), angularInset: 1.5)
            .cornerRadius(3)
            .foregroundStyle(category.color)
        }
      }
    }
    .chartLegend(.hidden)
    .chartBackground { _ in
      VStack(spacing: 2) {
        if let report {
          Text(StorageFormat.bytes(report.total))
            .font(.title2.weight(.semibold))
            .monospacedDigit()
          Text("on this iPhone")
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else {
          ProgressView()
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Storage used")
    .accessibilityValue(report.map { StorageFormat.bytes($0.total) } ?? "Measuring")
  }
}

nonisolated enum StorageFormat {
  static func bytes(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
  }

  static func percent(_ share: Double) -> String {
    guard share > 0 else { return 0.0.formatted(.percent.precision(.fractionLength(0))) }
    if share < 0.01 { return "<" + 0.01.formatted(.percent.precision(.fractionLength(0))) }
    return share.formatted(.percent.precision(.fractionLength(0)))
  }
}

extension StorageCategory {
  var color: Color {
    switch self {
    case .images: .blue
    case .files: .orange
    case .conversations: .green
    case .linkPreviews: .teal
    case .drafts: .purple
    case .diagnostics: .indigo
    case .other: .gray
    }
  }

  var symbol: String {
    switch self {
    case .images: "photo.fill"
    case .files: "doc.fill"
    case .conversations: "bubble.left.and.bubble.right.fill"
    case .linkPreviews: "link"
    case .drafts: "square.and.pencil"
    case .diagnostics: "stethoscope"
    case .other: "ellipsis"
    }
  }
}
