import Foundation
import Synchronization
import Testing
@testable import KDEConnectKit

private final class FakeRunner: CommandRunner {
  private let state = Mutex((ran: [MacCommand.Action](), stopped: 0))
  /// Whether it goes on until it is stopped.
  let waits: Bool
  let works: Bool
  init(waits: Bool = false, works: Bool = true) { (self.waits, self.works) = (waits, works) }
  var ran: [MacCommand.Action] { state.withLock { $0.ran } }
  var stopped: Int { state.withLock { $0.stopped } }
  func run(_ action: MacCommand.Action, output: @escaping @Sendable (CommandOutput) async -> Void) async -> Bool {
    state.withLock { $0.ran.append(action) }
    if case .custom(let line) = action { await output(CommandOutput(lines: [line, "2"], isError: false)) }
    guard waits else { return works }
    try? await Task.sleep(for: .seconds(60))
    state.withLock { $0.stopped += 1 }
    return false
  }
}

@Suite(.timeLimit(.minutes(1)))
final class RunCommandTests: Sendable {
  private let lock = MacCommand(id: "a", name: "Lock \"it\"", action: .lockScreen)
  private let shortcut = MacCommand(id: "b", name: "Lights", action: .shortcut(id: "0-1"))
  private let sent = Mutex<[Packet]>([])
  private let opened = Mutex(0)
  private var replies: [Packet] { sent.withLock { $0 } }

  private func request(_ body: [String: JSONValue]) -> Packet { Packet(type: "kdeconnect.runcommand.request", body: body) }
  private func start(_ list: CommandList, _ runner: any CommandRunner, log: ConnectionLog? = nil) async -> RunCommandHandler {
    let handler = RunCommandHandler(list: list, runner: runner, openList: { [self] in opened.withLock { $0 += 1 } }, log: log)
    await handler.connected { [self] packet in sent.withLock { $0.append(packet) } }
    return handler
  }
  private func names(in packet: Packet) throws -> [String: [String: String]] {
    try JSONDecoder().decode([String: [String: String]].self, from: Data(try #require(packet.string("commandList")).utf8))
  }

  /// The phone expects the list as text within the packet.
  @Test func sendsTheListAndItsChanges() async throws {
    let list = CommandList([lock])
    let handler = await start(list, FakeRunner())
    #expect(replies.count == 1 && replies[0].type == "kdeconnect.runcommand" && replies[0].bool("canAddCommand") == true)
    #expect(try names(in: replies[0]) == ["a": ["name": "Lock \"it\"", "command": "Lock the screen"]])
    await handler.receive(request(["requestCommandList": .bool(true)]))
    #expect(replies.count == 2)
    list.set([lock, shortcut])
    try await eventually("changed") { replies.count == 3 }
    #expect(try names(in: replies[2])["b"] == ["name": "Lights", "command": "Shortcut"])
    await handler.disconnected()
    list.set([])
    try await Task.sleep(for: .milliseconds(30))
    #expect(replies.count == 3)
  }

  @Test func runsOnlyWhatIsOnTheList() async throws {
    let runner = FakeRunner(), log = ConnectionLog()
    let handler = await start(CommandList([lock]), runner, log: log)
    await handler.receive(request(["key": .string("a")]))
    try await eventually("finished") { replies.last?.bool("commandFinished") == true }
    #expect(runner.ran == [.lockScreen])
    let started = try #require(replies.first { $0.bool("commandStarted") == true })
    #expect(started.type == "kdeconnect.runcommand.output" && started.string("command") == "Lock \"it\"")
    #expect(started.int("id") == replies.last?.int("id") && replies.last?.bool("success") == true)

    let before = replies.count
    await handler.receive(request(["key": .string("rm -rf /")]))
    await handler.receive(request(["key": .string("b"), "command": .string("rm -rf /")]))
    // The phone's list is an old one.
    #expect(runner.ran.count == 1 && replies.dropFirst(before).map(\.type) == ["kdeconnect.runcommand", "kdeconnect.runcommand"])
    #expect(await !log.text().contains("Lock \""))
  }

  @Test func saysWhenItDidNotWork() async throws {
    let handler = await start(CommandList([shortcut]), FakeRunner(works: false))
    await handler.receive(request(["key": .string("b")]))
    try await eventually("finished") { replies.last?.bool("commandFinished") == true }
    #expect(replies.last?.bool("success") == false && replies.contains { $0.bool("commandOutput") == true && $0.strings("stderr")?.count == 1 })
  }

  @Test func tellsWhatACustomCommandWrites() async throws {
    let handler = await start(CommandList([MacCommand(id: "c", name: "Uptime", action: .custom(line: "secret"))]), FakeRunner())
    // The phone keeps the list, so what the command does stays here.
    #expect(try names(in: replies[0])["c"] == ["name": "Uptime", "command": "Custom command"])
    await handler.receive(request(["key": .string("c")]))
    try await eventually("finished") { replies.last?.bool("commandFinished") == true }
    #expect(replies.map { $0.strings("stdout") ?? [] }.filter { !$0.isEmpty } == [["secret", "2"]])
  }

  @Test func stops() async throws {
    let runner = FakeRunner(waits: true)
    let handler = await start(CommandList([shortcut]), runner)
    await handler.receive(request(["key": .string("b")]))
    await handler.receive(request(["key": .string("b")]))
    try await eventually("running") { runner.ran.count == 2 }
    await handler.receive(request(["stop": .bool(true)]))
    try await eventually("stopped") { runner.stopped == 2 && replies.filter { $0.bool("commandFinished") == true }.count == 2 }
  }

  /// A phone in a pocket may press the same thing again and again.
  @Test func runsOnlyAFewAtOnce() async throws {
    let runner = FakeRunner(waits: true)
    let handler = await start(CommandList([shortcut]), runner)
    for _ in 0..<30 { await handler.receive(request(["key": .string("b")])) }
    try await eventually("running") { runner.ran.count == RunCommandHandler.mostAtOnce }
    try await Task.sleep(for: .milliseconds(30))
    #expect(runner.ran.count == RunCommandHandler.mostAtOnce)
    await handler.receive(request(["stop": .bool(true)]))
  }

  @Test func addingOpensTheListHere() async {
    let handler = await start(CommandList(), FakeRunner())
    await handler.receive(request(["setup": .bool(true)]))
    #expect(opened.withLock { $0 } == 1)
  }

  @Test func offByDefaultAndSaved() throws {
    #expect(!DeviceSettings().runsCommands)
    #expect(try !JSONDecoder().decode(DeviceSettings.self, from: Data("{}".utf8)).runsCommands)
    let all = [lock, shortcut, MacCommand(id: "c", name: "C", action: .custom(line: "echo 1"))]
    #expect(try JSONDecoder().decode([MacCommand].self, from: JSONEncoder().encode(all)) == all)
  }
}
