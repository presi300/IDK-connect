/// What is missing for reading messages, and what the user can do about it.
enum MessagesGuide: Equatable {
  case away(device: String), asking, silent(device: String), contactsMissing(device: String)

  var line: String {
    switch self {
    case .away(let device): "\(device) isn't connected."
    case .asking: "Asking for messages…"
    case .silent(let device): "\(device) sent no messages. If it has some, allow KDE Connect to read them there."
    case .contactsMissing(let device): "Names are missing. Allow KDE Connect to share contacts on \(device)."
    }
  }
  var canTryAgain: Bool {
    switch self {
    case .away, .asking: false
    case .silent, .contactsMissing: true
    }
  }
}
