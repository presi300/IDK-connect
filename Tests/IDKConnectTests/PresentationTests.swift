import AppKit
import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

@MainActor @Suite(.timeLimit(.minutes(1)))
struct PresentationTests {
  private let screen = CGRect(x: 1000, y: 0, width: 2000, height: 1000)

  @Test func startsInTheMiddleAndStaysOnTheScreen() async {
    var shown: [CGPoint?] = []
    let slides = MacSlidePointer(screen: { [screen] in screen }, show: { shown.append($0) })
    // The same turn moves it as far across as down. Down is a smaller y on the Mac.
    await slides.move(by: CGVector(dx: 0.1, dy: 0.1))
    #expect(shown == [CGPoint(x: 2200, y: 300)])
    await slides.move(by: CGVector(dx: 1, dy: 1))
    #expect(shown.last == CGPoint(x: 3000, y: 0))
    await slides.hide()
    #expect(shown.last == .some(nil))
    await slides.move(by: .zero)
    #expect(shown.last == CGPoint(x: 2000, y: 500))
  }

  /// The phone's last word may get lost.
  @Test func goesAwayWhenNothingMoreComes() async throws {
    var shown: [CGPoint?] = []
    let slides = MacSlidePointer(screen: { [screen] in screen }, patience: .milliseconds(30), show: { shown.append($0) })
    await slides.move(by: .zero)
    for _ in 0..<500 where shown.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(shown == [CGPoint(x: 2000, y: 500), nil])
  }

  @Test func theAudienceSeesIt() {
    #expect(MacSlidePointer.audience([.init(frame: screen, isBuiltIn: true), .init(frame: .zero, isBuiltIn: false)], main: screen) == .zero)
    #expect(MacSlidePointer.audience([.init(frame: screen, isBuiltIn: true)], main: screen) == screen)
    #expect(MacSlidePointer.audience([], main: nil) == nil)
  }

  @Test(arguments: [
    ("com.apple.iWork.Keynote", InputEvent.shortcut("p", [.option, .command])), ("com.microsoft.Powerpoint", .key(code: 36, [.shift, .command])),
    ("com.apple.Preview", .shortcut("f", [.shift, .command])), ("org.libreoffice.script", .key(code: 96, [])),
  ]) func startsThePresentation(app: String, expected: InputEvent) {
    #expect(MacInput.adapted(.key(code: 96, []), to: app) == expected)
    #expect(MacInput.adapted(.key(code: 96, .shift), to: app) == .key(code: 96, .shift))
    #expect(MacInput.adapted(.key(code: 121, []), to: app) == .key(code: 121, []))
  }

  @Test func offeredTogetherWithControl() async throws {
    let app = try AppHarness(), phone = try SimulatedPhone()
    app.permission.isGranted = true
    var settings = DeviceSettings()
    settings.remoteInput = true
    try await app.start(phone, settings: settings)
    #expect(await phone.peerCapabilities.incoming.contains("kdeconnect.presenter"))
    try await phone.send(Packet(type: "kdeconnect.presenter", body: ["dx": .double(0.5), "dy": .double(0)]))
    try await app.soon("moved") { app.slides.moves == [CGVector(dx: 0.5, dy: 0)] }
    await phone.disconnect()
    try await app.soon("hidden") { app.slides.hides > 0 }
    await app.stop(phone)
  }
}
