import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

/// Settings › Experimental › All Experiments (p217).
@MainActor
struct AllExperimentsTests {
  private let server = OpenCodeServer(url: "https://example.test", username: "", password: "")

  private func withDefaults(_ name: String, _ body: (UserDefaults) async -> Void) async {
    let suite = "all-experiments-\(name)-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    await withDependencies { $0.defaultAppStorage = defaults } operation: { await body(defaults) }
  }

  private func store() -> TestStoreOf<HomeSettingsFeature> {
    let store = TestStore(initialState: HomeSettingsFeature.State(server: server, isSidebarShown: Shared(value: false))) {
      HomeSettingsFeature()
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
  }

  private func settle(_ store: TestStoreOf<HomeSettingsFeature>) async {
    await store.finish()
    await store.skipReceivedActions(strict: false)
  }

  private func on(_ feature: ExperimentalFeature) -> Bool { Shared(.experimental(feature)).wrappedValue }

  /// On turns on every experiment in the pane that isn't skipped.
  @Test func onTurnsOnEveryExperimentThatJoinsAll() async {
    await withDefaults("on") { defaults in
      defaults.set(true, forKey: "experimental-all-skip-native-mermaid")
      let store = store()
      await store.send(.allExperimentsChanged(true))
      await settle(store)
      for feature in ExperimentalGroup.allCases.flatMap(\.features) {
        #expect(on(feature) == (feature != .nativeMermaid), "\(feature)")
      }
      #expect(Shared(.allExperiments).wrappedValue)
    }
  }

  /// While it's on, one experiment can still be switched off, and stays off
  /// the next time All turns on.
  @Test func aSwitchTurnedOffWhileAllIsOnIsSkipped() async {
    await withDefaults("skip") { defaults in
      let store = store()
      await store.send(.allExperimentsChanged(true))
      await settle(store)
      await store.send(.experimentalFeatureChanged(.nativeMermaid, false))
      #expect(!on(.nativeMermaid))
      #expect(defaults.bool(forKey: "experimental-all-skip-native-mermaid"))
      await store.send(.allExperimentsChanged(false))
      await store.send(.allExperimentsChanged(true))
      await settle(store)
      #expect(!on(.nativeMermaid), "skipped stays off")
      #expect(on(.mediaCarousel))
      await store.send(.experimentalFeatureChanged(.nativeMermaid, true))
      #expect(!defaults.bool(forKey: "experimental-all-skip-native-mermaid"), "switching it back on unskips it")
      await settle(store)
    }
  }

  /// Off puts back each switch as it was before.
  @Test func offRestoresEachEarlierSwitch() async {
    await withDefaults("off") { defaults in
      defaults.set(true, forKey: "experimental-hide-models")
      defaults.set(true, forKey: "experimental-media-carousel")
      let store = store()
      await store.send(.allExperimentsChanged(true))
      await settle(store)
      await store.send(.experimentalFeatureChanged(.mediaCarousel, false))
      await store.send(.allExperimentsChanged(false))
      await settle(store)
      for feature in ExperimentalGroup.allCases.flatMap(\.features) {
        let expected = [ExperimentalFeature.hideModels, .mediaCarousel, .nativeMermaid].contains(feature)
        #expect(on(feature) == expected, "\(feature)")
      }
      #expect(defaults.object(forKey: "experimental-all-saved-hide-models") == nil, "nothing saved while it's off")
      #expect(defaults.bool(forKey: "experimental-all-skip-media-carousel"), "the skip is kept for next time")
    }
  }

  /// An experiment that arrives while All is on (nothing saved for it)
  /// starts on at launch, unless it was skipped, and goes back off with All.
  @Test func aNewExperimentStartsOnWhileAllIsOn() async {
    await withDefaults("new") { defaults in
      defaults.set(true, forKey: "experimental-all")
      for feature in ExperimentalFeature.joiningAll where feature != .inAppBrowser && feature != .nativeMermaid {
        defaults.set(true, forKey: "experimental-\(feature.rawValue)")
        defaults.set(false, forKey: "experimental-all-saved-\(feature.rawValue)")
      }
      defaults.set(true, forKey: "experimental-all-skip-native-mermaid")
      ExperimentalFeature.adoptNewExperimentsIntoAll()
      #expect(on(.inAppBrowser))
      #expect(!on(.nativeMermaid), "skipped before, still off")
      #expect(defaults.object(forKey: "experimental-all-saved-in-app-browser") as? Bool == false)
      ExperimentalFeature.adoptNewExperimentsIntoAll()
      #expect(on(.inAppBrowser))

      let store = store()
      await store.send(.allExperimentsChanged(false))
      await settle(store)
      #expect(!on(.inAppBrowser))
    }
  }

  /// With All off, launch changes nothing.
  @Test func launchLeavesSwitchesAloneWhileAllIsOff() async {
    await withDefaults("launch-off") { defaults in
      ExperimentalFeature.adoptNewExperimentsIntoAll()
      #expect(ExperimentalFeature.allCases.allSatisfy { on($0) == $0.startsOn })
      #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("experimental-all-saved-") })
    }
  }
}
