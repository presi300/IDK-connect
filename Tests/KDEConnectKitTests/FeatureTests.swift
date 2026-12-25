import Foundation
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

actor RecordingNotifier: UserNotifier {
  struct Notice: Equatable { let title: String; let body: String }
  private(set) var notices: [Notice] = []
  func notify(title: String, body: String, id: String) { notices.append(Notice(title: title, body: body)) }
}

@Suite(.timeLimit(.minutes(1)))
struct FeatureTests {
  private let notifier = RecordingNotifier()

  private func battery(_ charge: Int64, charging: Bool = false) -> Packet {
    Packet(type: "kdeconnect.battery", body: ["currentCharge": .int(charge), "isCharging": .bool(charging), "thresholdEvent": .int(0)])
  }

  private func batteryHandler(alert: LowBatteryAlert = .init(), enabled: Bool = true,
                              onChange: @escaping @Sendable (BatteryLevel?) async -> Void = { _ in }) -> BatteryHandler {
    BatteryHandler(deviceName: "Test Phone", alert: { alert }, alertEnabled: { enabled }, notifier: notifier, onChange: onChange)
  }

  // MARK: Battery

  @Test(arguments: [
    (Int64(83), true, BatteryLevel(percent: 83, charging: true)), (0, false, BatteryLevel(percent: 0, charging: false)),
    (140, false, BatteryLevel(percent: 100, charging: false)), (-1, false, nil), (.min, false, nil), (.max, false, BatteryLevel(percent: 100, charging: false)),
  ] as [(Int64, Bool, BatteryLevel?)])
  func reportsLevel(charge: Int64, charging: Bool, expected: BatteryLevel?) async {
    let levels = Mutex<[BatteryLevel?]>([])
    let handler = batteryHandler { level in levels.withLock { $0.append(level) } }
    await handler.receive(battery(charge, charging: charging))
    #expect(levels.withLock { $0 } == [expected])
  }

  @Test func ignoresPacketWithoutLevel() async {
    let count = Mutex(0)
    let handler = batteryHandler { _ in count.withLock { $0 += 1 } }
    await handler.receive(Packet(type: "kdeconnect.battery", body: ["isCharging": .bool(true)]))
    #expect(count.withLock { $0 } == 0)
  }

  @Test func alertsOnceBelow20() async {
    let handler = batteryHandler()
    for charge in [21, 20] { await handler.receive(battery(Int64(charge))) }
    #expect(await notifier.notices.isEmpty)
    for charge in [19, 18] { await handler.receive(battery(Int64(charge))) }
    #expect(await notifier.notices == [.init(title: "Test Phone battery is low", body: "19% remaining")])
  }

  /// Features start afresh with each connection, but the user has already been told.
  @Test func alertsOnceAcrossConnections() async {
    let alert = LowBatteryAlert()
    await batteryHandler(alert: alert).receive(battery(19))
    await batteryHandler(alert: alert).receive(battery(18))
    #expect(await notifier.notices.count == 1)
  }

  @Test(arguments: [(24, false, 1), (25, false, 2), (19, true, 2)])
  func rearmsAfterChargingOr25(between: Int, charging: Bool, alerts: Int) async {
    let handler = batteryHandler()
    await handler.receive(battery(19))
    await handler.receive(battery(Int64(between), charging: charging))
    await handler.receive(battery(19))
    #expect(await notifier.notices.count == alerts)
  }

  @Test func noAlertWhileCharging() async {
    await batteryHandler().receive(battery(10, charging: true))
    #expect(await notifier.notices.isEmpty)
  }

  @Test func noAlertWhenUnknown() async {
    await batteryHandler().receive(battery(-1))
    #expect(await notifier.notices.isEmpty)
  }

  @Test func noAlertWhenTurnedOff() async {
    await batteryHandler(enabled: false).receive(battery(10))
    #expect(await notifier.notices.isEmpty)
  }

  // MARK: This Mac's battery

  private final class FakePower: PowerSource {
    private let state: Mutex<(battery: MacBattery?, streams: [AsyncStream<Void>.Continuation])>
    init(_ percent: Int?, charging: Bool = false) { state = Mutex((percent.map { MacBattery(percent: $0, isCharging: charging) }, [])) }
    func battery() -> MacBattery? { state.withLock { $0.battery } }
    var changes: AsyncStream<Void> {
      let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      state.withLock { $0.streams.append(continuation) }
      return stream
    }
    func change(_ percent: Int, charging: Bool = false) {
      state.withLock { state in
        state.battery = MacBattery(percent: percent, isCharging: charging)
        for stream in state.streams { stream.yield() }
      }
    }
  }

  private func told(_ packets: borrowing Mutex<[Packet]>) -> [[Int64]] {
    let all = packets.withLock { $0 }
    return all.map { packet in
      let isCharging: Int64 = packet.bool("isCharging") == true ? 1 : 0
      return [packet.int("currentCharge") ?? -9, isCharging, packet.int("thresholdEvent") ?? -9]
    }
  }

