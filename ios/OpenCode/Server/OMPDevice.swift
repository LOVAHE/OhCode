import Foundation

nonisolated struct OMPDevice: Decodable, Equatable, Sendable, Identifiable {
  var id: String
  var name: String
  var online: Bool
}

nonisolated extension OpenCodeServer {
  static let deviceHeaderName = "X-OMP-Device"

  var deviceID: String? {
    headers.first { $0.name.caseInsensitiveCompare(Self.deviceHeaderName) == .orderedSame }?.value
  }

  func reaching(_ device: OMPDevice) -> OpenCodeServer {
    func address(_ base: String) -> String {
      var base = base.trimmingCharacters(in: .whitespacesAndNewlines)
      while base.hasSuffix("/") { base.removeLast() }
      return "\(base)/devices/\(device.id)"
    }
    return OpenCodeServer(
      url: address(url),
      username: username,
      password: password,
      alternateURLs: alternateURLs.map(address),
      reportedHostname: device.name,
      headers: headers + [Header(name: Self.deviceHeaderName, value: device.id)]
    )
  }

  func isReached(through hub: OpenCodeServer) -> Bool {
    guard let deviceID, hub.deviceID == nil else { return false }
    let device = OMPDevice(id: deviceID, name: "", online: true)
    return !Set(candidateURLs).isDisjoint(with: hub.reaching(device).candidateURLs)
  }
}

nonisolated extension [OpenCodeServer] {
  func listing(_ devices: [OMPDevice], through hub: OpenCodeServer, except removed: Set<String>) -> Self {
    var servers = self
    for device in devices {
      let entry = hub.reaching(device)
      if let index = servers.firstIndex(where: { $0.deviceID == device.id && $0.isReached(through: hub) }) {
        var updated = entry
        updated.name = servers[index].name
        servers[index] = updated
      } else if device.online, !removed.contains(device.id) {
        servers.append(entry)
      }
    }
    return servers
  }
}
