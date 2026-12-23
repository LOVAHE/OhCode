import SwiftUI

extension View {
  func screenName(_ name: String) -> some View {
    modifier(VisibleScreenTag(name: name))
  }
}

private struct VisibleScreenTag: ViewModifier {
  let name: String
  @Environment(\.isScreenHidden) private var isHidden
  @State private var token = UUID()

  func body(content: Content) -> some View {
    content
      .onAppear { if !isHidden { VisibleScreen.set(name, token: token, promote: true) } }
      .onChange(of: name) { _, name in if !isHidden { VisibleScreen.set(name, token: token, promote: false) } }
      .onChange(of: isHidden) { _, hidden in VisibleScreen.set(hidden ? nil : name, token: token, promote: !hidden) }
      .onDisappear { VisibleScreen.set(nil, token: token, promote: false) }
  }
}

extension EnvironmentValues {
  @Entry var isScreenHidden = false
}

/// The screen `.screenName` names on top now, for the voice delegator's
/// screenshots: the most recently shown one still visible.
@MainActor
enum VisibleScreen {
  private static var screens: [(token: UUID, name: String)] = []

  static var current: String? { screens.last?.name }

  static func set(_ name: String?, token: UUID, promote: Bool) {
    let index = screens.firstIndex { $0.token == token }
    guard let name else {
      if let index { screens.remove(at: index) }
      return
    }
    if let index, !promote {
      screens[index].name = name
    } else {
      if let index { screens.remove(at: index) }
      screens.append((token, name))
    }
  }
}
