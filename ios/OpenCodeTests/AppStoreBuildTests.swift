// The App Store build's gates (docs/releasing.md#app-store-build). Runs only in a
// build made with APP_STORE=1; the binary's strings are scripts/app-store-check.sh's.
#if APP_STORE
import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
@Suite(.serialized)
struct AppStoreBuildTests {
  @Test func reviewInstallsNeverCountAsTestFlight() {
    #expect(!InternalBuild.isTestFlight)
    #expect(InternalBuild.isEnabled == InternalBuild.isDebug)
  }

  @Test func developerModeAndTuningStayOff() {
    #expect(!DeveloperMode.isEnabled)
    #expect(!TuningAccess.isAvailable)
  }

  @Test func everyExperimentIsOff() {
    for feature in ExperimentalFeature.allCases {
      #expect(!feature.isActive(true), "\(feature.rawValue)")
      #expect(!ExperimentalFeatures.liveValue(feature), "\(feature.rawValue)")
    }
  }

  @Test func linksOpenOutsideTheApp() throws {
    let url = try #require(URL(string: "https://example.com/page"))
    #expect(BrowserLinkPolicy.route(url, inAppBrowser: true) == .system)
  }

  @Test func aTestFlightInstallsServersCarryOver() {
    let testFlight = KeychainStorage.inMemory(), appStore = KeychainStorage.inMemory()
    testFlight.set(Data("servers".utf8), for: "saved-servers")
    testFlight.set(Data("callbacks".utf8), for: "session-notification-callbacks")
    appStore.adopt(KeychainStorage.carriedFromTestFlight, from: testFlight)
    #expect(appStore.data(for: "saved-servers") == Data("servers".utf8))
    #expect(appStore.data(for: "session-notification-callbacks") == Data("callbacks".utf8))
    #expect(appStore.data(for: "saved-server") == nil)

    // A server paired in the App Store build is never replaced by the older one.
    appStore.set(Data("paired here".utf8), for: "saved-servers")
    appStore.adopt(KeychainStorage.carriedFromTestFlight, from: testFlight)
    #expect(appStore.data(for: "saved-servers") == Data("paired here".utf8))
    #expect(testFlight.data(for: "saved-servers") == Data("servers".utf8))
  }
}
#endif
