/// Speakers, headphones or something else this Mac can play on.
public struct SoundOutput: Sendable, Equatable, Identifiable {
  public let id: String
  public var name: String
  /// 0 to 100, or nil if it has none that can be changed.
  public var volume: Int?
  public var isMuted: Bool
  /// Whether sound goes there now.
  public var isDefault: Bool

  public init(id: String, name: String, volume: Int?, isMuted: Bool, isDefault: Bool) {
    self.id = id
    self.name = name
    self.volume = volume
    self.isMuted = isMuted
    self.isDefault = isDefault
  }
}

public protocol SoundOutputs: Sendable {
  func outputs() async -> [SoundOutput]
  /// Also unmutes it, unless `volume` is 0.
  func setVolume(_ volume: Int, of id: String) async
  func setMuted(_ isMuted: Bool, _ id: String) async
  /// Sends this Mac's sound there.
  func choose(_ id: String) async
  /// Says that something changed. A new stream for each access.
  var changes: AsyncStream<Void> { get }
}

/// Lets the device change the volume of each output, and choose one.
public actor SoundOutputHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.systemvolume.request"]
  public static let sends: Set<String> = ["kdeconnect.systemvolume"]
  /// Changes come in dozens while a slider moves.
  private static let collectTime: Duration = .milliseconds(100)

  /// What the device was told last. nil for what it has to hear in any case.
  private struct Told {
    let id, name: String
    var volume: Int?
    var isMuted: Bool?
    var isDefault: Bool?
  }

  private let sound: any SoundOutputs
  private let clock: any Clock<Duration>
  private var send: (@Sendable (Packet) async throws -> Void)?
  private var told: [Told] = []
  private var tasks: [Task<Void, Never>] = []
  private var wake: AsyncStream<Void>.Continuation?

  public init(outputs: any SoundOutputs, clock: any Clock<Duration>) {
    sound = outputs
    self.clock = clock
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    disconnected()
    self.send = send
    let (news, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    self.wake = wake
    let changes = sound.changes
    tasks = [
      Task { for await _ in changes { wake.yield() } },
      Task { [weak self, clock] in
        for await _ in news {
          try? await clock.sleep(for: Self.collectTime)
          if Task.isCancelled { return }
          await self?.report()
        }
      },
    ]
    await sendList(await sound.outputs())
  }

  public func disconnected() {
    for task in tasks { task.cancel() }
    tasks = []
    wake?.finish()
    wake = nil
    send = nil
    told = []
  }

  public func receive(_ packet: Packet) async {
    guard send != nil else { return }
    if packet.bool("requestSinks") == true { return await sendList(await sound.outputs()) }
    guard let id = packet.string("name"), let index = told.firstIndex(where: { $0.id == id }) else { return }
    if let volume = packet.double("volume"), volume.isFinite {
      told[index].volume = nil
      await sound.setVolume(Int(min(max(volume, 0), 100)), of: id)
    } else if let isMuted = packet.bool("muted") {
      told[index].isMuted = nil
      await sound.setMuted(isMuted, id)
    } else if packet.bool("enabled") == true, told[index].isDefault != true {
      // The device also asks for the one it shows as chosen, whenever that changes. By then it may be out of date.
      told[index].isDefault = nil
      await sound.choose(id)
    }
    // Also if nothing changed, because then the device shows something wrong.
    wake?.yield()
  }

  private func report() async {
    let now = await sound.outputs()
    guard send != nil else { return }
    guard now.map(\.id) == told.map(\.id), now.map(\.name) == told.map(\.name) else { return await sendList(now) }
    var packets: [(isChosen: Bool, body: [String: JSONValue])] = []
    for (old, new) in zip(told, now) {
      var body: [String: JSONValue] = [:]
      if old.volume != Self.shown(new.volume) { body["volume"] = .int(Int64(Self.shown(new.volume))) }
      if old.isMuted != new.isMuted { body["muted"] = .bool(new.isMuted) }
      if old.isDefault != new.isDefault { body["enabled"] = .bool(new.isDefault) }
      guard !body.isEmpty else { continue }
      body["name"] = .string(new.id)
      packets.append((body["enabled"] == .bool(true), body))
    }
    remember(now)
    // The chosen one last. While two were chosen, the device would ask for the old one.
    for packet in packets.filter({ !$0.isChosen }) + packets.filter(\.isChosen) { await tell(packet.body) }
  }

  private func sendList(_ outputs: [SoundOutput]) async {
    guard send != nil else { return }
    remember(outputs)
    await tell(["sinkList": .array(outputs.map { output in
      .object(["name": .string(output.id), "description": .string(output.name), "volume": .int(Int64(Self.shown(output.volume))), "maxVolume": .int(100),
               "muted": .bool(output.isMuted), "enabled": .bool(output.isDefault)])
    })])
  }

  private func remember(_ outputs: [SoundOutput]) {
    told = outputs.map { Told(id: $0.id, name: $0.name, volume: Self.shown($0.volume), isMuted: $0.isMuted, isDefault: $0.isDefault) }
  }

  private func tell(_ body: [String: JSONValue]) async { try? await send?(Packet(type: "kdeconnect.systemvolume", body: body)) }

  /// The device always shows a slider.
  private static func shown(_ volume: Int?) -> Int { volume ?? 100 }
}
