/// Only lets the device know that we may ask it to ring.
public actor FindPhoneHandler: FeatureHandler {
  public static let receives: Set<String> = []
  public static let sends: Set<String> = [PhoneAbility.ring.rawValue]

  public init() {}
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) {}
  public func receive(_ packet: Packet) {}
  public func disconnected() {}
}

/// Something the device can be asked to do, if it says so.
public enum PhoneAbility: String, Sendable, CaseIterable {
  case ring = "kdeconnect.findmyphone.request"
  case silenceRinger = "kdeconnect.telephony.request_mute"
  /// Being used from here. It may mean typing alone, and not that it is switched on.
  case control = "kdeconnect.mousepad.request"
  /// Showing its files. Whether its user allows it turns out only on asking.
  case files = "kdeconnect.sftp.request"
  /// Telling its text messages. Whether its user allows it turns out only on asking.
  case messages = "kdeconnect.sms.request_conversations"
  case contacts = "kdeconnect.contacts.request_all_uids_timestamps"
}
