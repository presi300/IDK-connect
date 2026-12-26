import Foundation
import NIOCore
import Synchronization

/// Where a paired, connected device is, and how to recognize it.
public struct TransferPeer: Sendable {
  let host: String
  let certificateDER: [UInt8]
}

/// What transfers need from the main connection.
public protocol TransferConnection: Sendable {
  func send(_ packet: Packet, to id: String) async throws
  /// nil if it isn't paired and connected.
  func transferPeer(_ id: String) async -> TransferPeer?
  func isPaired(_ id: String) async -> Bool
  func acceptsFiles(from id: String) async -> Bool
}

public struct TransferTiming: Sendable {
  /// How long a device may take to fetch what we offer.
  public var wait: Duration = .seconds(30)
  /// How long nothing may arrive or leave.
  public var pause: Duration = .seconds(25)
  /// When a device hasn't said how many files there are: how long after the last one to assume that it was the last.
  public var quiet: Duration = .seconds(1)
  /// When it has: how long to wait for the next one.
  public var missing: Duration = .seconds(10)
  public init() {}
}

/// Every file on its way to or from a device.
///
/// This is apart from the features of a connection, so that a transfer can go on while the main connection is replaced.
public actor Transfers {
  private static let mostAtOnce = 16
  private static let updateInterval: Duration = .milliseconds(100)

  private struct Incoming {
    /// What the device said when it began, to recognize the rest of a batch.
    let announced: Announcement
    var fetches: [UUID: Task<Void, Never>] = [:]
    var ending: Task<Void, Never>?
  }
  private struct Announcement: Equatable { let device: String; let files: Int64?; let total: Int64? }

  /// The newest state of all transfers, in the order they began.
  public nonisolated let updates: AsyncStream<[Transfer]>
  private let publisher: AsyncStream<[Transfer]>.Continuation

  private let inbox: FileInbox
  private let sender: PayloadSender
  private let receiver: PayloadReceiver
  private let timing: TransferTiming
  private let log: ConnectionLog?
  private let connection: @Sendable () -> (any TransferConnection)?
  private let onFinish: @Sendable (Transfer) async -> Void

  private var all: [Transfer] = []
  /// Files that a batch still has to send, the current one first.
  private var left: [UUID: [ChosenFile]] = [:]
  private var sending: [UUID: Task<Void, Never>] = [:]
  /// Devices that are being sent something.
  private var busy: Set<String> = []
  private var incoming: [UUID: Incoming] = [:]
  /// Batches given up here, whose other files may still be offered.
  private var refused: [(what: Announcement, until: ContinuousClock.Instant)] = []
  private var lastUpdate = ContinuousClock.now - updateInterval
  private var nextUpdate: Task<Void, Never>?

  public init(identity: DeviceIdentity, inbox: FileInbox, ports: ClosedRange<Int> = 1739...1764, host: String = "0.0.0.0", timing: TransferTiming = .init(),
              log: ConnectionLog? = nil, connection: @escaping @Sendable () -> (any TransferConnection)?, onFinish: @escaping @Sendable (Transfer) async -> Void = { _ in }) {
    self.inbox = inbox
    self.timing = timing
    self.log = log
    self.connection = connection
    self.onFinish = onFinish
    sender = PayloadSender(identity: identity, ports: ports, host: host, wait: timing.wait, pause: timing.pause)
    receiver = PayloadReceiver(identity: identity)
    (updates, publisher) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  // MARK: What the user does

  /// Throws a `TransferError` and sends nothing if one of the files can't be sent.
  public func send(_ files: [URL], to id: String) async throws {
    let chosen = try files.map { try ChosenFile($0) }
    guard let first = chosen.first else { return }
    guard await connection()?.transferPeer(id) != nil else { throw TransferError.notConnected }
    let transfer = Transfer(deviceID: id, direction: .toDevice, files: chosen.count, name: first.url.lastPathComponent, total: chosen.reduce(0) { $0 + $1.size })
    all.append(transfer)
    left[transfer.id] = chosen
    publish()
    sendNext(to: id)
  }

  /// Sends what is left of a batch that failed.
  public func retry(_ id: UUID) {
    guard let index = index(id), case .failed = all[index].state, let previous = left[id], let first = previous.first else { return }
    let old = all[index]
    // As they are now: a file that changed is why most of these failed.
    let files: [ChosenFile]
    do { files = try previous.map { try ChosenFile($0.url) } } catch {
      all[index].state = .failed(error as? TransferError ?? .cannotRead)
      return publish()
    }
    left[id] = files
    all[index] = Transfer(id: id, deviceID: old.deviceID, direction: .toDevice, files: files.count, name: first.url.lastPathComponent, total: files.reduce(0) { $0 + $1.size })
    publish()
    sendNext(to: old.deviceID)
  }

  public func cancel(_ id: UUID) { end(id, as: .cancelled) }

  /// Forgets one that is over.
  public func remove(_ id: UUID) {
    guard let index = index(id), all[index].state.isOver else { return }
    all.remove(at: index)
    left[id] = nil
    publish()
  }

  /// Stops everything from and to a device, or one direction.
  public func stop(_ deviceID: String, _ direction: Transfer.Direction? = nil) {
    for transfer in all where transfer.deviceID == deviceID && direction ?? transfer.direction == transfer.direction { cancel(transfer.id) }
  }

  public func stopAll() { for transfer in all { cancel(transfer.id) } }

  /// Stops what the user no longer wants, after the device was unpaired or a switch was turned off.
  func stopUnwanted(_ deviceID: String) async {
    guard let connection = connection() else { return }
    if await !connection.isPaired(deviceID) { return stop(deviceID) }
    if await !connection.acceptsFiles(from: deviceID) { stop(deviceID, .fromDevice) }
  }

  /// Sends something small that isn't a file of the user, such as a cover. It isn't listed. Returns once the device has it.
  public func send(_ data: Data, with packet: Packet, to id: String) async throws {
    guard let connection = connection(), let peer = await connection.transferPeer(id) else { throw TransferError.notConnected }
    var packet = packet
    packet.payloadSize = Int64(data.count)
    let rest = Mutex(ByteBuffer(bytes: data))
    try await sender.send(
      size: Int64(data.count), to: peer.certificateDER, at: peer.host, read: { most in rest.withLock { $0.readSlice(length: min(most, $0.readableBytes)) } },
      announce: { [packet] port in
        var packet = packet
        packet.payloadPort = port
        try await connection.send(packet, to: id)
      }, progress: { _ in })
  }

  // MARK: Sending

  private func sendNext(to deviceID: String) {
    guard !busy.contains(deviceID), let next = all.first(where: { $0.deviceID == deviceID && $0.direction == .toDevice && $0.state == .waiting }) else { return }
    busy.insert(deviceID)
    change(next.id) { $0.state = .running }
    let task = Task { await sendBatch(next.id, to: deviceID) }
    sending[next.id] = task
    Task {
      await log?.add("sending \(next.files == 1 ? "a file" : "files")", device: deviceID)
      await task.value
      sending[next.id] = nil
      busy.remove(deviceID)
      sendNext(to: deviceID)
    }
  }

  private func sendBatch(_ id: UUID, to deviceID: String) async {
    guard let files = left[id], let total = files.isEmpty ? nil : files.reduce(0, { $0 + $1.size }) else { return }
    var before: Int64 = 0
    do {
      for file in files {
        let part = UUID()
        change(id) {
          $0.name = file.url.lastPathComponent
          $0.begin(part, size: file.size)
        }
        try await send(file, part, of: id, to: deviceID, before: before, more: ["numberOfFiles": .int(Int64(files.count)), "totalPayloadSize": .int(total)])
        try Task.checkCancellation()
        before += file.size
        left[id]?.removeFirst()
        change(id) { $0.finished += 1; $0.bytes = before; $0.finish(part) }
      }
      end(id, as: .done)
    } catch {
      end(id, as: .failed(await reason(error, deviceID)))
    }
  }

  private func send(_ chosen: ChosenFile, _ part: UUID, of id: UUID, to deviceID: String, before: Int64, more: [String: JSONValue]) async throws {
    guard let connection = connection(), let peer = await connection.transferPeer(deviceID) else { throw TransferError.notConnected }
    let file = try OutgoingFile(chosen.url)
    // The device was told the total.
    guard file.size == chosen.size else { throw TransferError.changed }
    var packet = Packet(type: "kdeconnect.share.request", body: more)
    packet.body["filename"] = .string(chosen.url.lastPathComponent.precomposedStringWithCanonicalMapping)
    packet.body["lastModified"] = .int(Int64(file.modified.tv_sec) * 1000 + Int64(file.modified.tv_nsec) / 1_000_000)
    // An empty one has no payload.
    guard file.size > 0 else { return try await connection.send(packet, to: deviceID) }
    packet.payloadSize = file.size
    try await sender.send(
      size: file.size, to: peer.certificateDER, at: peer.host, read: { try await file.read($0) },
      announce: { [packet] port in
        var packet = packet
        packet.payloadPort = port
        try await connection.send(packet, to: deviceID)
      },
      progress: { count in Task { await self.sent(count, of: part, after: before, in: id) } })
  }

  /// These reports may overtake each other.
  private func sent(_ bytes: Int64, of part: UUID, after before: Int64, in id: UUID) { change(id) { $0.bytes = max($0.bytes, before + bytes); $0.got(bytes, of: part) } }

  // MARK: Receiving

  /// Returns at once. The device waits only a short time, so everything it offers is fetched right away.
  public func receive(_ packet: Packet, from deviceID: String) {
    let files = packet.int("numberOfFiles").flatMap { $0 > 0 ? min($0, 1_000_000) : nil }
    let total = packet.int("totalPayloadSize").flatMap { $0 > 0 ? $0 : nil }
    let latest = all.last { $0.deviceID == deviceID && $0.direction == .fromDevice && $0.state == .running }
    if packet.type == "kdeconnect.share.request.update" {
      if let latest { change(latest.id) { $0.files = max($0.finished, Int(files ?? Int64($0.files))); $0.total = total ?? $0.total } }
      return
    }
    let announced = Announcement(device: deviceID, files: files, total: total)
    refused.removeAll { $0.until < .now }
    if let index = refused.firstIndex(where: { $0.what == announced && (files ?? 1) > 1 }) {
      refused[index].until = .now + .seconds(2)
      return decline(packet, from: deviceID)
    }
    guard incoming.values.reduce(0, { $0 + $1.fetches.count }) < Self.mostAtOnce else { return decline(packet, from: deviceID) }

    let name = receivedName(packet.string("filename")), size = packet.payloadSize.flatMap { $0 >= 0 ? $0 : nil }
    let id: UUID
    if let latest, let batch = incoming[latest.id], files == nil || latest.finished + batch.fetches.count < latest.files {
      id = latest.id
      change(id) { transfer in
        transfer.name = name
        guard files == nil else { return }
        transfer.files += 1
        transfer.total = transfer.total.flatMap { total in
          // A device can claim any size.
          size.flatMap { size in
            let (sum, isTooMuch) = total.addingReportingOverflow(size)
            return isTooMuch ? nil : sum
          }
        }
      }
    } else {
      // Files without a size, or empty ones, have no payload size to add up.
      let isEmpty = packet.payloadPort == nil && packet.payloadSize ?? 0 <= 0
      var transfer = Transfer(deviceID: deviceID, direction: .fromDevice, files: Int(files ?? 1), name: name, total: total ?? (isEmpty ? 0 : size))
      transfer.state = .running
      id = transfer.id
      all.append(transfer)
      incoming[id] = Incoming(announced: announced)
      publish()
      Task { await log?.add("receiving \(transfer.files == 1 ? "a file" : "files")", device: deviceID) }
    }
    incoming[id]?.ending?.cancel()
    let key = UUID()
    change(id) { $0.begin(key, size: size) }
    incoming[id]?.fetches[key] = Task { await fetch(packet, key, of: id, from: deviceID) }
  }

  private func fetch(_ packet: Packet, _ key: UUID, of id: UUID, from deviceID: String) async {
    var file: IncomingFile?
    do {
      guard let connection = connection(), let peer = await connection.transferPeer(deviceID), await connection.acceptsFiles(from: deviceID) else { throw TransferError.notConnected }
      let size = packet.payloadSize.flatMap { $0 >= 0 ? $0 : nil }
      do { file = try await inbox.begin(name: packet.string("filename"), size: size) } catch {
        await receiver.decline(host: peer.host, port: packet.payloadPort ?? 0, certificateDER: peer.certificateDER)
        throw error
      }
      guard let arriving = file else { return }
      if packet.payloadPort != nil || size ?? 0 > 0 {
        let arrived = Mutex<Int64>(0)
        _ = try await receiver.receive(host: peer.host, port: packet.payloadPort ?? 0, size: size, certificateDER: peer.certificateDER, pause: timing.pause) { piece in
          try await arriving.write(piece)
          let count = arrived.withLock { $0 += Int64(piece.readableBytes); return $0 }
          await self.change(id) { $0.bytes += Int64(piece.readableBytes); $0.got(count, of: key) }
        }
      }
      guard await connection.acceptsFiles(from: deviceID) else { throw CancellationError() }
      try Task.checkCancellation()
      let modified = packet.int("lastModified").map { Date(timeIntervalSince1970: Double($0) / 1000) }
      let url = try await arriving.finish(modified: modified)
      incoming[id]?.fetches[key] = nil
      change(id) { $0.finished += 1; $0.saved.append(url); $0.finish(key) }
      endWhenComplete(id)
    } catch {
      await file?.discard()
      incoming[id]?.fetches[key] = nil
      end(id, as: error is CancellationError ? .cancelled : .failed(await reason(error, deviceID)))
    }
  }

  private func endWhenComplete(_ id: UUID) {
    guard let batch = incoming[id], batch.fetches.isEmpty, let transfer = index(id).map({ all[$0] }) else { return }
    let isComplete = transfer.finished >= transfer.files
    if isComplete, batch.announced.files != nil { return end(id, as: .done) }
    incoming[id]?.ending?.cancel()
    incoming[id]?.ending = Task { [timing] in
      guard (try? await Task.sleep(for: isComplete ? timing.quiet : timing.missing)) != nil, incoming[id]?.fetches.isEmpty == true else { return }
      end(id, as: isComplete ? .done : .failed(.notAll))
    }
  }

  /// Lets go of what the device offers. It would wait for us otherwise.
  private func decline(_ packet: Packet, from deviceID: String) {
    guard let port = packet.payloadPort else { return }
    Task {
      guard let peer = await connection()?.transferPeer(deviceID) else { return }
      await receiver.decline(host: peer.host, port: port, certificateDER: peer.certificateDER)
    }
  }

  // MARK: Both

  private func index(_ id: UUID) -> Int? { all.firstIndex { $0.id == id } }

  private func change(_ id: UUID, _ change: (inout Transfer) -> Void) {
    // Something that was on its way when it ended comes too late.
    guard let index = index(id), !all[index].state.isOver else { return }
    change(&all[index])
    publish()
  }

  private func end(_ id: UUID, as state: TransferState) {
    guard let index = index(id), !all[index].state.isOver else { return }
    all[index].state = state
    if state == .done { all[index].bytes = max(all[index].bytes, all[index].total ?? 0) }
    sending[id]?.cancel()
    if let batch = incoming.removeValue(forKey: id) {
      batch.ending?.cancel()
      for fetch in batch.fetches.values { fetch.cancel() }
      if state != .done { refused.append((batch.announced, .now + .seconds(2))) }
    }
    if case .failed = state {} else { left[id] = nil }
    publish()
    let transfer = all[index]
    let words = switch state {
    case .failed(let error): "failed: \(error)"
    case .cancelled: "cancelled"
    default: "finished"
    }
    Task {
      await log?.add("transfer \(words)", device: transfer.deviceID)
      await onFinish(transfer)
    }
  }

  /// Puts something that is here already into Downloads.
  public func save(_ bytes: [UInt8], name: String, modified: Date?) async throws(TransferError) -> URL {
    do { return try await inbox.save(bytes, name: name, modified: modified) }
    catch InboxError.noAccess { throw .noAccessToDownloads }
    catch InboxError.diskFull { throw .diskFull }
    catch { throw .cannotSave }
  }

  private func reason(_ error: any Error, _ deviceID: String) async -> TransferError {
    switch error {
    case let error as TransferError: return error
    case InboxError.noAccess: return .noAccessToDownloads
    case InboxError.diskFull: return .diskFull
    case is InboxError: return .cannotSave
    case PayloadError.noFreePort: return .noFreePort
    case PayloadError.notFetched: return .notFetched
    case PayloadError.sourceFailed: return .changed
    case PayloadError.timedOut: return .connectionLost
    case is PayloadError: return await connection()?.transferPeer(deviceID) == nil ? .connectionLost : .stoppedByPhone
    case ManagerError.notConnected: return .notConnected
    default: return .connectionLost
    }
  }

  /// At most ten times a second. The newest state always gets out.
  private func publish() {
    guard nextUpdate == nil else { return }
    let left = Self.updateInterval - (ContinuousClock.now - lastUpdate)
    guard left > .zero else { return publishNow() }
    nextUpdate = Task {
      try? await Task.sleep(for: left)
      nextUpdate = nil
      publishNow()
    }
  }

  private func publishNow() {
    lastUpdate = .now
    publisher.yield(all)
  }
}
