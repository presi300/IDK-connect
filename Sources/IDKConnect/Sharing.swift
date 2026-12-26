import AppKit
import KDEConnectKit

/// What a drop, the open panel or Finder hands over.
enum Shared: Equatable {
  case files([URL]), link(URL), text(String)

  static let types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string]

  init?(_ pasteboard: NSPasteboard) {
    // Files bring their names as text, and links their titles.
    if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
      self = .files(files)
    } else if let link = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first, let link = webLink(link.absoluteString) {
      self = .link(link)
    } else if let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      self = .text(text)
    } else {
      return nil
    }
  }
}

/// The link, if a browser would open it. Others could start any app, or show files of this Mac.
func webLink(_ text: String) -> URL? {
  guard let link = URL(string: text), ["http", "https"].contains(link.scheme?.lowercased()), link.host()?.isEmpty == false else { return nil }
  return link
}

/// What clicking one of our notifications does.
enum BannerTarget: Equatable, Sendable { case panel, link(URL), files([URL]) }

protocol AppNotifier: UserNotifier {
  func notify(title: String, body: String, id: String, target: BannerTarget?) async
}

@MainActor protocol Opener: Sendable {
  func open(_ link: URL)
  func reveal(_ files: [URL])
}

struct MacOpener: Opener {
  func open(_ link: URL) { NSWorkspace.shared.open(link) }
  func reveal(_ files: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(files) }
}

/// Hands what phones share to the model, which is made later.
final class ModelShares: ShareReceiver {
  @MainActor weak var model: AppModel?
  func text(_ text: String, from device: String) async { await model?.receivedText(text, from: device) }
  func link(_ link: String, from device: String) async { await model?.receivedLink(link, from: device) }
  func finished(_ transfer: Transfer) async { await model?.finished(transfer) }
  func mutedForCall(_ isMuted: Bool) async { await MainActor.run { model?.isMutedForCall = isMuted } }
}

// MARK: Words

func transferTitle(_ transfer: Transfer) -> String {
  let isSending = transfer.direction == .toDevice, files = transfer.files, name = transfer.name
  switch transfer.state {
  case .waiting: return "Waiting to send \(files == 1 ? name : "\(files) files")"
  case .running:
    let verb = isSending ? "Sending" : "Receiving"
    return files == 1 ? "\(verb) \(name)" : "\(verb) \(min(transfer.finished + 1, files)) of \(files): \(name)"
  case .done:
    let what = files == 1 ? name : "\(files) files"
    return isSending ? "Sent \(what)" : "Saved \(what) in Downloads"
  case .cancelled: return "Cancelled"
  case .failed:
    let left = max(1, files - transfer.finished), end = isSending ? "sent" : "received"
    return files == 1 ? "\(name) wasn't \(end)" : "\(left) of \(files) files \(left == 1 ? "wasn't" : "weren't") \(end)"
  }
}

func transferAmount(_ transfer: Transfer) -> String { amountText(transfer.bytes, of: transfer.total) }
func amountText(_ bytes: Int64, of total: Int64?) -> String {
  func text(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "en_US"))) }
  return total.map { "\(text(min(bytes, $0))) of \(text($0))" } ?? text(bytes)
}

func transferProblem(_ error: TransferError) -> String {
  switch error {
  case .notConnected: "Your device isn't connected."
  case .notFetched: "Your device didn't fetch the file."
  case .connectionLost: "The connection was lost."
  case .stoppedByPhone: "Your device stopped the transfer."
  case .notAll: "Your device sent fewer files than it announced."
  case .diskFull: "There isn't enough space on this Mac."
  case .noAccessToDownloads: "IDK Connect isn't allowed to use your Downloads folder."
  case .cannotSave: "The file couldn't be saved."
  case .cannotRead: "The file couldn't be read."
  case .changed: "The file changed while it was being sent."
  case .isFolder: "Folders can't be sent. Compress the folder in Finder first."
  case .noFreePort: "Other apps are using all the ports needed for sending."
  }
}
