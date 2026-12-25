import Foundation
import KDEConnectKit
import SimulatedPhone
import Testing
@testable import IDKConnect

@MainActor @Suite(.timeLimit(.minutes(1)))
struct CommandTests {
  @Test func phoneRunsWhatIsOnTheList() async throws {
    let app = try AppHarness(), phone = try SimulatedPhone(), model = app.model
    var settings = DeviceSettings()
    settings.runsCommands = true
    model.addCommand(named: "Lock", .lockScreen)
    try await app.start(phone, settings: settings)
    #expect(try await phone.received("kdeconnect.runcommand").string("commandList")?.contains("Lock the screen") == true)
    try await phone.send(Packet(type: "kdeconnect.runcommand.request", body: ["key": .string(model.commands[0].id)]))
    try await app.soon("ran") { app.runner.ran == [.lockScreen] }
    var opened = 0
    model.openSettings = { opened += 1 }
    try await phone.send(Packet(type: "kdeconnect.runcommand.request", body: ["setup": .bool(true)]))
    try await app.soon("opened") { opened == 1 && model.settingsPage == AppModel.commandsPage }
    await app.stop(phone)
  }

  @Test func offUntilTurnedOn() async throws {
    let app = try AppHarness(), phone = try SimulatedPhone()
    app.model.addCommand(named: "Lock", .lockScreen)
    try await app.start(phone)
    #expect(await !phone.peerCapabilities.incoming.contains("kdeconnect.runcommand.request"))
    try await phone.send(Packet(type: "kdeconnect.runcommand.request", body: ["key": .string(app.model.commands[0].id)]))
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await app.soon("the ping came after it") { !app.banners.notices.isEmpty }
    #expect(app.runner.ran.isEmpty)
    await app.stop(phone)
  }

  @Test func theListIsKept() throws {
    let app = try AppHarness(), defaults = MemoryDefaults()
    func open() throws -> AppModel { try AppModel(manager: app.manager, notifier: app.banners, defaults: defaults, pasteboard: app.pasteboard) }
    let model = try open()
    model.addCommand(named: "Lock", .lockScreen)
    model.addCommand(named: "Again", .lockScreen)
    model.addCommand(named: "Lights", .shortcut(id: "1"))
    #expect(model.commands.map(\.name) == ["Lock", "Lights"])
    model.renameCommand(model.commands[1].id, to: "  Evening ")
    model.renameCommand(model.commands[0].id, to: " ")
    #expect(try open().commands == model.commands && model.commands.map(\.name) == ["Lock", "Evening"])
    model.removeCommand(model.commands[0].id)
    let list = CommandList(), later = try open()
    later.commandList = list
    #expect(list.commands.map(\.name) == ["Evening"])
  }

  @Test func readsTheListOfShortcuts() {
    let id = "0A1B2C3D-0000-1111-2222-333344445555"
    #expect(MacCommandRunner.parse("Lights (\(id))\nTimer (5 min) (\(id))\nsomething else\n")
      == [Shortcut(id: id, name: "Lights"), Shortcut(id: id, name: "Timer (5 min)")])
  }

  /// With harmless programs.
  @Test func programsEndWellOrNotOrAreStopped() async {
    #expect(await MacCommandRunner.start("/usr/bin/true", []))
    #expect(await !MacCommandRunner.start("/usr/bin/false", []))
    #expect(await !MacCommandRunner.start("/nowhere", []))
    let start = ContinuousClock.now
    let task = Task { await MacCommandRunner.start("/bin/sleep", ["30"]) }
    try? await Task.sleep(for: .milliseconds(50))
    task.cancel()
    #expect(await !task.value)
    #expect(ContinuousClock.now - start < .seconds(10))
  }
}
