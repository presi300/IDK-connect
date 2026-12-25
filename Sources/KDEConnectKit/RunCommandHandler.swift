import Foundation

/// Lets the device run what is on the list, and nothing else.
public actor RunCommandHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.runcommand.request"]
  public static let sends: Set<String> = ["kdeconnect.runcommand", "kdeconnect.runcommand.output"]
  static let mostAtOnce = 10

  private let list: CommandList
  private let runner: any CommandRunner
  private let openList: @Sendable () async -> Void
  private let log: ConnectionLog?
  private var send: (@Sendable (Packet) async throws -> Void)?
  private var following: Task<Void, Never>?
  private var running: [Int64: Task<Void, Never>] = [:]
  private var lastID: Int64 = 0

  /// `openList` shows the list on this Mac, when the user wants to add something.
  public init(list: CommandList, runner: any CommandRunner, openList: @escaping @Sendable () async -> Void, log: ConnectionLog? = nil) {
    self.list = list
    self.runner = runner
    self.openList = openList
    self.log = log
  }

  deinit { following?.cancel() }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    self.send = send
    following?.cancel()
    let changes = list.changes
    following = Task { [weak self] in
      for await _ in changes { await self?.sendList() }
    }
    await sendList()
  }

  /// What runs goes on, as the connection may only be gone for a moment.
  public func disconnected() {
    following?.cancel()
    send = nil
  }

  public func receive(_ packet: Packet) async {
    guard send != nil else { return }
    if let key = packet.string("key") {
      // The device's list may be an old one.
      guard let command = list.commands.first(where: { $0.id == key }) else { return await sendList() }
      await run(command)
    } else if packet.bool("requestCommandList") == true {
      await sendList()
    } else if packet.bool("stop") == true {
      for task in running.values { task.cancel() }
    } else if packet.bool("setup") == true {
      await openList()
    }
  }

  private func run(_ command: MacCommand) async {
    guard running.count < Self.mostAtOnce else { return }
    lastID += 1
    let id = lastID
    running[id] = Task {
      await report(id, ["commandStarted": .bool(true), "command": .string(command.name)])
      let works = await runner.run(command.action) { [weak self] in await self?.report(id, $0) }
      if !works, !Task.isCancelled { await report(id, CommandOutput(lines: ["It didn't work on the Mac."], isError: true)) }
      await report(id, ["commandFinished": .bool(true), "success": .bool(works)])
      running[id] = nil
    }
    await log?.add("ran a command for the phone")
  }

  private func report(_ id: Int64, _ output: CommandOutput) async {
    let lines = JSONValue.array(output.lines.map { .string($0) }), none = JSONValue.array([])
    await report(id, ["commandOutput": .bool(true), "stdout": output.isError ? none : lines, "stderr": output.isError ? lines : none])
  }

  private func report(_ id: Int64, _ body: [String: JSONValue]) async {
    try? await send?(Packet(type: "kdeconnect.runcommand.output", body: body.merging(["id": .int(id)]) { $1 }))
  }

  private func sendList() async {
    let commands = list.commands.map { ($0.id, JSONValue.object(["name": .string($0.name), "command": .string($0.action.title)])) }
    // The protocol wants the list as text.
    guard let data = try? JSONEncoder().encode(JSONValue.object(Dictionary(commands) { $1 })) else { return }
    try? await send?(Packet(type: "kdeconnect.runcommand", body: ["commandList": .string(String(decoding: data, as: UTF8.self)), "canAddCommand": .bool(true)]))
  }
}
