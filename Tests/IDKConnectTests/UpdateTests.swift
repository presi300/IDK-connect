import Testing
@testable import IDKConnect

@MainActor private final class FakeUpdater: AppUpdater {
  var checksAutomatically = true
  private(set) var shown = 0
  func showUpdate() { shown += 1 }
}

@MainActor struct UpdateTests {
  private let updater = FakeUpdater()

  @Test func panelTellsOfAnUpdateUntilTheUserHasSeenIt() async throws {
    let app = try AppHarness(), updates = app.model.updates
    updates.updater = updater
    let quiet = try await Hosted(PanelView(model: app.model))
    #expect(!quiet.elements.contains { $0.text.contains("is available") })
    updates.found("0.1.0-beta.3")
    let hosted = try await Hosted(PanelView(model: app.model))
    #expect(hosted.elements.contains { $0.text.contains("Version 0.1.0-beta.3 is available") })
    var closed = 0
    app.model.closePanel = { closed += 1 }
    app.model.showUpdate()
    // The other window would open behind the panel.
    #expect(updater.shown == 1 && closed == 1)
    updates.finished()
    #expect(updates.available == nil)
  }

  @Test func automaticChecksCanBeTurnedOff() {
    let updates = UpdateModel()
    updates.updater = updater
    #expect(updates.checksAutomatically)
    updates.checksAutomatically = false
    #expect(!updater.checksAutomatically && !updates.checksAutomatically)
  }

  @Test func settingsOfferToCheck() async throws {
    let app = try AppHarness()
    app.model.updates.updater = updater
    let hosted = try await Hosted(GeneralSettingsView(model: app.model), size: .init(width: 500, height: 1400))
    #expect(hosted.elements.contains { $0.text.contains("Check now") })
    #expect(!hosted.elements.contains { $0.text.contains("to get updates") })
  }

  /// Without a place it can write to, the app can't replace itself.
  @Test func settingsSayWhyThereAreNoUpdates() async throws {
    let app = try AppHarness()
    let hosted = try await Hosted(GeneralSettingsView(model: app.model), size: .init(width: 500, height: 1400))
    #expect(hosted.elements.contains { $0.text.contains("Move IDK Connect to your Applications folder to get updates.") })
    #expect(!hosted.elements.contains { $0.text.contains("Check now") })
  }
}
