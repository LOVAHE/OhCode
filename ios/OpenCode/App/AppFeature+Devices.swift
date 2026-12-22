import ComposableArchitecture
import Foundation
import Sharing

extension SharedKey where Self == AppStorageKey<String>.Default {
  static var removedDeviceIDs: Self {
    Self[.appStorage("removed-device-ids"), default: ""]
  }
}

extension AppFeature {
  func listDevices(through server: OpenCodeServer) -> Effect<Action> {
    guard server.deviceID == nil else { return .none }
    @Dependency(\.ompExtras) var ompExtras
    return .run { send in
      guard let devices = try? await ompExtras.devices(server), !devices.isEmpty else { return }
      await send(.devicesListed(server, devices))
    }
    .cancellable(id: CancelID.devices, cancelInFlight: true)
  }

  func devicesListed(_ devices: [OMPDevice], through server: OpenCodeServer, _ state: inout State) {
    guard let hub = state.savedServers.first(where: { $0.persistenceID == server.persistenceID }) else { return }
    @Shared(.removedDeviceIDs) var removedDeviceIDs
    let removed = Set(removedDeviceIDs.split(separator: ",").map(String.init))
    let listed = state.savedServers.listing(devices, through: hub, except: removed)
    if listed != state.savedServers { state.$savedServers.withLock { $0 = listed } }
    for device in devices {
      let id = hub.reaching(device).persistenceID
      state.home?.serverReachability[id] = device.online ? nil : .unreachable
    }
  }

  func noteRemoval(of server: OpenCodeServer, _ state: inout State) -> Effect<Action> {
    @Shared(.removedDeviceIDs) var removedDeviceIDs
    if let deviceID = server.deviceID {
      guard state.savedServers.contains(where: { server.isReached(through: $0) }) else { return .none }
      $removedDeviceIDs.withLock { $0 = $0.isEmpty ? deviceID : "\($0),\(deviceID)" }
      return .none
    }
    let devices = state.savedServers.filter { $0.isReached(through: server) }
    guard !devices.isEmpty else { return .none }
    return .merge(devices.map { .send(.serverDeleted($0)) })
  }

  func opensOffline(_ server: OpenCodeServer, after error: OpenCodeClientError?, _ state: State) -> Bool {
    server.deviceID != nil
      && error?.statusCode != HomeFeature.State.credentialsRejectedStatus
      && state.cachedHomeSnapshots[server.persistenceID] != nil
  }
}
