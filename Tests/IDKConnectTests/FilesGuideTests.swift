import Foundation
import KDEConnectKit
import Synchronization
import Testing
@testable import IDKConnect

@MainActor struct FilesGuideTests {
  private func guide(_ facts: FilesFacts, isConnected: Bool = true) -> FilesGuide? { FilesGuide(facts, device: "Phone", isConnected: isConnected) }

  @Test func oneLineAndOneButton() {
    let all: [(FilesGuide, String, FilesGuide.Action?)] = [
      (.extensionIsOff, "Switch on IDK Connect in System Settings, under Login Items & Extensions.", .openSettings),
      (.refusedByMac, "macOS doesn't allow this on this Mac.", nil),
      (.away(device: "Phone"), "Phone isn't connected.", nil),
      (.refusedByDevice("Phone", words: "No permission"), "Allow KDE Connect to access all files on Phone. It says: No permission", .tryAgain),
      (.refusedByDevice("Phone", words: ""), "Allow KDE Connect to access all files on Phone.", .tryAgain),
      (.fileAccessIsOff, "Not in Finder now, because file access is off in KDE Connect on the device.", .tryAgain),
      (.readOnly(device: "Phone"), "Phone is in Finder's sidebar. Its KDE Connect is too old for changing files.", .showInFinder),
      (.ready(device: "Phone"), "Phone is in Finder's sidebar. What you delete there is gone for good.", .showInFinder),
    ]
    for (guide, line, button) in all { #expect(guide.line == line && guide.button == button) }
    #expect([.openSettings, .tryAgain, .showInFinder].map(\FilesGuide.Action.title) == ["Open Settings", "Try Again", "Show in Finder"])
  }

  @Test func theFirstProblemWins() {
    var facts = FilesFacts()
    // Nothing is known yet.
    #expect(guide(facts) == nil)
    facts.isServed = true
    #expect(guide(facts) == .ready(device: "Phone"))
    facts.canChange = true
    #expect(guide(facts) == .ready(device: "Phone"))
    facts.canChange = false
    #expect(guide(facts) == .readOnly(device: "Phone"))
    facts.isOff = true
    #expect(guide(facts) == .fileAccessIsOff)
    facts.reason = "No"
    #expect(guide(facts) == .refusedByDevice("Phone", words: "No"))
    // Whatever was wrong on the device, now it isn't there.
    #expect(guide(facts, isConnected: false) == .away(device: "Phone"))
    facts.isRefusedByMac = true
    #expect(guide(facts, isConnected: false) == .refusedByMac)
    facts.extensionIsOff = true
    #expect(guide(facts, isConnected: false) == .extensionIsOff)
  }

  private func device(_ connection: ConnectionState = .connected, on: Bool = true) -> DeviceSnapshot {
    var settings = DeviceSettings()
    settings.showsFiles = on
    return DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: connection, pairing: .paired, settings: settings, abilities: [.files])
  }

  @Test func thePanelOffersFilesOnlyWhenTheyAreThere() throws {
    let model = try AppHarness().model
    #expect(!model.canShowFiles(of: device()))
    model.setFilesFacts(FilesFacts(isServed: true), for: "a")
    #expect(model.canShowFiles(of: device()))
    #expect(!model.canShowFiles(of: device(.disconnected(.notAnswering))))
    #expect(!model.canShowFiles(of: device(on: false)) && model.filesGuide(for: device(on: false)) == nil)
    model.setFilesFacts(FilesFacts(isServed: true, canChange: false), for: "a")
    #expect(model.canShowFiles(of: device()))
    model.setFilesFacts(FilesFacts(isOff: true, isServed: true), for: "a")
    #expect(!model.canShowFiles(of: device()))
    model.setFilesFacts(nil, for: "a")
    #expect(model.filesGuide(for: device()) == nil)
  }

  @Test func buttonsLeadThere() async throws {
    let app = try AppHarness(), asked = Mutex<[String]>([])
    app.model.askForFiles = { id in asked.withLock { $0.append(id) } }
    app.model.filesFolder = { id in id == "a" ? URL(filePath: "/tmp/Phone") : nil }
    app.model.follow(.openSettings, for: device())
    #expect(app.opener.links == ["x-apple.systempreferences:com.apple.LoginItems-Settings.extension?ExtensionItems"])
    app.model.follow(.tryAgain, for: device())
    try await app.soon("asked") { asked.withLock { $0 } == ["a"] }
    app.model.follow(.showInFinder, for: device())
    try await app.soon("shown") { app.opener.links.last?.hasPrefix("file:///tmp/Phone") == true }
  }
}