  @Test func sendsTheBattery() async throws {
    let power = FakePower(80), packets = Mutex<[Packet]>([])
    let handler = MacBatteryHandler(power: power) { LowMacBattery() }
    await handler.connected { packet in packets.withLock { $0.append(packet) } }
    try await eventually("sent") { told(packets) == [[80, 0, 0]] }
    power.change(80)
    try await Task.sleep(for: .milliseconds(50))
    power.change(81)
    try await eventually("sent again") { told(packets) == [[80, 0, 0], [81, 0, 0]] }
    power.change(81, charging: true)
    try await eventually("charging") { told(packets).last == [81, 1, 0] }
    #expect(packets.withLock { $0.allSatisfy { $0.type == "kdeconnect.battery" } })
    await handler.disconnected()
    power.change(82)
    try await Task.sleep(for: .milliseconds(50))
    #expect(told(packets).count == 3)
  }

  @Test func saysOnceThatTheBatteryIsLow() async throws {
    let power = FakePower(21), packets = Mutex<[Packet]>([]), memory = LowMacBattery()
    let handler = MacBatteryHandler(power: power) { memory }
    await handler.connected { packet in packets.withLock { $0.append(packet) } }
    for (percent, charging, event) in [(19, false, 1), (18, false, 0), (18, true, 0), (19, false, 1)] as [(Int, Bool, Int64)] {
      power.change(percent, charging: charging)
      try await eventually("\(percent) \(charging)") { told(packets).last == [Int64(percent), charging ? 1 : 0, event] }
    }
    // A new connection isn't a new event.
    let again = Mutex<[Packet]>([]), next = MacBatteryHandler(power: FakePower(15)) { memory }
    await next.connected { packet in again.withLock { $0.append(packet) } }
    try await eventually("sent") { told(again) == [[15, 0, 0]] }
    let other = Mutex<[Packet]>([]), stranger = MacBatteryHandler(power: FakePower(15)) { LowMacBattery() }
    await stranger.connected { packet in other.withLock { $0.append(packet) } }
    try await eventually("sent to the other") { told(other) == [[15, 0, 1]] }
  }

  // MARK: Ringing

  @Test func ringsThePhone() async throws {
    let phone = try SimulatedPhone(), id = await phone.identity.id
    let harness = try await Harness(paired: [trusted(await phone.identity)], handlers: { _ in [FindPhoneHandler()] })
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    await #expect(throws: ManagerError.notConnected) { try await harness.manager.ring(id) }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    #expect(harness.device(id)?.abilities.contains(.ring) == true)
    try await harness.manager.ring(id)
    #expect(try await phone.received("kdeconnect.findmyphone.request").body.isEmpty)
    await phone.disconnect()
    try await harness.waitFor("gone", id) { $0.connection != .connected }
    #expect(harness.device(id)?.abilities.isEmpty == true)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func ringsOnlyPhonesThatCan() async throws {
    var faults = Faults()
    faults.incoming = ["kdeconnect.ping"]
    let phone = try SimulatedPhone(faults: faults), id = await phone.identity.id
    let harness = try await Harness(paired: [trusted(await phone.identity)])
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    #expect(harness.device(id)?.abilities.isEmpty == true)
    await harness.manager.stop()
    await phone.stop()
  }

  // MARK: Ping

  @Test(arguments: [("Hello", "Hello"), (nil, "Ping!"), ("  \n", "Ping!")] as [(String?, String)])
  func receivedPingNotifies(message: String?, body: String) async {
    let handler = PingHandler(deviceName: "Test Phone", notifier: notifier)
    await handler.receive(Packet(type: "kdeconnect.ping", body: message.map { ["message": .string($0)] } ?? [:]))
    #expect(await notifier.notices == [.init(title: "Test Phone", body: body)])
  }

  // MARK: With a phone

  @Test func workWithAConnectedPhone() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let pinger = PingHandler(deviceName: "Test Phone", notifier: notifier)
    let manager = Mutex<ConnectionManager?>(nil)
    let harness = try await Harness(paired: [trusted(await phone.identity)], handlers: { [self] context in
      [batteryHandler { level in await manager.withLock { $0 }?.updateBattery(level, for: context.id) }, pinger]
    })
    manager.withLock { $0 = harness.manager }
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)

    try await phone.send(battery(64, charging: true))
    try await harness.waitFor("battery", id) { $0.battery == BatteryLevel(percent: 64, charging: true) }
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await eventually("pinged") { await notifier.notices == [.init(title: "Test Phone", body: "Ping!")] }
    try await harness.manager.send(Packet(type: "kdeconnect.ping"), to: id)
    #expect(try await phone.received("kdeconnect.ping").body.isEmpty)

    await phone.disconnect()
    try await harness.waitFor("battery cleared", id) { $0.connection != .connected && $0.battery == nil }
    // Too late: it is from the connection that ended.
    await harness.manager.updateBattery(BatteryLevel(percent: 1, charging: false), for: id)
    try await Task.sleep(for: .milliseconds(30))
    #expect(harness.device(id)?.battery == nil)
    await harness.manager.stop()
    await phone.stop()
  }
}
