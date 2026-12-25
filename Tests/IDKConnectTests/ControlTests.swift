import AppKit
@testable import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

@MainActor final class FakePointer: PointerHolder {
  private(set) var events: [String] = []
  func hold(in area: CGRect?) { events.append("hold") }
  func letGo() { events.append("let go") }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ControlTests {
  private let app: AppHarness, phone: SimulatedPhone
  private let pointer = FakePointer(), workspace = NotificationCenter(), distributed = NotificationCenter()

  init() throws {
    app = try AppHarness()
    phone = try SimulatedPhone()
  }

  private func start() async throws -> ControlModel {
    try await app.start(phone)
    app.model.pointer = pointer
    app.model.controlPhone(try app.device)
    return try #require(app.model.phoneControl)
  }

  /// What the phone gets, except for movements and the packets named.
  private func bodies(_ count: Int) async throws -> [String] {
    var names: [String] = []
    for _ in 0..<count {
      let packet = try await phone.received("kdeconnect.mousepad.request")
      names.append(packet.string("key").map { "key \($0)\(packet.bool("ctrl") == true ? " ctrl" : "")" }
        ?? packet.int("specialKey").map { "special \($0)\(packet.bool("shift") == true ? " shift" : "")\(packet.bool("ctrl") == true ? " ctrl" : "")\(packet.bool("alt") == true ? " alt" : "")" }
        ?? packet.body.keys.sorted().joined(separator: ","))
    }
    return names
  }
  /// Everything sent before this has arrived once the mark has.
  private func nothingMore() async throws {
    try await Task.sleep(for: .milliseconds(40))
    try await app.manager.send(Packet(type: "kdeconnect.mousepad.request", body: ["mark": .bool(true)]), to: phone.identity.id)
    #expect(try await bodies(1) == ["mark"])
  }

  // MARK: Pointer

  @Test func draggingMoves() async throws {
    let control = try await start()
    control.press(clicks: 1)
    control.drag(x: 10, y: 4)
    control.lift()
    let packet = try await phone.received("kdeconnect.mousepad.request")
    #expect(packet.int("dx") == 15 && packet.int("dy") == 6)
    control.move(x: 50, y: 50)
    try await nothingMore()
    #expect(pointer.events.isEmpty)
    await app.stop(phone)
  }

  @Test func oneClickSendsNothingAndTwoTap() async throws {
    let control = try await start()
    control.press(clicks: 1)
    control.lift()
    try await nothingMore()
    #expect(control.hasKeys)
    for clicks in 2...4 {
      control.press(clicks: clicks)
      control.lift()
    }
    #expect(try await bodies(2) == ["singleclick", "singleclick"])
    try await nothingMore()
    await app.stop(phone)
  }

  /// Several quick strokes are not double clicks.
  @Test func strokesInARowMove() async throws {
    let control = try await start()
    for clicks in 1...3 {
      control.press(clicks: clicks)
      control.drag(x: 20, y: 0)
      control.lift()
      #expect(try await bodies(1) == ["dx,dy"])
    }
    try await nothingMore()
    await app.stop(phone)
  }

  @Test(arguments: [true, false]) func holdingThenDragging(byWaiting: Bool) async throws {
    let control = try await start()
    control.holdTime = byWaiting ? .milliseconds(20) : .seconds(60)
    control.press(clicks: 1)
    control.lift()
    control.press(clicks: 2)
    if byWaiting { #expect(try await bodies(1) == ["singlehold"]) }
    control.drag(x: 6, y: 0)
    control.lift()
    #expect(try await bodies(byWaiting ? 2 : 3) == (byWaiting ? [] : ["singlehold"]) + ["dx,dy", "singlerelease"])
    await app.stop(phone)
  }

  @Test func lockedPointer() async throws {
    let control = try await start()
    control.lock()
    control.lock()
    #expect(control.isLocked && control.hasKeys && pointer.events == ["hold"])
    control.move(x: 4, y: 0)
    #expect(try await bodies(1) == ["dx,dy"])
    control.press(clicks: 1)
    control.drag(x: 2, y: 0)
    control.lift()
    #expect(try await bodies(1) == ["singleclick"])
    control.press(clicks: 1)
    control.drag(x: 5, y: 0)
    control.lift()
    #expect(try await bodies(3) == ["singlehold", "dx,dy", "singlerelease"])
    control.stop()
    control.stop()
    #expect(!control.isLocked && !control.hasKeys && pointer.events == ["hold", "let go"])
    control.move(x: 90, y: 0)
    control.type("late")
    try await nothingMore()
    await app.stop(phone)
  }

  @Test func buttonsAndScrolling() async throws {
    let control = try await start()
    for button in [PhoneButton.back, .home, .recents] { control.press(button) }
    control.scroll(y: 20)
    #expect(try await bodies(5) == ["backclick", "middleclick", "forwardclick", "singlehold", "dx,dy"])
    control.endScroll()
    #expect(try await bodies(2) == ["singlerelease", "dx,dy"])
    await app.stop(phone)
  }

  /// A wheel never says that it has stopped.
  @Test func wheelEndsByItself() async throws {
    let control = try await start()
    control.scroll(y: 20, isWheel: true)
    #expect(try await bodies(4) == ["singlehold", "dx,dy", "singlerelease", "dx,dy"])
    try await nothingMore()
    await app.stop(phone)
  }

  private func scrolling(_ y: Int32, phase: Int64 = 0, momentum: Int64 = 0, unit: CGScrollEventUnit = .pixel) throws -> NSEvent {
    let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1, wheel1: y, wheel2: 0, wheel3: 0))
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
    return try #require(NSEvent(cgEvent: event))
  }

