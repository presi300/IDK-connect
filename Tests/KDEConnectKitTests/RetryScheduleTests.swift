import Foundation
import KDEConnectKit
import SimulatedPhone
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RetryScheduleTests {
  private func phone(address: String? = nil) throws -> TrustedDevice {
    trusted(try .generate(name: "Phone", type: .phone, now: .now), address: address)
  }

  private func waitForAnnouncements(_ count: Int, _ harness: Harness) async throws {
    try await eventually("\(count) announcements") { await harness.discovery.announcements.count >= count }
    #expect(await harness.discovery.announcements.count == count)
  }

  @Test func scheduleMatchesSpec() {
    var schedule = RetrySchedule()
    #expect((0..<8).map { _ in schedule.next() } == [0, 2, 5, 10, 20, 30, 30, 30].map { .seconds($0) })
    schedule.reset()
    #expect(schedule.next() == .zero)
  }

  @Test func followsTheScheduleWhileAPhoneIsMissing() async throws {
    let harness = try await Harness(paired: [phone()])
    await harness.manager.start()
    try await waitForAnnouncements(1, harness)
    var count = 1
    for delay in [2, 5, 10, 20, 30, 30] {
      try await harness.clock.waitForSleeper(.seconds(delay))
      let expected = harness.clock.date.addingTimeInterval(Double(delay))
      try await eventually("next attempt shown") { harness.latest.nextAttempt == expected }
      harness.clock.advance(by: .seconds(delay) - .milliseconds(1))
      #expect(await harness.discovery.announcements.count == count)
      harness.clock.advance(by: .milliseconds(1))
      count += 1
      try await waitForAnnouncements(count, harness)
    }
    await harness.manager.stop()
  }

  @Test func announcesOnLaunchWakeNetworkPanelAndTryNow() async throws {
    let harness = try await Harness(paired: [phone()])
    await harness.manager.start()
    try await waitForAnnouncements(1, harness)
    let events: [SystemEvent] = [.woke, .networkChanged(addresses: ["192.0.2.1"]), .userOpenedPanel, .userTriedNow]
    for (index, event) in events.enumerated() {
      try await harness.clock.waitForSleeper(.seconds(2))
      await harness.manager.handle(event)
      try await waitForAnnouncements(index + 2, harness)
    }
    // The schedule started again, so the next one is 2 seconds away and not 5.
    try await harness.clock.waitForSleeper(.seconds(2))
    await harness.manager.stop()
  }

  @Test func contactsLastAddressOnEveryAttempt() async throws {
    let real = try SimulatedPhone()
    let connected = trusted(await real.identity, address: "192.0.2.8")
    let harness = try await Harness(paired: [phone(address: "192.0.2.9"), connected])
    await harness.manager.start()
    try await waitForAnnouncements(1, harness)
    #expect(await harness.discovery.announcements[0] == ["192.0.2.8", "192.0.2.9"])

    try await real.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(connected.id)
    try await harness.clock.waitForSleeper(.seconds(2))
    harness.clock.advance(by: .seconds(2))
    try await waitForAnnouncements(2, harness)
    #expect(await harness.discovery.announcements[1] == ["192.0.2.9"])
    await harness.manager.stop()
    await real.stop()
  }

  @Test func alsoContactsAddressesTheUserSaved() async throws {
    let harness = try await Harness(paired: [phone()])
    try await harness.manager.addAddress("100.64.0.9")
    await #expect(throws: (any Error).self) { try await harness.manager.addAddress("  ") }
    await harness.manager.start()
    try await waitForAnnouncements(1, harness)
    #expect(await harness.discovery.announcements[0] == ["100.64.0.9"])
    await harness.manager.removeAddress("100.64.0.9")
    try await harness.clock.waitForSleeper(.seconds(2))
    harness.clock.advance(by: .seconds(2))
    try await waitForAnnouncements(2, harness)
    #expect(await harness.discovery.announcements[1] == [])
    await harness.manager.stop()
  }

  @Test func stopsAnnouncingWhenAllPairedDevicesConnected() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await Harness(paired: [trusted(await phone.identity)])
    await harness.manager.start()
    try await waitForAnnouncements(1, harness)
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await eventually("no attempt planned") { harness.latest.nextAttempt == nil }
    harness.clock.advance(by: .seconds(100))
    await harness.manager.handle(.userOpenedPanel)
    try await Task.sleep(for: .milliseconds(50))
    #expect(await harness.discovery.announcements.count == 1)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func resumesAfterDisconnect() async throws {
    let phone = try SimulatedPhone()
    let harness = try await Harness(paired: [trusted(await phone.identity)])
    await harness.manager.start()
    try await waitForAnnouncements(1, harness)
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
    await phone.disconnect()
    try await waitForAnnouncements(2, harness)
    try await harness.clock.waitForSleeper(.seconds(2))
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func looksForNewDevicesOnlyWhileAdding() async throws {
    let harness = try await Harness()
    await harness.manager.start()
    // Once at launch, so that a phone with the app open can list this Mac.
    try await waitForAnnouncements(1, harness)
    #expect(harness.latest.nextAttempt == nil)
    await harness.manager.setAddingDevice(true)
    try await waitForAnnouncements(2, harness)
    try await harness.clock.waitForSleeper(.seconds(2))
    await harness.manager.setAddingDevice(false)
    harness.clock.advance(by: .seconds(100))
    try await Task.sleep(for: .milliseconds(50))
    #expect(await harness.discovery.announcements.count == 2)
    await harness.manager.stop()
  }
}
