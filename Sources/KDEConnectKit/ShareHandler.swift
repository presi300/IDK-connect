/// Gets text and links that a device shares.
public protocol ShareReceiver: Sendable {
  func text(_ text: String, from device: String) async
  func link(_ link: String, from device: String) async
}

/// Takes what the device shares.
public actor ShareHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.share.request", "kdeconnect.share.request.update"]
  public static let sends: Set<String> = ["kdeconnect.share.request"]
  private static let longestText = 1_048_576
  private static let longestLink = 8_192

  private let deviceID: String
  private let transfers: Transfers
  private let receiver: any ShareReceiver

  public init(deviceID: String, transfers: Transfers, receiver: any ShareReceiver) {
    self.deviceID = deviceID
    self.transfers = transfers
    self.receiver = receiver
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}

  public func receive(_ packet: Packet) async {
    if packet.type != "kdeconnect.share.request" || packet.body["filename"] != nil {
      await transfers.receive(packet, from: deviceID)
    } else if let link = packet.string("url") {
      if link.utf8.count <= Self.longestLink { await receiver.link(link, from: deviceID) }
    } else if let text = packet.string("text"), !text.isEmpty, text.utf8.count <= Self.longestText {
      await receiver.text(text, from: deviceID)
    }
  }

  /// Transfers go on without the main connection, unless they are no longer wanted.
  public func disconnected() async { await transfers.stopUnwanted(deviceID) }
}

/// Only lets the device know that something may come.
public actor ShareSendingHandler: FeatureHandler {
  public static let receives: Set<String> = []
  public static let sends: Set<String> = ShareHandler.sends
  private let deviceID: String
  private let transfers: Transfers

  public init(deviceID: String, transfers: Transfers) {
    self.deviceID = deviceID
    self.transfers = transfers
  }
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func receive(_ packet: Packet) {}
  public func disconnected() async { await transfers.stopUnwanted(deviceID) }
}
