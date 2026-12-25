import Foundation
import KDEConnectKit
import SimulatedPhone
import Synchronization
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

  private func run(_ line: String) async -> (isGood: Bool, output: [String], errors: [String]) {
    let all = Mutex<[CommandOutput]>([])
    let isGood = await MacCommandRunner().run(.custom(line: line)) { some in all.withLock { $0.append(some) } }
    let some = all.withLock { $0 }
    return (isGood, some.filter { !$0.isError }.flatMap(\.lines), some.filter(\.isError).flatMap(\.lines))
  }

  @Test func customCommands() async {
    var result = await run("echo one; echo 'zwei ü'; echo wrong >&2; printf last; exit 3")
    #expect(!result.isGood && result.output == ["one", "zwei ü", "last"] && result.errors == ["wrong"])
    result = await run("cd /usr && pwd")
    #expect(result.isGood && result.output == ["/usr"])
    result = await run("pwd")
    #expect(result.output == [URL.homeDirectory.path])
  }

  /// The phone needs no more, and must not be flooded.
  @Test func longOutputIsCut() async {
    let result = await run("seq 1 100000; printf 'x%.0s' {1..5000}")
    #expect(result.isGood && result.output.count == OutputReader.mostLines + 1 && result.output.last == "…")
    #expect(await run("printf 'x%.0s' {1..5000}").output.first?.count == OutputReader.longestLine)
  }

  /// What it leaves behind keeps the pipe open.
  @Test func endsWhenItLeavesSomethingRunning() async {
    let start = ContinuousClock.now
    let result = await run("sleep 20 & echo done")
    #expect(result.isGood && result.output == ["done"] && ContinuousClock.now - start < .seconds(10))
  }

  @Test func stoppingEndsAllOfIt() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "idk-stop-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let task = Task { await run("(sleep 1.5; touch '\(file.path)') & sleep 20; true") }
    try await Task.sleep(for: .milliseconds(500))
    task.cancel()
    #expect(await !task.value.isGood)
    try await Task.sleep(for: .milliseconds(1500))
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test func customCommandsAreWrittenHere() throws {
    let model = try AppHarness().model
    #expect(!model.saveCustomCommand(nil, named: " ", line: "echo") && !model.saveCustomCommand(nil, named: "Echo", line: "\n"))
    #expect(model.saveCustomCommand(nil, named: "Echo", line: " echo 1 ") && model.saveCustomCommand(nil, named: "Also", line: "echo 1"))
    #expect(model.commands.map(\.action) == [.custom(line: "echo 1"), .custom(line: "echo 1")])
    let id = model.commands[0].id
    #expect(model.saveCustomCommand(id, named: "Two", line: "echo 2"))
    #expect(model.commands[0] == MacCommand(id: id, name: "Two", action: .custom(line: "echo 2")))
  }
}
