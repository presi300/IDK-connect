public enum PhoneButton: Sendable { case back, home, recents }

public enum PhoneKey: Int64, Sendable {
  case backspace = 1, tab, left = 4, up, right, down, pageUp, pageDown, home, end, enter, forwardDelete, escape
}

public struct KeyModifiers: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let shift = KeyModifiers(rawValue: 1), control = KeyModifiers(rawValue: 2), option = KeyModifiers(rawValue: 4)

  fileprivate var fields: [String: JSONValue] {
    var fields: [String: JSONValue] = [:]
    if contains(.shift) { fields["shift"] = .bool(true) }
    if contains(.control) { fields["ctrl"] = .bool(true) }
    if contains(.option) { fields["alt"] = .bool(true) }
    return fields
  }
}

/// Turns movements, clicks and keys on this Mac into packets for the phone. Decides what is sent and in which order,
/// but sends nothing itself.
public struct PhoneInput: Sendable {
  private enum Item {
    case move(x: Double, y: Double), hold, release
    case other([String: JSONValue])
  }
  private static let mostWaiting = 200, longestText = 1000, farthest = 10_000.0
  /// In the phone's pixels. The phone takes a shorter swipe for a tap, and a longer one would soon reach the edge of the screen.
  private static let shortestSwipe = 40.0, longestSwipe = 600.0

  private let speed: Double, scrollSpeed: Double
  private var items: [Item] = []
  /// Clicks and keys, which are never joined.
  private var waitingClicks = 0
  /// What was too little for a whole pixel. The phone would round it up.
  private var rest = (x: 0.0, y: 0.0)
  /// How far the finger that scrolls has moved, and whether it touches the screen yet.
  private var swipe = (distance: 0.0, touches: false)
  private var isHeld = false
  private var phoneIsHolding = false

  public init(speed: Double = 1.5, scrollSpeed: Double = 3) {
    self.speed = speed
    self.scrollSpeed = scrollSpeed
  }

  // MARK: What the user does

  public mutating func move(x: Double, y: Double) {
    guard x.isFinite, y.isFinite else { return }
    endScroll()
    append(x: x * speed, y: y * speed)
  }

  private mutating func append(x: Double, y: Double) {
    if case .move(let oldX, let oldY)? = items.last { items[items.count - 1] = .move(x: oldX + x, y: oldY + y) } else { items.append(.move(x: x, y: y)) }
  }

  /// Moves a finger at the pointer. The phone could also be told to scroll, but it then picks by itself what to scroll.
  public mutating func scroll(y: Double) {
    guard y.isFinite, !isHeld else { return }
    let y = min(max(y * scrollSpeed, -Self.longestSwipe), Self.longestSwipe)
    swipe.distance += y
    if swipe.touches { append(x: 0, y: y) } else {
      guard abs(swipe.distance) >= Self.shortestSwipe else { return }
      swipe.touches = true
      add(.hold)
      append(x: 0, y: swipe.distance)
    }
    if abs(swipe.distance) >= Self.longestSwipe { endScroll() }
  }

  /// Lifts the finger and puts the pointer back.
  public mutating func endScroll() {
    let (distance, touches) = swipe
    swipe = (0, false)
    guard touches else { return }
    add(.release)
    append(x: 0, y: -distance)
  }

  /// Two taps are sent for a double click, because the phone takes `doubleclick` for Recent apps.
  public mutating func tap() { addAfterScrolling(.other(["singleclick": .bool(true)])) }

  public mutating func hold() {
    guard !isHeld else { return }
    endScroll()
    isHeld = true
    add(.hold)
  }

  public mutating func release() {
    guard isHeld else { return }
    isHeld = false
    add(.release)
  }

  public mutating func press(_ button: PhoneButton) {
    let field = switch button {
    case .back: "backclick"
    case .home: "middleclick"
    case .recents: "forwardclick"
    }
    addAfterScrolling(.other([field: .bool(true)]))
  }

  public mutating func type(_ text: String, _ modifiers: KeyModifiers = []) {
    var left = text[...]
    while !left.isEmpty {
      addAfterScrolling(.other(modifiers.fields.merging(["key": .string(String(left.prefix(Self.longestText)))]) { $1 }))
      left = left.dropFirst(Self.longestText)
    }
  }

  public mutating func key(_ key: PhoneKey, _ modifiers: KeyModifiers = []) {
    addAfterScrolling(.other(modifiers.fields.merging(["specialKey": .int(key.rawValue)]) { $1 }))
  }

  /// Forgets what waits, except for the end of a drag that the phone knows of.
  public mutating func abandon() {
    items = phoneIsHolding ? [.release] : []
    waitingClicks = items.count
    isHeld = false
    rest = (0, 0)
    swipe = (0, false)
  }

  private mutating func addAfterScrolling(_ item: Item) {
    endScroll()
    add(item)
  }

  private mutating func add(_ item: Item) {
    items.append(item)
    waitingClicks += 1
  }

  // MARK: What is sent

  /// Whether the phone can't keep up with clicks and keys.
  public var isOverfull: Bool { waitingClicks > Self.mostWaiting }

  /// Whether there is something to send.
  public var isWaiting: Bool {
    var copy = self
    return copy.next() != nil
  }

  /// Takes the next packet, if there is one.
  public mutating func next() -> Packet? { nextBody().map { Packet(type: PhoneAbility.control.rawValue, body: $0) } }

  private mutating func nextBody() -> [String: JSONValue]? {
    while let item = items.first {
      switch item {
      case .move(let x, let y):
        let (wholeX, restX) = Self.split(x + rest.x), (wholeY, restY) = Self.split(y + rest.y)
        items.removeFirst()
        (rest.x, rest.y) = (restX, restY)
        if wholeX != 0 || wholeY != 0 { return ["dx": .int(wholeX), "dy": .int(wholeY)] }
      case .hold, .release, .other:
        items.removeFirst()
        waitingClicks -= 1
        switch item {
        case .hold:
          phoneIsHolding = true
          return ["singlehold": .bool(true)]
        case .release:
          phoneIsHolding = false
          return ["singlerelease": .bool(true)]
        case .other(let body): return body
        case .move: break
        }
      }
    }
    return nil
  }

  private static func split(_ value: Double) -> (whole: Int64, rest: Double) {
    // Adding fractions leaves errors far smaller than any movement.
    let value = min(max(value, -farthest), farthest), nearest = value.rounded()
    let whole = abs(value - nearest) < 1e-6 ? nearest : value.rounded(.towardZero)
    return (Int64(whole), value - whole)
  }
}
