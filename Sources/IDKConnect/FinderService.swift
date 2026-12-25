import AppKit

/// What Finder's Services menu calls. Info.plist names the method.
@MainActor final class FinderService: NSObject {
  /// Files that came before the app was ready, as when Finder has started it.
  private var waiting: [[URL]] = []
  var deliver: (([URL]) -> Void)? {
    didSet {
      guard let deliver else { return }
      waiting.forEach(deliver)
      waiting = []
    }
  }

  /// Finder waits until this returns.
  @objc func send(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
    guard case .files(let files)? = Shared(pasteboard) else { return error.pointee = "There are no files to send." }
    if let deliver { deliver(files) } else { waiting.append(files) }
  }
}

/// Files from Finder that have no phone to go to yet.
struct Handover: Identifiable, Equatable {
  enum State: Equatable { case waiting, asking, notSent(phone: String?) }
  let id = UUID()
  let files: [URL]
  var state: State
}

func handoverText(_ handover: Handover) -> String {
  let what = handover.files.count == 1 ? handover.files[0].lastPathComponent : "\(handover.files.count) files"
  return switch handover.state {
  case .waiting: "Waiting for your device to connect, then sending \(what)."
  case .asking: "Send \(what) to:"
  case .notSent(let phone?): "\(phone) isn't connected, so nothing was sent."
  case .notSent(nil): "No device is connected, so nothing was sent."
  }
}
