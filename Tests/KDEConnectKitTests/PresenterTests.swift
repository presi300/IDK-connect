import CoreGraphics
import Synchronization
import Testing
@testable import KDEConnectKit

struct PresenterTests {
  private final class Dot: SlidePointer {
    private let list = Mutex<[String]>([])
    var events: [String] { list.withLock { $0 } }
    func move(by change: CGVector) async { list.withLock { $0.append("\(change.dx) \(change.dy)") } }
    func hide() async { list.withLock { $0.append("hide") } }
  }
  private let sink = FakeSink(), dot = Dot()

  private func handler() async -> RemoteInputHandler {
    let handler = RemoteInputHandler(sink: sink, slides: dot, clock: ContinuousClock())
    await handler.connected { _ in }
    return handler
  }
  private func point(_ body: [String: JSONValue]) -> Packet { Packet(type: "kdeconnect.presenter", body: body) }

  @Test func movesTheDotAndNotTheMouse() async {
    let handler = await handler()
    await handler.receive(point(["dx": .double(0.25), "dy": .double(-0.5)]))
    // Without a fraction, it may come as a whole number.
    await handler.receive(point(["dx": .int(0), "dy": .double(0.5)]))
    await handler.receive(point(["stop": .bool(true)]))
    #expect(dot.events == ["0.25 -0.5", "0.0 0.5", "hide"] && sink.events.isEmpty)
  }

  @Test func ignoresWhatMakesNoSense() async {
    let handler = await handler()
    await handler.receive(point([:]))
    await handler.receive(point(["dx": .string("x")]))
    await handler.receive(point(["dx": .double(1e300), "dy": .double(.nan)]))
    #expect(dot.events == ["1.0 0.0"])
  }

  @Test func theDotGoesWhenThePhoneDoes() async {
    let handler = await handler()
    await handler.disconnected()
    #expect(dot.events == ["hide"])
    await handler.receive(point(["dx": .double(0.1)]))
    #expect(dot.events == ["hide"])
  }

  /// Mac apps zoom with Command.
  @Test(arguments: ["+", "-"]) func zooms(key: String) {
    var translator = InputTranslator()
    let surface = InputSurface(pointer: .zero, displays: [])
    func events(_ body: [String: JSONValue]) -> [InputEvent] { translator.translate(Packet(type: "kdeconnect.mousepad.request", body: body), on: surface, at: .zero) }
    #expect(events(["key": .string(key), "ctrl": .bool(true)]) == [.shortcut(Character(key), .command)])
    #expect(events(["key": .string(key), "ctrl": .bool(true), "alt": .bool(true)]) == [.shortcut(Character(key), [.control, .option])])
    #expect(events(["key": .string("a"), "ctrl": .bool(true)]) == [.shortcut("a", .control)])
  }
}
