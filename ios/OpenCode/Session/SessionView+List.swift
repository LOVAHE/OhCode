import ComposableArchitecture
import SwiftUI

struct ComposerSendMenu<Label: View>: View {
  let isRunning: Bool
  let isListing: Bool
  let offersList: Bool
  let hasList: Bool
  let onSend: (SessionFeature.Action) -> Void
  @ViewBuilder let label: Label

  var body: some View {
    Menu {
      if isRunning {
        Button("Steer", systemImage: OpenCodeDelivery.steer.symbolName) { onSend(isListing ? .list(.sendDraftTapped) : .sendTapped) }
        Button("Queue", systemImage: OpenCodeDelivery.queue.symbolName) { onSend(.queueTapped) }
      } else if isListing {
        Button("Send Now", systemImage: "arrow.up") { onSend(.list(.sendDraftTapped)) }
      }
      if offersList {
        Button("Add to List", systemImage: "list.bullet") { onSend(.list(.addTapped)) }
      }
      if hasList {
        Button("Send All", systemImage: "paperplane") { onSend(.list(.sendAllTapped(withDraft: true))) }
      }
    } label: {
      label
    } primaryAction: {
      onSend(.sendTapped)
    }
    .menuOrder(.fixed)
  }
}

extension SessionView {
  static func listTitle(_ count: Int) -> String { "\(count) in List" }

  var listActivity: some View {
    let count = store.list.items.count
    return Button { showsList = true } label: {
      ComposerPillLabel(title: Self.listTitle(count), rolls: true) { Image(systemName: "list.bullet") }
    }
    .buttonStyle(.plain)
    .passesDragsToTranscript(scrollEdgeBridge)
    .animation(reducedMotion ? BackgroundWorkMotion.fade : BackgroundWorkMotion.resize, value: count)
    .coveredByBackgroundWork()
    .matchedTransitionSource(id: "message-list", in: queuedMessagesZoom)
    .accessibilityIdentifier("message-list")
    .accessibilityLabel(Self.listTitle(count))
    .transition(.asymmetric(
      insertion: .scale(scale: 0.92).combined(with: .opacity),
      removal: .move(edge: .top).combined(with: .opacity)
    ))
  }

  var listSheet: some View {
    QueuedMessagesSheet(
      messages: store.list.items.map(\.preview),
      server: store.server,
      onSendNow: { id in
        guard let id = UUID(uuidString: id) else { return }
        showsList = false
        store.send(.list(.itemSendTapped(id)))
      },
      onCopy: { store.send(.copyTextTapped($0)) },
      onEdit: { id in
        guard let id = UUID(uuidString: id) else { return }
        showsList = false
        store.send(.list(.itemEditTapped(id)))
      },
      onCancel: { id in
        guard let id = UUID(uuidString: id) else { return }
        store.send(.list(.itemRemoved(id)))
      },
      onClose: { showsList = false },
      title: Self.listTitle(store.list.items.count),
      onMove: { store.send(.list(.itemsMoved($0, $1))) },
      onSendAll: store.hasPendingRequests ? nil : {
        showsList = false
        store.send(.list(.sendAllTapped(withDraft: false)))
      }
    )
    .onChange(of: store.list.items.isEmpty) { _, isEmpty in
      if isEmpty { showsList = false }
    }
    .navigationTransition(.zoom(sourceID: "message-list", in: queuedMessagesZoom))
  }
}
