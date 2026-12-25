import Foundation
import Testing
@testable import KDEConnectKit

struct StoreTests {
  private let directory = FileManager.default.temporaryDirectory.appending(path: "idkconnect-\(UUID().uuidString)/store")
  private let now = Date(timeIntervalSince1970: 1_766_620_800)

  private func mode(_ url: URL) throws -> Int {
    try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
  }
  private func files() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
  }
  private func device(_ letter: String) -> TrustedDevice {
    TrustedDevice(id: String(repeating: letter, count: 32), name: "Phone \(letter)", type: .phone, certificateDER: [1, 2, 255],
                  protocolVersion: 8, lastAddress: "192.0.2.4", lastPort: 1716, lastSeen: now)
  }

  @Test func identityPersists() throws {
    let first = try IdentityStore(directory: directory).loadOrCreate(name: "Mac", type: .laptop, now: now)
    let second = try IdentityStore(directory: directory).loadOrCreate(name: "Other", type: .desktop, now: now)
    #expect(first == second)
  }

  @Test func renameKeepsTheRest() throws {
    let store = IdentityStore(directory: directory)
    let first = try store.loadOrCreate(name: "Mac", type: .laptop, now: now)
    let renamed = try store.rename(to: "Desk: Mac")
    #expect(renamed.name == "Desk Mac" && renamed.id == first.id && renamed.certificateDER == first.certificateDER)
    #expect(try store.loadOrCreate(name: "Mac", type: .laptop, now: now) == renamed)
  }

  @Test func privateKeyIsPrivate() throws {
    let store = IdentityStore(directory: directory)
    _ = try store.loadOrCreate(name: "Mac", type: .laptop, now: now)
    _ = try store.rename(to: "Again")
    let holders = try files().filter { try String(contentsOf: $0, encoding: .utf8).contains("PRIVATE KEY") }
    #expect(holders.count == 1)
    #expect(try mode(#require(holders.first)) == 0o600)
    #expect(try mode(directory) == 0o700)
  }

  @Test func damagedIdentityIsAnError() throws {
    let store = IdentityStore(directory: directory)
    _ = try store.loadOrCreate(name: "Mac", type: .laptop, now: now)
    let file = try #require(files().first)
    try Data("garbage".utf8).write(to: file)
    #expect(throws: (any Error).self) { try store.loadOrCreate(name: "Mac", type: .laptop, now: now) }
    #expect(try Data(contentsOf: file) == Data("garbage".utf8))
    #expect(try files().count == 1)
  }

  @Test func trustedDevicesPersist() async throws {
    let store = FileTrustStore(directory: directory)
    try await store.save(device("a"))
    try await store.save(device("b"))
    var changed = device("a")
    changed.name = "Renamed"
    changed.settings.lowBatteryAlert = false
    try await store.save(changed)

    let reopened = FileTrustStore(directory: directory)
    #expect(await reopened.all().sorted { $0.id < $1.id } == [changed, device("b")])
    #expect(await reopened.device(id: changed.id) == changed)
    #expect(await reopened.recoveredFrom == nil)
  }

  @Test func removeDeletes() async throws {
    let store = FileTrustStore(directory: directory)
    try await store.save(device("a"))
    try await store.remove(id: device("a").id)
    #expect(await store.all().isEmpty)
    #expect(await FileTrustStore(directory: directory).all().isEmpty)
  }

  @Test func damagedTrustFileIsBackedUp() async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(to: directory.appending(path: "devices.json"))
    let store = FileTrustStore(directory: directory)
    #expect(await store.all().isEmpty)
    let backup = try #require(await store.recoveredFrom)
    #expect(try Data(contentsOf: backup) == Data("{broken".utf8))

    try await store.save(device("a"))
    #expect(await FileTrustStore(directory: directory).all() == [device("a")])
    #expect(try Data(contentsOf: backup) == Data("{broken".utf8))
  }

  @Test func neverOverwritesADamagedFileItCouldNotBackUp() async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "devices.json")
    try Data("{broken".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    let store = FileTrustStore(directory: directory)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    #expect(await store.recoveredFrom != nil)
    await #expect(throws: (any Error).self) { try await store.save(device("a")) }
    #expect(try Data(contentsOf: file) == Data("{broken".utf8))
  }

  @Test func olderFileWithoutNewSettingsLoads() async throws {
    try await FileTrustStore(directory: directory).save(device("a"))
    let file = directory.appending(path: "devices.json")
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
    json[0]["settings"] = [String: Any]()
    json[0]["lastPort"] = nil
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    let loaded = try #require(await FileTrustStore(directory: directory).all().first)
    #expect(!loaded.settings.remoteInput && !loaded.settings.macMedia)
    #expect(loaded.settings.showsMacBattery && loaded.settings.callAlerts && !loaded.settings.muteDuringCalls)
    #expect(loaded.settings == DeviceSettings() && loaded.lastPort == nil && loaded.name == "Phone a")

    json[0]["settings"] = nil
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    #expect(await FileTrustStore(directory: directory).all().first?.settings == DeviceSettings())
  }
}
