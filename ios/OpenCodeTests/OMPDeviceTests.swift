import Foundation
import Testing
@testable import OpenCode

struct OMPDeviceTests {
  private let hub = OpenCodeServer(url: "https://hub.example.com/", username: "opencode", password: "secret", name: "Hub")
  private let computer = OMPDevice(id: "device-0001", name: "Desktop", online: true)

  @Test func aComputerIsItsOwnServerAtTheSameAddress() {
    let server = hub.reaching(computer)
    #expect(server.persistenceID != hub.persistenceID)
    #expect(server.friendlyName == "Desktop")
    #expect(server.host == "hub.example.com")
    #expect(server.endpoint(path: "/api/session")?.absoluteString == "https://hub.example.com/api/session")
    var request = URLRequest(url: URL(string: "https://hub.example.com/api/session")!)
    server.authorize(&request)
    #expect(request.value(forHTTPHeaderField: "X-OMP-Device") == "device-0001")
    #expect(request.value(forHTTPHeaderField: "Authorization") == hub.basicAuthorization)
    #expect(server.isReached(through: hub))
    #expect(!hub.isReached(through: server))
  }

  @Test func listingAddsOnlineComputersOnceAndKeepsTheirNames() {
    var offline = computer
    offline.online = false
    #expect([hub].listing([offline], through: hub, except: []) == [hub])
    #expect([hub].listing([computer], through: hub, except: ["device-0001"]) == [hub])
    var servers = [hub].listing([computer], through: hub, except: [])
    #expect(servers == [hub, hub.reaching(computer)])
    #expect(servers.listing([offline], through: hub, except: []) == servers)

    servers[1].name = "Mine"
    var repaired = hub
    repaired.password = "new"
    let updated = servers.listing([computer], through: repaired, except: [])
    #expect(updated.count == 2)
    #expect(updated[1].name == "Mine")
    #expect(updated[1].password == "new")
  }
}
