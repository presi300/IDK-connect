/// What is known about one device's files in Finder.
struct FilesFacts: Equatable, Sendable {
  /// In System Settings.
  var extensionIsOff = false
  var isRefusedByMac = false
  /// Why the device refuses, in its own words.
  var reason: String?
  /// Its part for files is switched off there.
  var isOff = false
  /// Finder has reached us.
  var isServed = false
  /// nil: not known yet.
  var canChange: Bool?
}

/// What the user reads below the switch, and the one button that leads on.
enum FilesGuide: Equatable {
  case extensionIsOff, refusedByMac, away(device: String), refusedByDevice(String, words: String), fileAccessIsOff, readOnly(device: String), ready(device: String)

  enum Action: Equatable {
    case openSettings, tryAgain, showInFinder
    var title: String {
      switch self {
      case .openSettings: "Open Settings"
      case .tryAgain: "Try Again"
      case .showInFinder: "Show in Finder"
      }
    }
  }

  /// The first problem wins. nil: nothing is known yet.
  init?(_ facts: FilesFacts, device: String, isConnected: Bool) {
    if facts.extensionIsOff { self = .extensionIsOff }
    else if facts.isRefusedByMac { self = .refusedByMac }
    else if !isConnected { self = .away(device: device) }
    else if let reason = facts.reason { self = .refusedByDevice(device, words: reason) }
    else if facts.isOff { self = .fileAccessIsOff }
    else if !facts.isServed { return nil }
    else { self = facts.canChange == false ? .readOnly(device: device) : .ready(device: device) }
  }

  var line: String {
    switch self {
    case .extensionIsOff: "Switch on IDK Connect in System Settings, under Login Items & Extensions."
    case .refusedByMac: "macOS doesn't allow this on this Mac."
    case .away(let device): "\(device) isn't connected."
    case .refusedByDevice(let device, let words): "Allow KDE Connect to access all files on \(device)." + (words.isEmpty ? "" : " It says: \(words)")
    case .fileAccessIsOff: "Not in Finder now, because file access is off in KDE Connect on the device."
    case .readOnly(let device): "\(device) is in Finder's sidebar. Its KDE Connect is too old for changing files."
    case .ready(let device): "\(device) is in Finder's sidebar. What you delete there is gone for good."
    }
  }
  var button: Action? {
    switch self {
    case .extensionIsOff: .openSettings
    case .refusedByMac, .away: nil
    case .refusedByDevice, .fileAccessIsOff: .tryAgain
    case .readOnly, .ready: .showInFinder
    }
  }
}
