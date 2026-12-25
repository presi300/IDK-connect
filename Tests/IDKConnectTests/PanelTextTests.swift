import KDEConnectKit
import Testing
@testable import IDKConnect

private let diagnoses: [Diagnosis] = [.noNetwork, .localNetworkDenied, .portsInUse, .notAnswering, .identityMismatch]

struct PanelTextTests {
  private func device(_ connection: ConnectionState, _ pairing: PairingState = .paired, battery: BatteryLevel? = nil) -> DeviceSnapshot {
    DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: connection, pairing: pairing, battery: battery)
  }

  /// Nothing after the failed check has been looked at, so it must not be claimed.
  @Test(arguments: diagnoses)
  func everyDiagnosisHasOneFailedRow(diagnosis: Diagnosis) throws {
    let rows = checkRows(for: diagnosis)
    #expect(rows.count == 5)
    let failed = try #require(rows.firstIndex { $0.status == .failed })
    #expect(rows[..<failed].allSatisfy { $0.status == .ok })
    #expect(rows[(failed + 1)...].allSatisfy { $0.status == .notChecked })
  }

  @Test(arguments: zip(diagnoses, [
    "Your Mac isn't connected to a network",
    "IDK Connect isn't allowed to use your local network",
    "Another app is using KDE Connect's ports. Quit the official KDE Connect app.",
    "Your phone isn't answering. Unlock it and open KDE Connect. Check that it's on the same Wi-Fi as this Mac.",
    "A device is using this phone's name but can't prove it's the same phone. If you don't recognize this, don't pair.",
  ]))
  func diagnosisTextMatchesSpec(diagnosis: Diagnosis, text: String) throws {
    let row = try #require(checkRows(for: diagnosis).first { $0.status == .failed })
    #expect([row.title, row.advice].compactMap { $0 }.joined(separator: ". ") == text)
  }

  @Test(arguments: diagnoses)
  func lineBreaksOnTheRightSide(diagnosis: Diagnosis) {
    let isMacSide = [.noNetwork, .localNetworkDenied, .portsInUse].contains(diagnosis)
    #expect(LinkLineState(device(.disconnected(diagnosis))) == (isMacSide ? .brokenNearMac : .brokenNearPhone))
  }

  @Test func lineFollowsTheDevice() {
    #expect(LinkLineState(device(.connected, battery: .init(percent: 82, charging: true))) == .connected(battery: 82))
    #expect(LinkLineState(device(.connected)) == .connected(battery: nil))
    #expect(LinkLineState(device(.connecting)) == .connecting)
    for pairing in [PairingState.unpaired, .requested(code: "1"), .requestedByPeer(code: "1")] {
      #expect(LinkLineState(device(.connected, pairing)) == .pairing)
    }
  }

  @Test func everyLineStateHasAccessibilityText() {
    let states: [LinkLineState] = [.connected(battery: 82), .connected(battery: nil), .connecting, .brokenNearMac, .brokenNearPhone, .pairing,
                                   .transferring(.toDevice, percent: 34), .transferring(.toDevice, percent: nil), .transferring(.fromDevice, percent: 34), .dropping]
    let texts = states.map(\.accessibilityText)
    #expect(texts.allSatisfy { !$0.isEmpty })
    #expect(Set(texts).count == states.count)
  }

  @Test func countsDownToTheNextAttempt() {
    #expect(nextAttemptText(secondsLeft: nil) == "Looking for it now")
    #expect(nextAttemptText(secondsLeft: -1) == "Looking for it now")
    #expect(nextAttemptText(secondsLeft: 0.4) == "Trying again in 1 second")
    #expect(nextAttemptText(secondsLeft: 11.2) == "Trying again in 12 seconds")
  }

  @Test func times() {
    #expect(timeText(.seconds(72)) == "1:12")
    #expect(timeText(.seconds(3725)) == "1:02:05")
    #expect(timeText(.milliseconds(9_900)) == "0:09")
    #expect(timeText(.seconds(-3)) == "0:00")
  }
}
