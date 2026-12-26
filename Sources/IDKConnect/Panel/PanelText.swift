import Foundation
import KDEConnectKit

// What the panel says, kept apart from how it looks.

enum LinkLineState: Hashable {
  case connected(battery: Int?), connecting, brokenNearMac, brokenNearPhone, pairing
  case transferring(Transfer.Direction, percent: Int?), dropping

  init(_ device: DeviceSnapshot, transfers: [Transfer] = [], copies: FinderCopies? = nil, isDropping: Bool = false) {
    guard device.pairing == .paired else {
      self = .pairing
      return
    }
    switch device.connection {
    case .connected:
      if isDropping {
        self = .dropping
      } else if let transfer = transfers.first(where: { $0.state == .running }) {
        self = .transferring(transfer.direction, percent: transfer.fileFraction.map { Int($0 * 100) })
      } else if let copies {
        self = .transferring(copies.isSending ? .toDevice : .fromDevice, percent: Int(copies.fraction * 100))
      } else {
        self = .connected(battery: device.battery?.percent)
      }
    case .connecting: self = .connecting
    case .disconnected(.noNetwork), .disconnected(.localNetworkDenied), .disconnected(.portsInUse): self = .brokenNearMac
    case .disconnected(.notAnswering), .disconnected(.identityMismatch): self = .brokenNearPhone
    }
  }

  var accessibilityText: String {
    switch self {
    case .connected(let battery?): "Your Mac and the device are linked. The device's battery is at \(battery)%."
    case .connected(nil): "Your Mac and the device are linked."
    case .connecting: "Your Mac is looking for your device."
    case .brokenNearMac: "The link is broken near your Mac."
    case .brokenNearPhone: "The link is broken near your device."
    case .pairing: "Your Mac and the device are waiting to be linked."
    case .transferring(let direction, let percent):
      "\(direction == .toDevice ? "Sending to your device" : "Receiving from your device")\(percent.map { ", \($0) percent" } ?? "")."
    case .dropping: "Drop to send to your device."
    }
  }
}

struct CheckRow: Equatable {
  enum Status { case ok, failed, notChecked }
  let status: Status
  let title: String
  let advice: String?
}

/// The checks in the order they are made. Those after the failed one say nothing, because nobody looked.
func checkRows(for diagnosis: Diagnosis) -> [CheckRow] {
  let checks: [(diagnosis: Diagnosis, ok: String, failed: String, advice: String?)] = [
    (.noNetwork, "Your Mac is connected to a network", "Your Mac isn't connected to a network", nil),
    (.localNetworkDenied, "IDK Connect may use your local network", "IDK Connect isn't allowed to use your local network", nil),
    (.portsInUse, "Your Mac is ready for connections", "Another app is using KDE Connect's ports", "Quit the official KDE Connect app."),
    (.notAnswering, "A device is answering", "Your device isn't answering",
     "Unlock it and open KDE Connect. Check that it's on the same Wi-Fi as this Mac."),
    (.identityMismatch, "It's the device you paired", "Another device uses this name but can't prove it's the one you paired",
     "If you don't recognize this, don't pair."),
  ]
  let failed = checks.firstIndex { $0.diagnosis == diagnosis }!
  return checks.enumerated().map { index, check in
    index == failed
      ? CheckRow(status: .failed, title: check.failed, advice: check.advice)
      : CheckRow(status: index < failed ? .ok : .notChecked, title: check.ok, advice: nil)
  }
}

func nextAttemptText(secondsLeft: TimeInterval?) -> String {
  guard let secondsLeft, secondsLeft > 0 else { return "Looking for it now" }
  let seconds = Int(secondsLeft.rounded(.up))
  return "Trying again in \(seconds) second\(seconds == 1 ? "" : "s")"
}

/// Minutes and seconds, and hours when there are any.
func timeText(_ time: Duration) -> String {
  // Whole seconds: dividing durations may give 3724.999….
  let seconds = Int(max(.zero, time).components.seconds)
  let end = String(format: "%02d", seconds % 60)
  return seconds < 3600 ? "\(seconds / 60):\(end)" : "\(seconds / 3600):\(String(format: "%02d", seconds / 60 % 60)):\(end)"
}

/// The artist and the player, leaving out what is missing or already the title.
func nowPlayingSubtitle(_ player: PhonePlayer) -> String {
  [player.artist, player.name == player.title ? "" : player.name].filter { !$0.isEmpty }.joined(separator: ", ")
}

func unsentText(_ title: String, _ problem: UnsentReply.Problem) -> String {
  switch problem {
  case .notSent: "Your reply to \(title) wasn't sent."
  case .notConfirmed: "Your reply to \(title) may not have arrived. Check your device before trying again."
  case .gone: "Your reply to \(title) wasn't sent. The device no longer has this notification, so it can't be answered from here."
  }
}

/// nil means there is nothing worth saying.
func pairingFailureText(_ failure: PairingFailure) -> String? {
  switch failure {
  case .clocksDiffer: "The clocks don't match. Check the date and time on both devices."
  case .expired: "The request expired. Try again."
  case .rejected: "Your device declined the request."
  case .notSaved: "The pairing couldn't be saved. Check that this Mac has free disk space, then try again."
  case .cancelled: nil
  }
}

/// The IPv4 address or host name in `text`, or nil if it is neither.
func validAddress(_ text: String) -> String? {
  let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
  var ip = in_addr()
  if inet_pton(AF_INET, address, &ip) == 1 { return address }
  let labels = address.split(separator: ".", omittingEmptySubsequences: false)
  let isName = address.utf8.count <= 253 && labels.allSatisfy { label in
    (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
      && label.utf8.allSatisfy { $0 == UInt8(ascii: "-") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0 | 0x20) }
  }
  // Only digits at the end means a mistyped IP address.
  guard isName, let last = labels.last, last.contains(where: \.isLetter) else { return nil }
  return address
}

/// Such as "Mobile signal 3 of 4, 5G, Vodafone".
func signalText(_ signal: MobileSignal) -> String {
  (["Mobile signal \(signal.level) of 4"] + [signal.network, signal.carrier].compactMap { $0 }).joined(separator: ", ")
}
