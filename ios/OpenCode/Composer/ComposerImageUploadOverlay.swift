import ComposableArchitecture
import SwiftUI

struct ComposerImageUploadOverlay: View {
  let store: StoreOf<SessionFeature>
  let id: UUID
  let byteCount: Int
  let cornerRadius: CGFloat

  var body: some View {
    switch store.imageUploads[id] {
    case .queued?, .uploading?:
      ZStack {
        Color.black.opacity(0.25)
        ProgressView(value: progress)
          .progressViewStyle(.circular)
          .tint(.white)
      }
      .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    case let .failed(message)?:
      Button {
        store.send(.composerAttachments(.imageRetryTapped(id)))
      } label: {
        ZStack {
          Color.black.opacity(0.45)
          Image(systemName: "arrow.clockwise")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white)
        }
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Retry uploading image")
      .accessibilityValue(message)
    case nil:
      EmptyView()
    }
  }

  private var progress: Double {
    guard byteCount > 0, let sent = store.imageUploadSent[id] else { return 0 }
    return min(1, Double(sent) / Double(byteCount))
  }
}
