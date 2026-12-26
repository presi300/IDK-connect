import Foundation
import Synchronization

/// What the extension asks the app, over the connection that the app opened. Every question gets one answer.
@objc public protocol FinderQuestions {
  func item(_ id: String, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void)
  /// The string is where the next page starts, if there is one.
  func children(_ id: String, after: String?, reply: @escaping @Sendable ([BridgeItem], String?, NSError?) -> Void)
  func now(reply: @escaping @Sendable (Int64, NSError?) -> Void)
  func changes(since anchor: Int64, reply: @escaping @Sendable (BridgeChanges?, NSError?) -> Void)
  /// `token` is only for cancelling it.
  func download(_ id: String, token: String, into file: FileHandle, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void)
  /// Makes a file, or a folder if there is no file to send. Without an item and an error, the device doesn't have it, and macOS neither.
  /// If something is in the way, that comes with the error.
  func create(_ item: BridgeItem, mayExist: Bool, token: String, from file: FileHandle?, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void)
  /// true: the device's contents are others than Finder's, which must get them.
  func change(_ id: String, _ change: BridgeChange, token: String, from file: FileHandle?, reply: @escaping @Sendable (BridgeItem?, Bool, NSError?) -> Void)
  /// If the item has changed meanwhile, it comes with the error.
  func remove(_ id: String, base: String?, withContents: Bool, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void)
  /// Ends getting or sending a file.
  func cancel(_ token: String)
  func opened(_ id: String)
  func closed(_ id: String)
}

/// What the app asks the extension.
@objc public protocol FinderExtensionService {
  /// Answers with its own version of all this.
  func hello(version: Int, reply: @escaping @Sendable (Int) -> Void)
}

public enum FinderBridge {
  /// Of what is said here. App and extension come together, but an old extension can still be running after an update.
  public static let version = 2
  /// In an error: the ID of the item that isn't there any more.
  public static let missing = "IDKMissingItem"
  public static let serviceName = "dev.idkconnect.mac.files.service"
  public static let root = "root"
  /// The domain that is always empty and hidden.
  public static let helper = "helper"
  /// Asked for like a folder: all that is known, wherever it is.
  public static let everything = "everything"

  public static func questions() -> NSXPCInterface {
    let interface = NSXPCInterface(with: FinderQuestions.self)
    let items = NSSet(objects: NSArray.self, BridgeItem.self) as! Set<AnyHashable>
    interface.setClasses(items, for: #selector(FinderQuestions.children(_:after:reply:)), argumentIndex: 0, ofReply: true)
    return interface
  }
  public static func service() -> NSXPCInterface { NSXPCInterface(with: FinderExtensionService.self) }
}

/// Does only the first of several things.
public final class Once: Sendable {
  private let state = Mutex(false)
  public var isDone: Bool { state.withLock { $0 } }
  public init() {}
  public func run(_ work: () -> Void) {
    let isFirst = state.withLock { isDone in
      defer { isDone = true }
      return !isDone
    }
    if isFirst { work() }
  }
}

/// A file or folder on its way between the two.
@objc(IDKBridgeItem) public final class BridgeItem: NSObject, NSSecureCoding, Sendable {
  public static let supportsSecureCoding = true
  public let id: String, parent: String, name: String, isFolder: Bool, size: Int64, modified: Int64
  /// 0: only reading. 1: something can be put into it. 2: everything.
  public let rights: Int

  public init(id: String, parent: String, name: String, isFolder: Bool, size: Int64, modified: Int64, rights: Int = 0) {
    self.rights = rights
    (self.id, self.parent, self.name, self.isFolder, self.size, self.modified) = (id, parent, name, isFolder, size, modified)
  }
  public init?(coder: NSCoder) {
    guard let id = coder.decodeObject(of: NSString.self, forKey: "id"), let parent = coder.decodeObject(of: NSString.self, forKey: "parent"),
          let name = coder.decodeObject(of: NSString.self, forKey: "name") else { return nil }
    (self.id, self.parent, self.name) = (id as String, parent as String, name as String)
    rights = coder.decodeInteger(forKey: "rights")
    (isFolder, size, modified) = (coder.decodeBool(forKey: "isFolder"), coder.decodeInt64(forKey: "size"), coder.decodeInt64(forKey: "modified"))
  }
  public func encode(with coder: NSCoder) {
    coder.encode(id as NSString, forKey: "id")
    coder.encode(parent as NSString, forKey: "parent")
    coder.encode(name as NSString, forKey: "name")
    coder.encode(isFolder, forKey: "isFolder")
    coder.encode(size, forKey: "size")
    coder.encode(rights, forKey: "rights")
    coder.encode(modified, forKey: "modified")
  }
}

/// What is different about an item. nil: as before.
@objc(IDKBridgeChange) public final class BridgeChange: NSObject, NSSecureCoding, Sendable {
  public static let supportsSecureCoding = true
  /// The version that new contents were made from.
  public let base: String?, name: String?, parent: String?, modified: Int64
  /// How it is called and where it is on the Mac, changed or not.
  public let itemName: String?, itemParent: String?

  public init(base: String?, name: String?, parent: String?, modified: Int64, itemName: String?, itemParent: String?) {
    (self.base, self.name, self.parent, self.modified, self.itemName, self.itemParent) = (base, name, parent, modified, itemName, itemParent)
  }
  public init?(coder: NSCoder) {
    func text(_ key: String) -> String? { coder.decodeObject(of: NSString.self, forKey: key) as String? }
    (base, name, parent, modified) = (text("base"), text("name"), text("parent"), coder.decodeInt64(forKey: "modified"))
    (itemName, itemParent) = (text("itemName"), text("itemParent"))
  }
  public func encode(with coder: NSCoder) {
    coder.encode(itemName as NSString?, forKey: "itemName")
    coder.encode(itemParent as NSString?, forKey: "itemParent")
    coder.encode(base as NSString?, forKey: "base")
    coder.encode(name as NSString?, forKey: "name")
    coder.encode(parent as NSString?, forKey: "parent")
    coder.encode(modified, forKey: "modified")
  }
}

@objc(IDKBridgeChanges) public final class BridgeChanges: NSObject, NSSecureCoding, Sendable {
  public static let supportsSecureCoding = true
  public let changed: [BridgeItem], removed: [String], now: Int64, isMore: Bool
  /// It was too long ago to say what is different. The rest is empty.
  public let startsAgain: Bool

  public init(changed: [BridgeItem], removed: [String], now: Int64, isMore: Bool, startsAgain: Bool) {
    (self.changed, self.removed, self.now, self.isMore, self.startsAgain) = (changed, removed, now, isMore, startsAgain)
  }
  public init?(coder: NSCoder) {
    guard let changed = coder.decodeArrayOfObjects(ofClass: BridgeItem.self, forKey: "changed"),
          let removed = coder.decodeArrayOfObjects(ofClass: NSString.self, forKey: "removed") else { return nil }
    (self.changed, self.removed) = (changed, removed.map { $0 as String })
    (now, isMore, startsAgain) = (coder.decodeInt64(forKey: "now"), coder.decodeBool(forKey: "isMore"), coder.decodeBool(forKey: "startsAgain"))
  }
  public func encode(with coder: NSCoder) {
    coder.encode(changed as NSArray, forKey: "changed")
    coder.encode(removed as NSArray, forKey: "removed")
    coder.encode(now, forKey: "now")
    coder.encode(isMore, forKey: "isMore")
    coder.encode(startsAgain, forKey: "startsAgain")
  }
}
