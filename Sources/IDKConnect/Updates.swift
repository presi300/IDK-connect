import AppKit
import Observation
import Sparkle

@MainActor protocol AppUpdater: AnyObject {
  var checksAutomatically: Bool { get set }
  /// Shows the update that was found, or else looks for one.
  func showUpdate()
}

/// What the interface shows about updates.
@MainActor @Observable final class UpdateModel {
  let version: String
  /// The version that was found by itself and that the user hasn't looked at yet.
  private(set) var available: String?
  /// Missing if the app isn't where it can replace itself.
  var updater: (any AppUpdater)? { didSet { checksAutomatically = updater?.checksAutomatically ?? false } }
  var checksAutomatically = false {
    didSet { if let updater, updater.checksAutomatically != checksAutomatically { updater.checksAutomatically = checksAutomatically } }
  }

  init(version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") { self.version = version }

  func found(_ version: String) { available = version }
  func finished() { available = nil }
}

/// Sparkle downloads, checks and installs the updates, and has the windows for that.
@MainActor final class SparkleUpdater: NSObject, AppUpdater, @MainActor SPUStandardUserDriverDelegate {
  private let model: UpdateModel
  private var updater: SPUUpdater?

  /// Nil if the app isn't in Applications. Copies elsewhere are test builds, or macOS doesn't let them be replaced.
  static func start(for model: UpdateModel, isInApplications: Bool) -> SparkleUpdater? {
    guard isInApplications else { return nil }
    let new = SparkleUpdater(model)
    let driver = SPUStandardUserDriver(hostBundle: .main, delegate: new)
    let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
    // Fails only if the app was put together wrongly.
    do { try updater.start() } catch { return nil }
    new.updater = updater
    model.updater = new
    return new
  }

  private init(_ model: UpdateModel) { self.model = model }

  var checksAutomatically: Bool {
    get { updater?.automaticallyChecksForUpdates ?? false }
    set { updater?.automaticallyChecksForUpdates = newValue }
  }
  func showUpdate() { updater?.checkForUpdates() }

  // A window that opens by itself would interrupt the user, so the panel says it.
  var supportsGentleScheduledUpdateReminders: Bool { true }
  func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }
  func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
    if !handleShowingUpdate { model.found(update.displayVersionString) }
  }
  func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { model.finished() }
  func standardUserDriverWillFinishUpdateSession() { model.finished() }
}
