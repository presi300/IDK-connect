import Foundation
import dnssd

struct BonjourService: Sendable, Equatable {
  var name: String
  var host: String
  var port: Int
  var txt: [String: String]
}

enum BonjourResult: Sendable, Equatable { case working, denied, failed(Int32) }

/// Advertises and finds services with Apple's `dnssd` functions.
///
/// `NWListener` can't do this, because the advertised port belongs to a listener of our own.
///
/// All state is touched only on `queue`, where `dnssd` also delivers its callbacks. That is what makes it safe to
/// mark this as Sendable.
final class Bonjour: @unchecked Sendable {
  /// One running `dnssd` request. It is kept in `operations` until its reference is deallocated, so the unretained
  /// pointer given to C stays valid. Like everything here, it is touched only on `queue`.
  private final class Operation: @unchecked Sendable {
    unowned let owner: Bonjour
    var ref: DNSServiceRef?
    var service = BonjourService(name: "", host: "", port: 0, txt: [:])

    init(owner: Bonjour) { self.owner = owner }

    var pointer: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    static func from(_ pointer: UnsafeMutableRawPointer?) -> Operation {
      Unmanaged<Operation>.fromOpaque(pointer!).takeUnretainedValue()
    }
  }

  private let type: String
  private let onFound: @Sendable (BonjourService) -> Void
  private let onResult: @Sendable (BonjourResult) -> Void
  private let queue = DispatchQueue(label: "KDEConnectKit.Bonjour")
  private var registration: Operation?
  private var browsing: Operation?
  private var lookups: [Operation] = []

  init(type: String, onFound: @escaping @Sendable (BonjourService) -> Void, onResult: @escaping @Sendable (BonjourResult) -> Void) {
    self.type = type
    self.onFound = onFound
    self.onResult = onResult
  }

  deinit { for operation in lookups + [registration, browsing].compactMap({ $0 }) { DNSServiceRefDeallocate(operation.ref) } }

  // MARK: Requests

  func register(name: String, port: Int, txt: [String: String]) {
    queue.async { [self] in
      end(&registration)
      let record = Self.encode(txt)
      let operation = Operation(owner: self)
      let error = DNSServiceRegister(
        &operation.ref, 0, 0, name, type, nil, nil, UInt16(port).bigEndian, UInt16(record.count), record,
        { _, _, error, _, _, _, context in Operation.from(context).owner.report(error) }, operation.pointer)
      if begin(operation, error) { registration = operation }
    }
  }

  /// Starts looking, or starts again so that services already known are reported once more.
  func browse() {
    queue.async { [self] in
      end(&browsing)
      for lookup in lookups { DNSServiceRefDeallocate(lookup.ref) }
      lookups = []
      let operation = Operation(owner: self)
      let error = DNSServiceBrowse(
        &operation.ref, 0, 0, type, nil,
        { _, flags, interface, error, name, type, domain, context in
          let owner = Operation.from(context).owner
          owner.report(error)
          guard error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0, let name, let type, let domain else { return }
          owner.resolve(name: name, type: type, domain: domain, interface: interface)
        }, operation.pointer)
      if begin(operation, error) { browsing = operation }
    }
  }

  func stop() {
    queue.sync {
      end(&registration)
      end(&browsing)
      for lookup in lookups { DNSServiceRefDeallocate(lookup.ref) }
      lookups = []
    }
  }

  // MARK: Looking up what was found

  private func resolve(name: UnsafePointer<CChar>, type: UnsafePointer<CChar>, domain: UnsafePointer<CChar>, interface: UInt32) {
    let operation = Operation(owner: self)
    operation.service.name = String(cString: name)
    let error = DNSServiceResolve(
      &operation.ref, 0, interface, name, type, domain,
      { _, _, interface, error, _, host, port, length, record, context in
        let operation = Operation.from(context)
        if error == kDNSServiceErr_NoError, let host {
          operation.service.port = Int(UInt16(bigEndian: port))
          operation.service.txt = Bonjour.decode(UnsafeBufferPointer(start: record, count: Int(length)))
          operation.owner.findAddress(of: operation.service, host: host, interface: interface)
        }
        operation.owner.finish(operation)
      }, operation.pointer)
    if begin(operation, error) { lookups.append(operation) }
  }

  private func findAddress(of service: BonjourService, host: UnsafePointer<CChar>, interface: UInt32) {
    let operation = Operation(owner: self)
    operation.service = service
    let error = DNSServiceGetAddrInfo(
      &operation.ref, 0, interface, DNSServiceProtocol(kDNSServiceProtocol_IPv4), host,
      { _, _, _, error, _, address, _, context in
        let operation = Operation.from(context)
        if error == kDNSServiceErr_NoError, let address, let host = ipv4String(address) {
          operation.service.host = host
          operation.owner.onFound(operation.service)
        }
        operation.owner.finish(operation)
      }, operation.pointer)
    if begin(operation, error) { lookups.append(operation) }
  }

  // MARK: Bookkeeping

  private func begin(_ operation: Operation, _ error: DNSServiceErrorType) -> Bool {
    guard error == kDNSServiceErr_NoError else {
      report(error)
      return false
    }
    DNSServiceSetDispatchQueue(operation.ref, queue)
    return true
  }

  private func end(_ operation: inout Operation?) {
    if let ref = operation?.ref { DNSServiceRefDeallocate(ref) }
    operation = nil
  }

  /// Ends a lookup once its callback has returned.
  private func finish(_ operation: Operation) {
    queue.async { [self] in
      guard let index = lookups.firstIndex(where: { $0 === operation }) else { return }
      lookups.remove(at: index)
      DNSServiceRefDeallocate(operation.ref)
    }
  }

  private func report(_ error: DNSServiceErrorType) {
    switch Int(error) {
    case kDNSServiceErr_NoError: onResult(.working)
    case kDNSServiceErr_PolicyDenied: onResult(.denied)
    default: onResult(.failed(error))
    }
  }

  // MARK: TXT records: a length byte, then "key=value", for each entry

  static func encode(_ txt: [String: String]) -> [UInt8] {
    txt.sorted { $0.key < $1.key }.flatMap { key, value in
      var entry: [UInt8] = []
      for character in "\(key)=\(value)" {
        guard entry.count + character.utf8.count <= 255 else { break }
        entry += character.utf8
      }
      return [UInt8(entry.count)] + entry
    }
  }

  private static func decode(_ record: UnsafeBufferPointer<UInt8>) -> [String: String] {
    var txt: [String: String] = [:]
    var rest = record[...]
    while let length = rest.popFirst() {
      let entry = rest.prefix(Int(length))
      rest = rest.dropFirst(Int(length))
      let parts = entry.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
      if parts.count == 2 { txt[String(decoding: parts[0], as: UTF8.self)] = String(decoding: parts[1], as: UTF8.self) }
    }
    return txt
  }
}

func ipv4String(_ address: UnsafePointer<sockaddr>) -> String? {
  guard address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
  return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
    var ip = pointer.pointee.sin_addr
    var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    guard inet_ntop(AF_INET, &ip, &text, socklen_t(text.count)) != nil else { return nil }
    return String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
  }
}
