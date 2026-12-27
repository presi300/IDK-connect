import AppKit
import KDEConnectKit
import SwiftUI
import Testing
@testable import IDKConnect

/// Changing to another device in the panel.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)))
struct DeviceListTests {
  private func device(_ id: String, _ name: String, _ type: DeviceType, _ connection: ConnectionState = .connected, battery: Int? = nil) -> DeviceSnapshot {
    var device = DeviceSnapshot(id: id, name: name, type: type, connection: connection, pairing: .paired, battery: battery.map { BatteryLevel(percent: $0, charging: false) })
    device.settings.hasSeenRemoteOffer = true
    return device
  }

  private var three: [DeviceSnapshot] {
    [device("a", "Pocket", .phone, battery: 82), device("b", "Notebook", .laptop, battery: 64), device("c", "Tower", .desktop, .disconnected(.notAnswering), battery: 50)]
  }

  private func model(_ devices: [DeviceSnapshot]) throws -> AppModel {
    let model = try AppHarness().model
    model.show(ManagerSnapshot(devices: devices, nextAttempt: nil))
    return model
  }

  private func press(_ key: String, _ code: UInt16, in hosted: Hosted) async throws {
    // Straight to this window. Nothing is typed on the Mac.
    hosted.window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: hosted.window.windowNumber,
                                                         context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
    try await hosted.settle()
  }

  @Test func theListSaysWhatEachDeviceIs() async throws {
    let model = try model(three), hosted = try await Hosted(PanelView(model: model))
    let closed = hosted.elements.map(\.name)
    #expect(closed.contains("Device: Pocket") && !closed.contains { $0.hasPrefix("Notebook") })
    model.isChoosingDevice = true
    try await hosted.settle()
    let names = hosted.elements.map(\.name)
    #expect(names.contains("Pocket, phone, connected, battery 82%"))
    #expect(names.contains("Notebook, laptop, connected, battery 64%"))
    // How full it was when it went away says nothing about now.
    #expect(names.contains("Tower, desktop computer, not connected"))
  }

  @Test func choosingClosesTheList() throws {
    let model = try model(three)
    model.isChoosingDevice = true
    model.selectedID = "b"
    #expect(model.selected?.id == "b" && !model.isChoosingDevice)
  }

  @Test func theListDoesNotStayOpen() throws {
    let model = try model(three)
    model.isPanelOpen = true
    model.isChoosingDevice = true
    model.isPanelOpen = false
    #expect(!model.isChoosingDevice, "the panel was closed")
    model.isChoosingDevice = true
    model.isAddingDevice = true
    #expect(!model.isChoosingDevice, "something else is shown")
    model.isAddingDevice = false
    model.isChoosingDevice = true
    model.show(ManagerSnapshot(devices: [three[0]], nextAttempt: nil))
    #expect(!model.isChoosingDevice, "only one is left")
  }

  @Test func oneDeviceNeedsNoList() async throws {
    let model = try model([three[0]]), hosted = try await Hosted(PanelView(model: model))
    let elements = hosted.elements
    #expect(elements.contains { $0.text.contains("Pocket") } && !elements.contains { $0.name == "Device: Pocket" })
  }

  @Test func withTheKeys() async throws {
    let model = try model(three), hosted = try await Hosted(PanelView(model: model))
    var closed = 0
    model.closePanel = { closed += 1 }
    model.isChoosingDevice = true
    try await hosted.settle()
    try await press("\u{F701}", 125, in: hosted)
    #expect(model.selectedID == nil && model.isChoosingDevice, "nothing is chosen on the way")
    try await press("\r", 36, in: hosted)
    #expect(model.selectedID == "b" && !model.isChoosingDevice)

    model.isChoosingDevice = true
    try await hosted.settle()
    try await press("\u{F700}", 126, in: hosted)
    try await press("\u{F700}", 126, in: hosted)
    try await press("\r", 36, in: hosted)
    #expect(model.selectedID == "a", "it stops at the first one")

    model.isChoosingDevice = true
    try await hosted.settle()
    try await press("\u{1B}", 53, in: hosted)
    #expect(!model.isChoosingDevice && closed == 0, "Esc closes the list first")
    try await press("\u{1B}", 53, in: hosted)
    #expect(closed == 1)
  }

  @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) func thePanelGrowsSmoothly() async throws {
    let model = try model(three), hosted = try await Hosted(PanelView(model: model))
    let closed = hosted.height
    for isOpen in [true, false] {
      let before = hosted.height
      model.isChoosingDevice = isOpen
      var heights: [CGFloat] = []
      for _ in 0..<60 {
        try await Task.sleep(for: .milliseconds(10))
        heights.append(hosted.height)
      }
      let after = try #require(heights.last), between = heights.filter { $0 > min(before, after) + 5 && $0 < max(before, after) - 5 }
      #expect(isOpen ? after > closed + 100 : after == closed)
      #expect(!between.isEmpty, "it jumped")
    }
  }

  @Test func manyDevicesScroll() async throws {
    let model = try model((0..<30).map { device("\($0)", "Device \($0)", .phone) })
    model.isChoosingDevice = true
    #expect(try await Hosted(PanelView(model: model)).height < 700)
  }
}
