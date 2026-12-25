/// Carries out input on this Mac.
public protocol InputSink: Sendable {
  /// Whether macOS lets us.
  var isAllowed: Bool { get }
  func surface() -> InputSurface
  /// Returns at once. Events are carried out in the order they were given.
  func post(_ events: [InputEvent])
  /// Forgets keys and text that are still waiting.
  func discardTyping()
}

/// Lets the device move the pointer and type.
public actor RemoteInputHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.mousepad.request"]
  public static let sends: Set<String> = ["kdeconnect.mousepad.keyboardstate"]

  private let sink: any InputSink
  private let uptime: @Sendable () -> Duration
  private let log: ConnectionLog?
  private var unknownFields: Set<String> = []
  private static let knownFields: Set<String> = [
    "dx", "dy", "scroll", "singleclick", "doubleclick", "middleclick", "rightclick", "singlehold", "singlerelease",
    "key", "specialKey", "ctrl", "alt", "shift", "super",
  ]
  private var translator = InputTranslator()
  private var timing = InputTiming()

  private static let keyboardState = Packet(type: "kdeconnect.mousepad.keyboardstate", body: ["state": .bool(true)])
  private static let answerInterval: Duration = .milliseconds(15)
  private var send: (@Sendable (Packet) async throws -> Void)?
  private var answer: Task<Void, Never>?
  private var lastAnswer: Duration?

  public init(sink: any InputSink, clock: any Clock<Duration>, log: ConnectionLog? = nil) {
    self.log = log
    self.sink = sink
    uptime = stopwatch(clock)
  }

  /// Also called when a new connection replaces the old one. A release may have been lost with that one.
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    letGo()
    stopAnswering()
    self.send = send
    try? await send(Self.keyboardState)
  }

  public func receive(_ packet: Packet) async {
    // Once disconnected, nothing would release a button.
    guard send != nil, sink.isAllowed else { return }
    let time = uptime()
    let events = translator.translate(packet, on: sink.surface(), at: time)
    if !events.isEmpty { sink.post(events) }
    if packet.body["dx"] != nil {
      keepAwake(at: time)
      if let summary = timing.add(at: time) { await log?.add("remote input: \(summary)") }
    }
    // Their names only, since the values may be what the user typed. A few are enough to investigate.
    let news = Set(packet.body.keys).subtracting(Self.knownFields).subtracting(unknownFields)
    guard !news.isEmpty, unknownFields.count < 20 else { return }
    unknownFields.formUnion(news)
    await log?.add("remote input with unknown fields: \(news.sorted().prefix(20).map { String($0.prefix(40)) }.joined(separator: ", "))")
  }

  public func disconnected() {
    sink.discardTyping()
    letGo()
    stopAnswering()
  }

  /// Sends the phone something while it moves the pointer. Otherwise its Wi-Fi may rest between movements to save
  /// power, and they arrive unevenly.
  private func keepAwake(at time: Duration) {
    guard let send, answer == nil, lastAnswer.map({ time - $0 >= Self.answerInterval }) ?? true else { return }
    lastAnswer = time
    answer = Task {
      try? await send(Self.keyboardState)
      if !Task.isCancelled { answer = nil }
    }
  }

  private func stopAnswering() {
    answer?.cancel()
    answer = nil
    send = nil
  }

  private func letGo() {
    let events = translator.release(on: sink.surface(), at: uptime())
    if !events.isEmpty { sink.post(events) }
  }
}
