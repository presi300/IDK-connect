import Foundation
import ServiceManagement

enum LoginItemState { case off, on, needsApproval }

@MainActor protocol LoginItem {
  var state: LoginItemState { get }
  /// macOS remembers where the app is, so it should be where it stays.
  var isInApplications: Bool { get }
  func set(_ on: Bool) throws
}

struct MacLoginItem: LoginItem {
  var state: LoginItemState {
    switch SMAppService.mainApp.status {
    case .enabled: .on
    case .requiresApproval: .needsApproval
    case .notRegistered, .notFound: .off
    @unknown default: .off
    }
  }
  var isInApplications: Bool { Self.isInApplications(Bundle.main.bundleURL) }
  func set(_ on: Bool) throws { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }

  static func isInApplications(_ app: URL, home: URL = .homeDirectory) -> Bool {
    [URL(filePath: "/Applications"), home.appending(path: "Applications")].contains { folder in
      app.standardizedFileURL.pathComponents.starts(with: folder.standardizedFileURL.pathComponents)
    }
  }
}
