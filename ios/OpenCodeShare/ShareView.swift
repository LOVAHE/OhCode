import SwiftUI

/// The share sheet while it hands what was shared to the app: a moment's
/// progress, then the app opens with it in the composer. Without a server
/// it asks to connect first.
struct ShareView: View {
  let model: ShareModel
  let onCancel: () -> Void
  let onDone: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    NavigationStack {
      ZStack {
        content
          .id(model.phase)
          .transition(ShareMotion.swapTransition(reduceMotion: reduceMotion))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .animation(ShareMotion.swap(.enter, reduceMotion: reduceMotion), value: model.phase)
      .navigationTitle("OhCode")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if model.phase == .continueManually {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done", action: onDone)
          }
        } else if model.phase != .opening {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", systemImage: "xmark", role: .cancel, action: onCancel)
          }
        }
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    if model.targets == nil {
      ContentUnavailableView(
        "Connect to a Server First",
        systemImage: "desktopcomputer",
        description: Text("Open OhCode and connect to your computer, then share again.")
      )
    } else {
      switch model.phase {
      case .loading, .opening:
        VStack(spacing: 12) {
          ProgressView()
          Text("Opening OhCode…")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      case .continueManually:
        ContentUnavailableView(
          "Saved for OhCode",
          systemImage: "checkmark.circle",
          description: Text("Open OhCode to continue.")
        )
      case .nothingToShare:
        ContentUnavailableView(
          "Couldn’t Add These Items",
          systemImage: "exclamationmark.triangle",
          description: Text("OhCode takes images, files, links and text.")
        )
      case .saveFailed:
        ContentUnavailableView(
          "Couldn’t Save for OhCode",
          systemImage: "exclamationmark.triangle",
          description: Text("Try again. If it keeps happening, free up some storage on this iPhone.")
        )
      }
    }
  }
}