  /// The phone goes on scrolling by itself, so what macOS adds afterwards must not be sent.
  @Test func fingersOnTheTrackpad() async throws {
    let area = area(try await start())
    area.scrollWheel(with: try scrolling(30, phase: 1))
    #expect(try await bodies(2) == ["singlehold", "dx,dy"])
    try await Task.sleep(for: .milliseconds(250))
    try await nothingMore()
    area.scrollWheel(with: try scrolling(0, phase: 4))
    #expect(try await bodies(2) == ["singlerelease", "dx,dy"])
    area.scrollWheel(with: try scrolling(60, momentum: 1))
    area.scrollWheel(with: try scrolling(60, momentum: 2))
    try await nothingMore()
    area.scrollWheel(with: try scrolling(2, unit: .line))
    #expect(try await bodies(4) == ["singlehold", "dx,dy", "singlerelease", "dx,dy"])
    await app.stop(phone)
  }

  enum Way: CaseIterable { case optionEscape, otherWindow, closed, sleep, displaySleep, screenLocked, otherUser, disconnected, unpaired, notKeepingUp }

  @Test(arguments: Way.allCases) func everyWayOutLetsGo(_ way: Way) async throws {
    let control = try await start()
    control.showsSteps = false
    let window = try await inWindow(control)
    control.lock()
    control.press(clicks: 1)
    control.drag(x: 5, y: 0)
    #expect(try await bodies(2) == ["singlehold", "dx,dy"])
    switch way {
    case .optionEscape: window.window.sendEvent(try key(53, "\u{1b}", .option))
    case .otherWindow: NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window.window)
    case .closed: window.window.close()
    case .sleep: workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    case .displaySleep: workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    case .screenLocked: distributed.post(name: .init("com.apple.screenIsLocked"), object: nil)
    case .otherUser: workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
    case .disconnected: await phone.disconnect()
    case .unpaired: app.model.unpair(try app.device)
    case .notKeepingUp: for _ in 0..<5000 { control.type("x") }
    }
    try await app.soon("let go") { pointer.events == ["hold", "let go"] }
    #expect(!control.isLocked)
    switch way {
    case .disconnected, .unpaired: break
    case .notKeepingUp:
      #expect(control.notice == "Test Phone isn't keeping up.")
      while try await bodies(1) != ["singlerelease"] {}
    default: #expect(try await bodies(1) == ["singlerelease"])
    }
    await app.stop(phone)
  }

  @Test func needsLockingAgainAfterReconnecting() async throws {
    let control = try await start()
    control.lock()
    await phone.disconnect()
    try await app.soon("gone") { !control.isConnected }
    control.lock()
    control.type("late")
    #expect(!control.isLocked && pointer.events == ["hold", "let go"])
    try await app.connect(phone)
    try await app.soon("back") { control.isConnected }
    #expect(!control.isLocked)
    try await nothingMore()
    await app.stop(phone)
  }

  @Test func closesWhenUnpaired() async throws {
    let control = try await start()
    var closed = 0
    app.model.closeControl = { closed += 1 }
    app.model.unpair(try app.device)
    try await app.soon("closed") { closed == 1 && app.model.phoneControl == nil }
    #expect(!control.isConnected)
    await app.stop(phone)
  }

  @Test func opensOnce() async throws {
    let control = try await start()
    var opened = 0
    app.model.openControl = { opened += 1 }
    app.model.controlPhone(try app.device)
    #expect(app.model.phoneControl === control && opened == 1)
    await app.stop(phone)
  }

  @Test func stepsAreShownOnce() async throws {
    let control = try await start()
    #expect(control.showsSteps)
    control.showsSteps = false
    app.model.controlClosed()
    app.model.controlPhone(try app.device)
    #expect(app.model.phoneControl?.showsSteps == false)
    app.model.phoneControl?.showsSteps = true
    #expect(app.model.phoneControl?.showsSteps == true)
    await app.stop(phone)
  }

  /// Pressing a trackpad often moves it a little.
  @Test func slightMovementStillTaps() async throws {
    let control = try await start()
    control.press(clicks: 1)
    control.drag(x: 1, y: 1)
    control.lift()
    control.press(clicks: 2)
    control.drag(x: 1, y: 0)
    control.lift()
    var got: [String] = []
    while got.last != "singleclick" { got += try await bodies(1) }
    #expect(got.allSatisfy { ["dx,dy", "singleclick"].contains($0) })
    try await nothingMore()
    await app.stop(phone)
  }

  @Test func noticeGoesOnceItWorksAgain() async throws {
    let control = try await start()
    control.press(clicks: 1)
    control.lift()
    for _ in 0..<5000 { control.type("x") }
    try await app.soon("notice") { control.notice != nil }
    control.press(clicks: 1)
    #expect(control.notice == nil)
    await app.stop(phone)
  }

  @Test func doubtDoesNotEndControl() async throws {
    let control = try await start()
    control.press(clicks: 1)
    control.lift()
    control.type("a")
    control.doubt()
    #expect(control.notice == "Test Phone may not have got everything." && control.hasKeys)
    control.type("b")
    #expect(try await bodies(2) == ["key a", "key b"])
    control.press(clicks: 1)
    #expect(control.notice == nil)
    await app.stop(phone)
  }

  // MARK: In a real window

  /// Never shown.
  private func inWindow(_ control: ControlModel) async throws -> ControlWindow {
    let window = ControlWindow(control: control, workspace: workspace, distributed: distributed)
    try await settle(window)
    return window
  }
  private func settle(_ window: ControlWindow) async throws {
    for _ in 0..<5 {
      window.window.contentView?.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  /// The first thing most people do: nobody has clicked in the area yet.
  @Test func lockingTakesTheKeyboard() async throws {
    let control = try await start(), window = try await inWindow(control)
    control.showsSteps = false
    try await settle(window)
    control.lock()
    #expect(control.isLocked && window.window.firstResponder === window.area)
    window.window.sendEvent(try key(36, "\r"))
    #expect(try await bodies(1) == ["special 12"])
    window.window.sendEvent(try key(53, "\u{1b}", .option))
    #expect(!control.isLocked && pointer.events == ["hold", "let go"])
    window.window.close()
    await app.stop(phone)
  }

  @Test func neverLocksWithoutTheKeyboard() async throws {
    let control = try await start(), window = try await inWindow(control)
    #expect(control.showsSteps)
    control.lock()
    #expect(!control.isLocked && pointer.events.isEmpty)
    window.window.close()
    await app.stop(phone)
  }

  /// The frame must not promise what isn't so.
  @Test(arguments: [true, false]) func losingTheKeyboardShows(byShowingSteps: Bool) async throws {
    let control = try await start(), window = try await inWindow(control)
    control.showsSteps = false
    try await settle(window)
    control.lock()
    if byShowingSteps { control.showsSteps = true } else { window.window.makeFirstResponder(nil) }
    try await settle(window)
    #expect(!control.hasKeys && !control.isLocked && pointer.events == ["hold", "let go"])
    window.window.close()
    await app.stop(phone)
  }

  // MARK: Keyboard

  private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                  characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: code))
  }
  private func area(_ control: ControlModel, isReady: Bool = true) -> TrackpadArea {
    let area = TrackpadArea()
    area.control = control
    if isReady {
      control.press(clicks: 1)
      control.lift()
    }
    return area
  }
  private let nowhere = NSRange(location: NSNotFound, length: 0)

  @Test func typesText() async throws {
    let area = area(try await start())
    for text in ["a", "ä", "👩‍👩‍👧"] { area.insertText(text, replacementRange: nowhere) }
    area.insertText(NSAttributedString(string: "b"), replacementRange: nowhere)
    #expect(try await bodies(4) == ["key a", "key ä", "key 👩‍👩‍👧", "key b"])
    await app.stop(phone)
  }

  @Test func unfinishedAccentsWait() async throws {
    let area = area(try await start())
    area.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
    #expect(area.hasMarkedText())
    try await nothingMore()
    area.insertText("é", replacementRange: nowhere)
    #expect(!area.hasMarkedText())
    #expect(try await bodies(1) == ["key é"])
    try await nothingMore()
    await app.stop(phone)
  }

  /// Holding a letter offers accents. The chosen one replaces the letter.
  @Test func chosenAccentReplacesTheLetter() async throws {
    let area = area(try await start())
    area.insertText("n", replacementRange: nowhere)
    area.insertText("e", replacementRange: nowhere)
    #expect(area.selectedRange() == NSRange(location: 2, length: 0))
    area.insertText("è", replacementRange: NSRange(location: 1, length: 1))
    #expect(try await bodies(4) == ["key n", "key e", "special 1", "key è"])
    area.keyDown(with: try key(123, "?"))
    #expect(area.selectedRange().location == 0, "it isn't known what is before the cursor now")
    area.insertText("a", replacementRange: NSRange(location: 5, length: 3))
    #expect(try await bodies(2) == ["special 4", "key a"])
    try await nothingMore()
    await app.stop(phone)
  }

  @Test func composedTextIsKeptOrForgotten() async throws {
    let control = try await start(), area = area(control)
    control.forgetUnfinished = { [weak area] in area?.forgetUnfinished() }
    area.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
    area.unmarkText()
    #expect(try await bodies(1) == ["key か"])
    area.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
    control.stop()
    #expect(!area.hasMarkedText())
    try await nothingMore()
    await app.stop(phone)
  }

  /// Return after an unfinished accent arrives this way.
  @Test func keysAfterAnAccent() async throws {
    let area = area(try await start())
    for selector in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveUp(_:))] { area.doCommand(by: selector) }
    #expect(try await bodies(4) == ["special 12", "special 1", "special 4", "special 5"])
    await app.stop(phone)
  }

  @Test func specialKeys() async throws {
    let area = area(try await start())
    let codes: [(UInt16, Int)] = [(36, 12), (76, 12), (51, 1), (117, 13), (48, 2), (53, 14), (123, 4), (126, 5), (124, 6), (125, 7), (115, 10), (119, 11), (116, 8), (121, 9)]
    for (code, _) in codes { area.keyDown(with: try key(code, "?")) }
    #expect(try await bodies(codes.count) == codes.map { "special \($0.1)" })
    area.keyDown(with: try key(123, "?", [.shift, .option, .control]))
    area.keyDown(with: try key(123, "?", repeats: true))
    area.keyDown(with: try key(14, "e", .control))
    #expect(try await bodies(3) == ["special 4 shift ctrl alt", "special 4", "key e ctrl"])
    await app.stop(phone)
  }

  @Test func commandStaysOnTheMac() async throws {
    let area = area(try await start())
    for (code, letter) in [(13, "w"), (12, "q"), (43, ","), (37, "l"), (45, "n")] as [(UInt16, String)] {
      #expect(!area.performKeyEquivalent(with: try key(code, letter, .command)))
      area.keyDown(with: try key(code, letter, .command))
    }
    #expect(!area.performKeyEquivalent(with: try key(8, "c", [.command, .shift])))
    area.keyDown(with: try key(123, "?", .command))
    try await nothingMore()
    for (code, letter) in [(8, "c"), (9, "v"), (7, "x"), (0, "a")] as [(UInt16, String)] {
      #expect(area.performKeyEquivalent(with: try key(code, letter, .command)))
    }
    #expect(try await bodies(4) == ["key c ctrl", "key v ctrl", "key x ctrl", "key a ctrl"])
    // On a Cyrillic layout.
    #expect(area.performKeyEquivalent(with: try key(8, "с", .command)))
    #expect(try await bodies(1) == ["key c ctrl"])
    await app.stop(phone)
  }

  @Test func keysNeedTheArea() async throws {
    let control = try await start(), area = area(control, isReady: false)
    area.insertText("a", replacementRange: nowhere)
    area.keyDown(with: try key(36, "\r"))
    #expect(!area.performKeyEquivalent(with: try key(8, "c", .command)))
    try await nothingMore()
    control.press(clicks: 1)
    control.lift()
    area.keyDown(with: try key(53, "\u{1b}", .option))
    #expect(!control.hasKeys)
    area.insertText("a", replacementRange: nowhere)
    try await nothingMore()
    await app.stop(phone)
  }

  @Test func saysWhenTypingIsOff() async throws {
    let control = try await start()
    #expect(control.typingHint == nil)
    for state in [false, true] {
      try await phone.send(Packet(type: "kdeconnect.mousepad.keyboardstate", body: ["state": .bool(state)]))
      try await app.soon("\(state)") { control.typingHint == (state ? nil : "To type, open a text field on the device.") && app.model.snapshot.devices.first?.acceptsTyping == state }
    }
    await app.stop(phone)
  }
}
