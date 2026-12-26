/// A file as the device describes it. The name is kept as bytes, because Swift takes two spellings of "é" for the same text.
public struct RemoteFile: Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    case file, folder
    /// A link or something special. It isn't shown.
    case other
  }
  public let name: [UInt8]
  public let kind: Kind
  public let size: UInt64
  /// Seconds since 1970.
  public let modified: UInt32

  public init(name: [UInt8], kind: Kind, size: UInt64, modified: UInt32) {
    self.name = name
    self.kind = kind
    self.size = size
    self.modified = modified
  }
}

public enum SFTPError: Error, Equatable, Sendable {
  case noSuchFile, noPermission, failed(UInt32), nonsense
}

/// What we ask, in version 3 of the protocol (draft-ietf-secsh-filexfer-02), with two additions of OpenSSH.
enum SFTPRequest: Equatable {
  case start
  case open([UInt8]), close([UInt8]), read([UInt8], offset: UInt64, length: UInt32), status([UInt8]), openFolder([UInt8]), readFolder([UInt8])
  // What changes something:
  /// Opens a new file for writing, and fails if there is one.
  case create([UInt8])
  case write([UInt8], offset: UInt64, [UInt8]), setTime([UInt8], UInt32), remove([UInt8]), makeFolder([UInt8]), removeFolder([UInt8])
  /// `rename` fails if `to` exists. With `replace`, `with` takes its place in one step.
  case rename([UInt8], to: [UInt8]), replace([UInt8], with: [UInt8])
  case sync([UInt8])

  static let replacing = "posix-rename@openssh.com", syncing = "fsync@openssh.com"

  func encoded(id: UInt32) -> [UInt8] {
    let (type, body): (UInt8, [UInt8]) = switch self {
    case .start: (1, bytes(3 as UInt32))
    case .open(let path): (3, bytes(id) + text(path) + bytes(1 as UInt32) + bytes(0 as UInt32)) // for reading, without attributes
    case .close(let handle): (4, bytes(id) + text(handle))
    case .read(let handle, let offset, let length): (5, bytes(id) + text(handle) + bytes(offset) + bytes(length))
    case .status(let path): (7, bytes(id) + text(path)) // of a link itself
    case .openFolder(let path): (11, bytes(id) + text(path))
    case .readFolder(let handle): (12, bytes(id) + text(handle))
    case .create(let path): (3, bytes(id) + text(path) + bytes(0x2A as UInt32) + bytes(0 as UInt32)) // write, create, exclusive
    case .write(let handle, let offset, let data): (6, bytes(id) + text(handle) + bytes(offset) + text(data))
    case .setTime(let path, let seconds): (9, bytes(id) + text(path) + bytes(8 as UInt32) + bytes(seconds) + bytes(seconds)) // last read, last changed
    case .remove(let path): (13, bytes(id) + text(path))
    case .makeFolder(let path): (14, bytes(id) + text(path) + bytes(0 as UInt32))
    case .removeFolder(let path): (15, bytes(id) + text(path))
    case .rename(let path, let new): (18, bytes(id) + text(path) + text(new))
    case .replace(let path, let new): (200, bytes(id) + text(Array(Self.replacing.utf8)) + text(new) + text(path))
    case .sync(let handle): (200, bytes(id) + text(Array(Self.syncing.utf8)) + text(handle))
    }
    return bytes(UInt32(body.count + 1)) + [type] + body
  }
  private func bytes(_ number: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: number.bigEndian) { Array($0) } }
  private func text(_ content: [UInt8]) -> [UInt8] { bytes(UInt32(content.count)) + content }
}

enum SFTPAnswer: Equatable {
  struct Attributes: Equatable {
    var kind = RemoteFile.Kind.other, size: UInt64 = 0, modified: UInt32 = 0
  }
  /// With the additions it can do.
  case version(UInt32, extensions: Set<String> = [])
  case status(id: UInt32, code: UInt32), handle(id: UInt32, [UInt8]), data(id: UInt32, [UInt8]), names(id: UInt32, [RemoteFile]), attributes(id: UInt32, Attributes)
}

/// Turns what arrives into answers, however it is cut into pieces.
struct SFTPDecoder {
  static let longest = 262_144
  private var buffer: [UInt8] = []

  mutating func append(_ bytes: [UInt8]) throws -> [SFTPAnswer] {
    buffer += bytes
    var answers: [SFTPAnswer] = [], start = 0
    while buffer.count - start >= 4 {
      let length = buffer[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
      guard (1...Self.longest).contains(length) else { throw SFTPError.nonsense }
      guard buffer.count - start - 4 >= length else { break }
      var reader = Reader(rest: buffer[start + 4..<start + 4 + length])
      answers.append(try reader.answer())
      start += 4 + length
    }
    buffer.removeFirst(start)
    return answers
  }

  private struct Reader {
    var rest: ArraySlice<UInt8>

    mutating func bytes(_ count: Int) throws -> ArraySlice<UInt8> {
      guard rest.count >= count else { throw SFTPError.nonsense }
      defer { rest = rest.dropFirst(count) }
      return rest.prefix(count)
    }
    mutating func number<T: FixedWidthInteger>(_: T.Type = T.self) throws -> T { try bytes(T.bitWidth / 8).reduce(0) { $0 << 8 | T($1) } }
    mutating func text() throws -> [UInt8] { Array(try bytes(Int(try number(UInt32.self)))) }

    mutating func attributes() throws -> SFTPAnswer.Attributes {
      let flags = try number(UInt32.self)
      var result = SFTPAnswer.Attributes()
      if flags & 1 != 0 { result.size = try number() }
      if flags & 2 != 0 { _ = try bytes(8) }
      if flags & 4 != 0 {
        result.kind = switch try number(UInt32.self) & 0o170000 {
        case 0o100000: .file
        case 0o040000: .folder
        default: .other
        }
      }
      if flags & 8 != 0 {
        _ = try bytes(4)
        result.modified = try number()
      }
      if flags & 0x8000_0000 != 0 {
        for _ in 0..<(try number(UInt32.self)) {
          _ = try text()
          _ = try text()
        }
      }
      return result
    }

    mutating func answer() throws -> SFTPAnswer {
      let type = try number(UInt8.self), id = try number(UInt32.self)
      switch type {
      case 2:
        var extensions: Set<String> = []
        while !rest.isEmpty {
          extensions.insert(String(decoding: try text(), as: UTF8.self))
          _ = try text()
        }
        return .version(id, extensions: extensions)
      case 101: return .status(id: id, code: try number())
      case 102: return .handle(id: id, try text())
      case 103:
        let data = try text()
        guard rest.isEmpty else { throw SFTPError.nonsense }
        return .data(id: id, data)
      case 104:
        let count = try number(UInt32.self)
        // Each takes 12 bytes at least.
        guard Int(count) <= rest.count / 12 else { throw SFTPError.nonsense }
        return .names(id: id, try (0..<count).map { _ in
          let name = try text()
          _ = try text() // the same for people to read
          let attributes = try attributes()
          return RemoteFile(name: name, kind: attributes.kind, size: attributes.size, modified: attributes.modified)
        })
      case 105: return .attributes(id: id, try attributes())
      default: throw SFTPError.nonsense
      }
    }
  }
}
