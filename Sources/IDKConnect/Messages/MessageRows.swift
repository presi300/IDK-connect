import Foundation
import KDEConnectKit

/// What a conversation shows, from top to bottom.
enum MessageRow: Identifiable, Equatable {
  case time(Date), message(TextMessage, sender: String?), outgoing(MessageStore.Outgoing)

  var id: String {
    switch self {
    case .time(let date): "time \(date.timeIntervalSince1970)"
    case .message(let message, _): "\(message.id.number) \(message.id.time)"
    case .outgoing(let message): message.id.uuidString
    }
  }

  /// `name` gives the sender's name. It is only shown in groups, when it changes.
  static func all(_ messages: [TextMessage], _ outgoing: [MessageStore.Outgoing], isGroup: Bool, name: (String) -> String) -> [MessageRow] {
    var rows: [MessageRow] = [], last: Date?, lastSender: String?
    for message in messages {
      if last.map({ message.date.timeIntervalSince($0) > 3600 || !Calendar.current.isDate($0, inSameDayAs: message.date) }) ?? true {
        rows.append(.time(message.date))
        lastSender = nil
      }
      let sender = message.state == .received ? message.addresses.first : nil
      rows.append(.message(message, sender: isGroup && sender != lastSender ? sender.map(name) : nil))
      (last, lastSender) = (message.date, sender)
    }
    return rows + outgoing.map(MessageRow.outgoing)
  }
}

enum MessageText {
  /// Today the time, in the last week the day, else the date, with the year only if it is another one.
  static func short(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    var style = days == 0 ? Date.FormatStyle(date: .omitted, time: .shortened) : (1..<7).contains(days) ? Date.FormatStyle().weekday(.abbreviated)
      : calendar.isDate(date, equalTo: now, toGranularity: .year) ? Date.FormatStyle().day().month(.abbreviated) : Date.FormatStyle(date: .numeric, time: .omitted)
    (style.locale, style.calendar, style.timeZone) = (locale, calendar, calendar.timeZone)
    return date.formatted(style)
  }
  static func long(_ date: Date, now: Date = .now) -> String {
    Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
  }

  /// The text with its web addresses as links. Nothing is hidden: a link is what the text says.
  static func linked(_ text: String) -> AttributedString {
    var result = AttributedString(text)
    guard text.contains("."), let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
    for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased()), let range = Range(match.range, in: text), !text[range].contains("@"),
            let start = AttributedString.Index(range.lowerBound, within: result), let end = AttributedString.Index(range.upperBound, within: result) else { continue }
      result[start..<end].link = url
      result[start..<end].underlineStyle = .single
    }
    return result
  }

  /// The line in the list.
  static func preview(_ message: TextMessage?) -> String {
    guard let message else { return "" }
    let text = message.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let shown = text.isEmpty ? message.files.first.map(kind) ?? "" : text
    return message.state == .received || shown.isEmpty ? shown : "You: \(shown)"
  }
  static func kind(_ file: TextMessage.File) -> String { kind(file.kind) }
  static func kind(_ kind: String) -> String {
    switch kind.split(separator: "/").first {
    case "image": "Picture"
    case "video": "Video"
    case "audio": "Sound"
    default: "File"
    }
  }

  /// For a contact without a picture. nil for a number.
  static func initials(_ name: String) -> String? {
    let words = name.split(separator: " ").filter { $0.first?.isLetter == true }
    guard let first = words.first?.first else { return nil }
    return (String(first) + (words.count > 1 ? words.last!.prefix(1) : "")).uppercased()
  }

  static func label(title: String, text: String, time: String, isUnread: Bool, hasProblem: Bool) -> String {
    [isUnread ? "unread" : nil, title, hasProblem ? "a message wasn't sent or confirmed" : nil, text.isEmpty ? nil : text, time].compactMap { $0 }.joined(separator: ", ")
  }
}
