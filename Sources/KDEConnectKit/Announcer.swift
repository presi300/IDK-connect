import Foundation
import NIOCore
import NIOPosix

public struct DiscoveredDevice: Sendable, Equatable {
  public let id: String
  public let name: String?
  public let host: String
  public let port: Int
  public let protocolVersion: Int

  public init(id: String, name: String?, host: String, port: Int, protocolVersion: Int) {
    self.id = id
    self.name = name
    self.host = host
    self.port = port
    self.protocolVersion = protocolVersion
  }
}

public enum DiscoveryProblem: Sendable, Equatable { case localNetworkDenied, portsInUse }

/// Finds devices, and lets them find us.
public protocol Discovery: Sendable {
  var found: AsyncStream<DiscoveredDevice> { get async }
  /// nil means the last problem is over.
  var problems: AsyncStream<DiscoveryProblem?> { get async }
  func start(identity: DeviceIdentity, tcpPort: Int) async throws
  /// Tells the whole network, and each saved address directly, that we are here.
  func announce(to savedAddresses: [String]) async
  /// Asks the device at one address to connect to us.
  func invite(_ address: String) async
  func stop() async
}

/// The device an announcement describes, or nil if it isn't one we can use.
public func parseDiscovery(_ datagram: [UInt8], from host: String, ownID: String) -> DiscoveredDevice? {
  guard datagram.count <= PacketLimit.identity,
        let packet = try? Packet.decode(datagram), packet.type == "kdeconnect.identity",
        let id = packet.string("deviceId"), let port = packet.int("tcpPort"), let version = packet.int("protocolVersion")
  else { return nil }
  return usableDevice(id: id, name: packet.string("deviceName"), host: host, port: Int(port), version: Int(version), ownID: ownID)
}

private func usableDevice(id: String, name: String?, host: String, port: Int, version: Int, ownID: String) -> DiscoveredDevice? {
  guard id != ownID, DeviceRules.isValidID(id), version >= DeviceRules.protocolVersion, (1716...1764).contains(port) else { return nil }
  return DiscoveredDevice(id: id, name: name.flatMap(DeviceRules.cleanName), host: host, port: port, protocolVersion: version)
}

/// Discovery on the local network with UDP broadcasts and Bonjour.
public actor LANDiscovery: Discovery {
  public let found: AsyncStream<DiscoveredDevice>
  public let problems: AsyncStream<DiscoveryProblem?>

  private let udpPort: Int
  private let listenPort: Int
  private let broadcastAddress: String
  private let serviceType: String
  private let log: ConnectionLog?
  private let interfaces: @Sendable () -> [String]
  private let foundContinuation: AsyncStream<DiscoveredDevice>.Continuation
  private let problemContinuation: AsyncStream<DiscoveryProblem?>.Continuation

  private var identity: DeviceIdentity?
  private var announcement: [UInt8] = []
  private var tcpPort = 0
  private var socket: (any Channel)?
  private var bonjour: Bonjour?
  private var bonjourResult = BonjourResult.working
  private var portBusy = false
  /// Set while the UDP port is being opened, so that overlapping calls share it.
  private var opening: Task<Void, Never>?
  /// Addresses whose interface refused the last announcement.
  private var refusing: Set<String> = []
  private var reportedProblem: DiscoveryProblem?

  public init(udpPort: Int = 1716, log: ConnectionLog? = nil, interfaces: @escaping @Sendable () -> [String] = systemIPv4Addresses) {
    self.init(udpPort: udpPort, broadcastAddress: "255.255.255.255", serviceType: "_kdeconnect._udp", log: log, interfaces: interfaces)
  }

  init(udpPort: Int, listenPort: Int? = nil, broadcastAddress: String, serviceType: String, log: ConnectionLog? = nil,
       interfaces: @escaping @Sendable () -> [String]) {
    self.udpPort = udpPort
    self.listenPort = listenPort ?? udpPort
    self.broadcastAddress = broadcastAddress
    self.serviceType = serviceType
    self.log = log
    self.interfaces = interfaces
    (found, foundContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(100))
    (problems, problemContinuation) = AsyncStream.makeStream()
  }

  public func start(identity: DeviceIdentity, tcpPort: Int) async throws {
    await stop()
    announcement = try identity.discoveryPacket(tcpPort: tcpPort).encoded()
    self.identity = identity
    self.tcpPort = tcpPort
    await listen()

    let ownID = identity.id, continuation = foundContinuation
    let bonjour = Bonjour(
      type: serviceType,
      onFound: { service in
        guard let version = service.txt["protocol"].flatMap({ Int($0) }),
              let device = usableDevice(id: service.txt["id"] ?? service.name, name: service.txt["name"], host: service.host,
                                        port: service.port, version: version, ownID: ownID)
        else { return }
        continuation.yield(device)
      },
      onResult: { [weak self] result in
        Task { await self?.bonjourReported(result) }
      })
    self.bonjour = bonjour
    advertise()
    bonjour.browse()
  }

  public func announce(to savedAddresses: [String]) async {
    guard let bonjour else { return }
    // Something that was wrong before may have been put right since.
    if socket == nil { await listen() }
    guard self.bonjour === bonjour else { return }
    if bonjourResult != .working { advertise() }
    bonjour.browse()

    let bytes = announcement, port = udpPort, everyone = broadcastAddress
    let addresses = interfaces()
    // An interface may refuse, as VPNs do. The others still count.
    let refused = Set(addresses.filter { !sendDatagram(bytes, to: everyone, port: port, from: $0) })
    let news = refused.subtracting(refusing)
    refusing = refused
    for address in news.sorted() { await log?.add("announcement refused on \(address)") }
    await withTaskGroup(of: Void.self) { group in
      for address in Set(savedAddresses) { group.addTask { await sendDirectly(bytes, to: address, port: port) } }
    }
  }

  public func invite(_ address: String) async {
    guard bonjour != nil else { return }
    await sendDirectly(announcement, to: address, port: udpPort)
  }

  public func stop() async {
    bonjour?.stop()
    bonjour = nil
    await opening?.value
    let old = socket
    socket = nil
    try? await old?.close()
    bonjourResult = .working
  }

  private func advertise() {
    guard let identity else { return }
    bonjour?.register(name: identity.id, port: tcpPort, txt: [
      "id": identity.id, "name": identity.name, "protocol": String(DeviceRules.protocolVersion),
    ])
  }

  var isListening: Bool { socket != nil }

  private func listen() async {
    let task = opening ?? Task { await open() }
    opening = task
    await task.value
  }

  private func open() async {
    defer { opening = nil }
    guard socket == nil, let ownID = identity?.id else { return }
    let continuation = foundContinuation
    let channel = try? await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .channelInitializer { channel in
        channel.eventLoop.makeCompletedFuture {
          try channel.pipeline.syncOperations.addHandler(AnnouncementReader(ownID: ownID, found: continuation))
        }
      }
      .bind(host: "0.0.0.0", port: listenPort).get()
    socket = channel
    portBusy = channel == nil
    reportProblem()
  }

  private func bonjourReported(_ result: BonjourResult) {
    if result != bonjourResult, case .failed(let code) = result { Task { await log?.add("Bonjour failed: \(code)") } }
    bonjourResult = result
    reportProblem()
  }

  private func reportProblem() {
    let problem: DiscoveryProblem? = bonjourResult == .denied ? .localNetworkDenied : portBusy ? .portsInUse : nil
    guard problem != reportedProblem else { return }
    reportedProblem = problem
    problemContinuation.yield(problem)
  }
}

