import Foundation
import Sharing

nonisolated enum StorageCategory: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
  case images
  case files
  case conversations
  case linkPreviews
  case drafts
  case diagnostics
  case other

  var id: String { rawValue }

  var title: String {
    switch self {
    case .images: "Images"
    case .files: "Files"
    case .conversations: "Conversations"
    case .linkPreviews: "Link Previews & Icons"
    case .drafts: "Drafts & Attachments"
    case .diagnostics: "Diagnostics & Performance"
    case .other: "Other"
    }
  }

  static let autoRemovable: [Self] = [.images, .files, .conversations, .linkPreviews]

  static let limited: Set<Self> = [.images, .files, .conversations]

  static let clearedByDefault: Set<Self> = [.images, .files, .conversations, .linkPreviews]

  var isClearable: Bool { self != .other }

  var defaultAutoRemove: StorageAutoRemove {
    self == .conversations ? .never : .month
  }
}

nonisolated enum StorageAutoRemove: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
  case never
  case day
  case week
  case month

  var id: String { rawValue }

  var title: String {
    switch self {
    case .never: "Never"
    case .day: "1 Day"
    case .week: "1 Week"
    case .month: "1 Month"
    }
  }

  var interval: TimeInterval? {
    switch self {
    case .never: nil
    case .day: 86_400
    case .week: 7 * 86_400
    case .month: 30 * 86_400
    }
  }
}

nonisolated enum StorageCacheLimit: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
  case mb256
  case mb512
  case gb1
  case gb5
  case unlimited

  static let defaultValue = Self.gb1

  var id: String { rawValue }

  var bytes: Int64? {
    switch self {
    case .mb256: 256 * 1_024 * 1_024
    case .mb512: 512 * 1_024 * 1_024
    case .gb1: 1_024 * 1_024 * 1_024
    case .gb5: 5 * 1_024 * 1_024 * 1_024
    case .unlimited: nil
    }
  }

  var title: String {
    switch self {
    case .mb256: "256 MB"
    case .mb512: "512 MB"
    case .gb1: "1 GB"
    case .gb5: "5 GB"
    case .unlimited: "No Limit"
    }
  }
}

extension SharedKey where Self == AppStorageKey<StorageAutoRemove>.Default {
  nonisolated static func storageAutoRemove(_ category: StorageCategory) -> Self {
    Self[.appStorage("storage-auto-remove-\(category.rawValue)"), default: category.defaultAutoRemove]
  }
}

extension SharedKey where Self == AppStorageKey<StorageCacheLimit>.Default {
  nonisolated static var storageCacheLimit: Self {
    Self[.appStorage("storage-cache-limit"), default: StorageCacheLimit.defaultValue]
  }
}

extension SharedKey where Self == FileStorageKey<Set<StorageSessionKey>>.Default {
  nonisolated static var storageClearedSessions: Self {
    Self[
      .fileStorage(.applicationSupportDirectory
        .appending(component: "OpenCode", directoryHint: .isDirectory)
        .appending(component: "storage-cleared-sessions.json")),
      default: []
    ]
  }
}

nonisolated struct StoragePolicy: Equatable, Sendable {
  var autoRemove: [StorageCategory: StorageAutoRemove]
  var limit: StorageCacheLimit

  static func current() -> Self {
    var autoRemove: [StorageCategory: StorageAutoRemove] = [:]
    for category in StorageCategory.autoRemovable {
      @SharedReader(.storageAutoRemove(category)) var value
      autoRemove[category] = value
    }
    @SharedReader(.storageCacheLimit) var limit
    return Self(autoRemove: autoRemove, limit: limit)
  }

  func maximumAge(_ category: StorageCategory) -> TimeInterval? {
    (autoRemove[category] ?? category.defaultAutoRemove).interval
  }
}
