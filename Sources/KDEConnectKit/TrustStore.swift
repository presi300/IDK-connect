import Foundation

public struct DeviceSettings: Sendable, Codable, Equatable {
  public var lowBatteryAlert = true
  /// Lets the device move the pointer and type. Off until the user turns it on.
  public var remoteInput = false
  /// Lets the device control playback and volume on this Mac. Off until the user turns it on.
  public var macMedia = false
  /// Whether the user has been asked about `remoteInput`.
  public var hasSeenRemoteOffer = false
  public var notifications = true
  /// Sends copied text to the device, and takes its text.
  public var clipboard = true
  /// Takes files, links and text that the device shares.
  public var files = true
  /// Tells the device about this Mac's battery.
  public var showsMacBattery = true
  public var callAlerts = true
  /// Lets the device make this Mac ring.
  public var ringsMac = true
  /// Mutes this Mac while the device is on a call. Off until the user turns it on.
  public var muteDuringCalls = false
  /// Pauses what plays on this Mac while the device is on a call. Off until the user turns it on.
  public var pauseDuringCalls = false
  /// Lets the device run what is on the list of commands. Off until the user turns it on.
  public var runsCommands = false
  /// Shows the device's files in Finder. Off until the user turns it on.
  public var showsFiles = false
  /// Shows the device's text messages. Off until the user turns it on.
  public var readsMessages = false

  public init() {}

  // Settings added in later versions are missing from older files, so each one falls back to its default.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    lowBatteryAlert = try container.decodeIfPresent(Bool.self, forKey: .lowBatteryAlert) ?? lowBatteryAlert
    remoteInput = try container.decodeIfPresent(Bool.self, forKey: .remoteInput) ?? remoteInput
    macMedia = try container.decodeIfPresent(Bool.self, forKey: .macMedia) ?? macMedia
    hasSeenRemoteOffer = try container.decodeIfPresent(Bool.self, forKey: .hasSeenRemoteOffer) ?? hasSeenRemoteOffer
    notifications = try container.decodeIfPresent(Bool.self, forKey: .notifications) ?? notifications
    clipboard = try container.decodeIfPresent(Bool.self, forKey: .clipboard) ?? clipboard
    files = try container.decodeIfPresent(Bool.self, forKey: .files) ?? files
    showsMacBattery = try container.decodeIfPresent(Bool.self, forKey: .showsMacBattery) ?? showsMacBattery
    callAlerts = try container.decodeIfPresent(Bool.self, forKey: .callAlerts) ?? callAlerts
    ringsMac = try container.decodeIfPresent(Bool.self, forKey: .ringsMac) ?? ringsMac
    muteDuringCalls = try container.decodeIfPresent(Bool.self, forKey: .muteDuringCalls) ?? muteDuringCalls
    pauseDuringCalls = try container.decodeIfPresent(Bool.self, forKey: .pauseDuringCalls) ?? pauseDuringCalls
    runsCommands = try container.decodeIfPresent(Bool.self, forKey: .runsCommands) ?? runsCommands
    showsFiles = try container.decodeIfPresent(Bool.self, forKey: .showsFiles) ?? showsFiles
    readsMessages = try container.decodeIfPresent(Bool.self, forKey: .readsMessages) ?? readsMessages
  }
}

/// A paired device. Only a device holding this exact certificate is treated as the same one.
public struct TrustedDevice: Sendable, Codable, Equatable, Identifiable {
  public let id: String
  public var name: String
  public var type: DeviceType
  public var certificateDER: [UInt8]
  public var protocolVersion: Int
  public var lastAddress: String?
  /// The port it listens on, known only after we have connected to it.
  public var lastPort: Int?
  public var lastSeen: Date?
  public var settings: DeviceSettings

  public init(id: String, name: String, type: DeviceType, certificateDER: [UInt8], protocolVersion: Int,
              lastAddress: String? = nil, lastPort: Int? = nil, lastSeen: Date? = nil, settings: DeviceSettings = .init()) {
    self.id = id
    self.name = name
    self.type = type
    self.certificateDER = certificateDER
    self.protocolVersion = protocolVersion
    self.lastAddress = lastAddress
    self.lastPort = lastPort
    self.lastSeen = lastSeen
    self.settings = settings
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    name = try container.decode(String.self, forKey: .name)
    type = try container.decode(DeviceType.self, forKey: .type)
    certificateDER = try container.decode([UInt8].self, forKey: .certificateDER)
    protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
    lastAddress = try container.decodeIfPresent(String.self, forKey: .lastAddress)
    lastPort = try container.decodeIfPresent(Int.self, forKey: .lastPort)
    lastSeen = try container.decodeIfPresent(Date.self, forKey: .lastSeen)
    settings = try container.decodeIfPresent(DeviceSettings.self, forKey: .settings) ?? .init()
  }
}

public protocol TrustStore: Sendable {
  func all() async -> [TrustedDevice]
  func device(id: String) async -> TrustedDevice?
  func save(_ device: TrustedDevice) async throws
  func remove(id: String) async throws
}

public enum TrustStoreError: Error, Equatable { case damagedFileNotBackedUp }

public actor FileTrustStore: TrustStore {
  /// Where the old file went, if it couldn't be read. The user has to be told, because their devices are gone.
  public private(set) var recoveredFrom: URL?
  private let file: URL
  private var devices: [String: TrustedDevice] = [:]
  private var mayWrite = true

  public init(directory: URL) {
    file = directory.appending(path: "devices.json")
    guard FileManager.default.fileExists(atPath: file.path) else { return }
    if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([TrustedDevice].self, from: data) {
      devices = Dictionary(saved.map { ($0.id, $0) }) { $1 }
      return
    }
    let backup = directory.appending(path: "devices-damaged-\(UUID().uuidString).json")
    do {
      try FileManager.default.moveItem(at: file, to: backup)
      recoveredFrom = backup
    } catch {
      recoveredFrom = file
      mayWrite = false
    }
  }

  public func all() -> [TrustedDevice] { Array(devices.values) }
  public func device(id: String) -> TrustedDevice? { devices[id] }

  public func save(_ device: TrustedDevice) throws {
    var updated = devices
    updated[device.id] = device
    try write(updated)
  }

  public func remove(id: String) throws {
    var updated = devices
    updated[id] = nil
    try write(updated)
  }

  private func write(_ updated: [String: TrustedDevice]) throws {
    guard mayWrite else { throw TrustStoreError.damagedFileNotBackedUp }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try PrivateFile.write(try encoder.encode(updated.values.sorted { $0.id < $1.id }), to: file)
    devices = updated
  }
}

/// Keeps devices in memory only, for tests.
public actor MemoryTrustStore: TrustStore {
  private var devices: [String: TrustedDevice]

  public init(_ devices: [TrustedDevice] = []) { self.devices = Dictionary(devices.map { ($0.id, $0) }) { $1 } }

  public func all() -> [TrustedDevice] { Array(devices.values) }
  public func device(id: String) -> TrustedDevice? { devices[id] }
  public func save(_ device: TrustedDevice) { devices[device.id] = device }
  public func remove(id: String) { devices[id] = nil }
}
