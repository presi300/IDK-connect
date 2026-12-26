import CryptoKit
import FileProvider
import FinderBridge
import UniformTypeIdentifiers

/// A file or folder as Finder wants it. Nothing about it can be changed.
final class Item: NSObject, NSFileProviderItem, Sendable {
  private let item: BridgeItem
  init(_ item: BridgeItem) { self.item = item }

  static func identifier(_ id: String) -> NSFileProviderItemIdentifier { id == FinderBridge.root ? .rootContainer : .init(id) }
  static func id(_ identifier: NSFileProviderItemIdentifier) -> String { identifier == .rootContainer ? FinderBridge.root : identifier.rawValue }

  var itemIdentifier: NSFileProviderItemIdentifier { Self.identifier(item.id) }
  var parentItemIdentifier: NSFileProviderItemIdentifier { Self.identifier(item.parent) }
  var filename: String { item.name.isEmpty ? "/" : item.name }
  var contentType: UTType {
    if item.isFolder { return .folder }
    return UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
  }
  var capabilities: NSFileProviderItemCapabilities { item.isFolder ? [.allowsReading, .allowsContentEnumerating] : [.allowsReading] }
  var fileSystemFlags: NSFileProviderFileSystemFlags { item.isFolder ? [.userReadable, .userExecutable] : [.userReadable] }
  var itemVersion: NSFileProviderItemVersion {
    // A folder's date says that something in it is different, not the folder.
    let content = item.isFolder ? "folder" : "\(item.size) \(item.modified)"
    return .init(contentVersion: Data(content.utf8), metadataVersion: Data(SHA256.hash(data: Data("\(content) \(item.modified) \(item.parent) \(item.name)".utf8))))
  }
  var documentSize: NSNumber? { item.isFolder ? nil : NSNumber(value: item.size) }
  var contentModificationDate: Date? { item.modified == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(item.modified)) }
}