private final class AnnouncementReader: ChannelInboundHandler {
  typealias InboundIn = AddressedEnvelope<ByteBuffer>
  private let ownID: String
  private let found: AsyncStream<DiscoveredDevice>.Continuation

  init(ownID: String, found: AsyncStream<DiscoveredDevice>.Continuation) {
    self.ownID = ownID
    self.found = found
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    let datagram = unwrapInboundIn(data)
    guard let host = datagram.remoteAddress.ipAddress,
          let device = parseDiscovery(Array(datagram.data.readableBytesView), from: host, ownID: ownID) else { return }
    found.yield(device)
  }

  // A failed read, such as an ICMP refusal, must not end discovery.
  func errorCaught(context: ChannelHandlerContext, error: any Error) {}
}

// MARK: Sending

/// This Mac's IPv4 addresses on interfaces that are up, without loopback.
public func systemIPv4Addresses() -> [String] {
  interfaceAddresses().filter { $0.isUsable }.map(\.address)
}

private struct InterfaceAddress { let address: String; let index: UInt32; let isUsable: Bool }

private func interfaceAddresses() -> [InterfaceAddress] {
  var first: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&first) == 0 else { return [] }
  defer { freeifaddrs(first) }
  return sequence(first: first) { $0?.pointee.ifa_next }.compactMap { item in
    guard let item, let socketAddress = item.pointee.ifa_addr, let address = ipv4String(socketAddress) else { return nil }
    let flags = Int32(bitPattern: item.pointee.ifa_flags)
    return InterfaceAddress(
      address: address, index: if_nametoindex(item.pointee.ifa_name),
      isUsable: flags & IFF_UP != 0 && flags & IFF_RUNNING != 0 && flags & IFF_LOOPBACK == 0)
  }
}

private let lookupQueue = DispatchQueue(label: "KDEConnectKit.Lookup", attributes: .concurrent)

/// Sends to a device's address or host name. Looking up a name can block, so it happens on its own queue.
private func sendDirectly(_ bytes: [UInt8], to host: String, port: Int) async {
  await withCheckedContinuation { continuation in
    lookupQueue.async {
      if let address = lookUpIPv4(host) { _ = sendDatagram(bytes, to: address, port: port) }
      continuation.resume()
    }
  }
}

private func lookUpIPv4(_ host: String) -> String? {
  var hints = addrinfo()
  hints.ai_family = AF_INET
  hints.ai_socktype = SOCK_DGRAM
  var result: UnsafeMutablePointer<addrinfo>?
  guard getaddrinfo(host, nil, &hints, &result) == 0 else { return nil }
  defer { freeaddrinfo(result) }
  return result.flatMap { ipv4String($0.pointee.ai_addr) }
}

/// Sends one datagram, optionally from one interface's address and through that interface only.
private func sendDatagram(_ bytes: [UInt8], to host: String, port: Int, from source: String? = nil) -> Bool {
  let descriptor = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
  guard descriptor >= 0 else { return false }
  defer { close(descriptor) }
  var on: CInt = 1
  setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<CInt>.size))
  if let source {
    guard var index = interfaceAddresses().first(where: { $0.address == source })?.index else { return false }
    setsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size))
    guard withSocketAddress(source, port: 0, { Darwin.bind(descriptor, $0, $1) }) == 0 else { return false }
  }
  return withSocketAddress(host, port: port) { sendto(descriptor, bytes, bytes.count, 0, $0, $1) } == bytes.count
}

private func withSocketAddress<Result>(_ host: String, port: Int, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) -> Result? {
  var address = sockaddr_in()
  address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  address.sin_family = sa_family_t(AF_INET)
  address.sin_port = in_port_t(port).bigEndian
  guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return nil }
  return withUnsafePointer(to: address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
  }
}
