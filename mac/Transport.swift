import CoreWLAN
import CryptoKit
import Foundation
import IOBluetooth
import Network
import OSLog

private let wirelessLogger = Logger(subsystem: "local.mytrans.desktop", category: "Wireless")
// Callers supply fixed event names only. Never include addresses or offer data.
func radioLog(_ message: String) {
  wirelessLogger.notice("\(message, privacy: .public)")
}

extension FixedWidthInteger {
  var bytes: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
}

enum Fault: Error { case protocolError }
let limit = 262144
let uuid = UUID(uuidString: "2bd1d644-f348-4c66-b002-4ece51c32b4d")!
func later(_ t: Double, _ block: @escaping () -> Void) {
  DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: block)
}

// UI categories. Individual wireless paths stay inside negotiation.
enum TransferMode: String {
  case bluetooth = "蓝牙直连"
  case wireless = "无线加速"
  case usb = "USB 直连"
}

final class Fast {
  let conn: NWConnection
  let key: SymmetricKey
  var tx: UInt64 = 0, rx: UInt64 = 0
  var failed: (() -> Void)?
  var onFrame: ((UInt8, Data) -> Void)?
  init(connection: NWConnection, key: SymmetricKey) {
    conn = connection
    self.key = key
  }
  init?(_ offer: Data, localPort: UInt16? = nil, linkLocalInterface: String? = nil,
        peerToPeer: Bool = false) {
    guard offer.first == 1 else { return nil }
    let a = [UInt8](offer)
    let host: NWEndpoint.Host
    let end: Int
    if let name = linkLocalInterface {
      guard localPort == nil, a.count == 51, a[1] == 0xfe, a[2] & 0xc0 == 0x80,
        if_nametoindex(name) != 0 else { return nil }
      let address = stride(from: 1, to: 17, by: 2).map {
        String(UInt16(a[$0]) << 8 | UInt16(a[$0 + 1]), radix: 16)
      }.joined(separator: ":")
      guard let ip = IPv6Address(address + "%" + name) else { return nil }
      host = .ipv6(ip)
      end = 17
    } else {
      guard a.count == 39,
        localPort != nil || a[1] == 10 || (a[1] == 192 && a[2] == 168)
          || (a[1] == 172 && (16...31).contains(a[2])) else { return nil }
      host = NWEndpoint.Host(a[1...4].map(String.init).joined(separator: "."))
      end = 5
    }
    let number = localPort ?? (UInt16(a[end]) * 256 + UInt16(a[end + 1]))
    guard number > 0, let port = NWEndpoint.Port(rawValue: number) else { return nil }
    key = SymmetricKey(data: offer.suffix(32))
    let opts = NWProtocolTCP.Options()
    opts.noDelay = true
    let params = NWParameters(tls: nil, tcp: opts)
    // A scoped IPv6 literal already identifies the interface. Requiring a
    // default Wi-Fi path as well can wait for DHCP on a local-only network.
    if linkLocalInterface == nil {
      params.requiredInterfaceType = localPort == nil ? .wifi : .loopback
    }
    params.includePeerToPeer = peerToPeer
    params.preferNoProxies = true
    conn = NWConnection(
      host: host, port: port,
      using: params)
  }
  func start() {
    conn.stateUpdateHandler = { [weak self] s in
      guard let self else { return }
      switch s {
      case .ready:
        self.read()
        self.send(0, Data([1]), {})
      case .failed: self.failed?()
      default: break
      }
    }
    conn.start(queue: .main)
  }
  func send(_ type: UInt8, _ payload: Data, _ done: @escaping () -> Void) {
    do {
      let nonce = try AES.GCM.Nonce(data: UInt32(0).bytes + tx.bytes)
      tx += 1
      let box = try AES.GCM.seal(Data([type]) + payload, using: key, nonce: nonce)
      let b = box.ciphertext + box.tag
      conn.send(
        content: UInt32(b.count).bytes + b,
        completion: .contentProcessed { [weak self] e in
          if e != nil { self?.failed?() } else { done() }
        })
    } catch { failed?() }
  }
  func take(_ n: Int, _ block: @escaping (Data) -> Void) {
    conn.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] b, _, _, _ in
      guard let b, b.count == n else {
        self?.failed?()
        return
      }
      block(b)
    }
  }
  func read() {
    take(4) { [weak self] header in
      let n = header.reduce(0) { $0 * 256 + Int($1) }
      guard (17...limit + 17).contains(n) else {
        self?.failed?()
        return
      }
      self?.take(n) { [weak self] body in
        guard let self else { return }
        do {
          let nonce = try AES.GCM.Nonce(data: UInt32(1).bytes + self.rx.bytes)
          self.rx += 1
          let box = try AES.GCM.SealedBox(
            nonce: nonce, ciphertext: body.dropLast(16), tag: body.suffix(16))
          let b = try AES.GCM.open(box, using: self.key)
          self.onFrame?(b[0], Data(b.dropFirst()))
          self.read()
        } catch { self.failed?() }
      }
    }
  }
  func close() {
    failed = nil
    onFrame = nil
    conn.cancel()
  }
}

// Versioned HELLO. Each field is a length-prefixed v1 endpoint or [1] for absent.
struct Routes {
  let flags: UInt8
  let usb, ipv4, ipv6, peer: Data
  var extended: Bool { flags & 4 != 0 }

  static func request(idleWiFi: Bool) -> UInt8 {
    // 0x20 requests versioned routes, 0x80 permits a fourth endpoint.
    0x20 | 0x80 | (idleWiFi ? 0x10 : 0)
  }

  init?(_ packet: Data) {
    var bytes = packet[...]
    guard bytes.popFirst() == 1, bytes.popFirst() == 2, let flags = bytes.popFirst() else { return nil }
    self.flags = flags
    func field(_ size: Int) -> Data? {
      guard let n = bytes.popFirst(), n == 1 || n == size,
        bytes.count >= Int(n), bytes.first == 1 else { return nil }
      defer { bytes = bytes.dropFirst(Int(n)) }
      return Data(bytes.prefix(Int(n)))
    }
    guard let usb = field(39), let v4 = field(39), let v6 = field(51),
      let peer = flags & 4 != 0 ? field(51) : Data([1]),
      bytes.isEmpty, usb.count == 1 || Array(usb[1...4]) == [127,0,0,1] else { return nil }
    self.usb = usb
    ipv4 = v4
    ipv6 = v6
    self.peer = peer
  }
}

final class Transport: NSObject, IOBluetoothRFCOMMChannelDelegate {
  let device: IOBluetoothDevice
  var channel: IOBluetoothRFCOMMChannel?
  var fast: Fast?
  var input = Data()
  var queue = [(NSData, () -> Void)]()
  var offset = 0
  var bluetoothWindow = 1
  private var inFlight = 0
  enum Stage { case opening, query, dial, negotiate, online, closed }
  var stage = Stage.opening
  var onState: ((String) -> Void)?
  var onReady: ((TransferMode) -> Void)?
  var onFrame: ((UInt8, Data) -> Void)?
  var onEnd: ((String) -> Void)?
  var usb = false
  var requestDelta = false
  var requestRoutes = false
  var idleWiFi = false
  private(set) var largeEnabled = false
  private(set) var directEnabled = false
  private(set) var extended = false
  private(set) var panelSupported = false
  func updateCapabilities(_ routes: Routes) {
    directEnabled = routes.flags & 2 != 0
    panelSupported = routes.extended && routes.flags & 8 != 0
  }
  private(set) var peerActive = false
  private var candidates = [UInt8: Fast]()
  private var attempt = 0
  private var gotOffer = false
  private(set) var deltaEnabled = false
  var localPort: UInt16?
  let allowFast: Bool
  private let serviceUUID: UUID
  init(_ dev: IOBluetoothDevice, fast: Bool, serviceUUID: UUID = uuid) {
    device = dev
    allowFast = fast
    self.serviceUUID = serviceUUID
  }
  func start() {
    onState?("正在连接")
    guard device.isPaired() else { return end("请重新配对") }
    if device.isConnected() {
      query()
    } else if device.openConnection(self) != 0 {
      return end("等待手机上线")
    }
    later(15) { [weak self] in
      guard let self, self.stage != .negotiate, self.stage != .online else { return }
      self.end("未连上，请检查手机端")
    }
  }
  @objc func connectionComplete(_ device: IOBluetoothDevice, status: IOReturn) {
    guard stage == .opening else { return }
    if status == 0 { query() } else { end("等待手机上线") }
  }
  var serviceID: IOBluetoothSDPUUID {
    var u = serviceUUID.uuid
    return IOBluetoothSDPUUID(data: withUnsafeBytes(of: &u) { Data($0) })
  }
  private var targeted = false
  func query() {
    stage = .query
    onState?("正在查找手机服务")
    // On some Macs the UUID-filtered query misses its callback. Try a
    // general query first and use the filtered query for missing records.
    let result = targeted
      ? device.performSDPQuery(self, uuids: [serviceID]) : device.performSDPQuery(self)
    if result != 0 {
      if targeted { return end("蓝牙服务不可用") }
      targeted = true
      return query()
    }
    let attempt = targeted
    later(5) { [weak self] in
      if let self, self.stage == .query && self.targeted == attempt { self.dial() }
    }
  }
  @objc func sdpQueryComplete(_ device: IOBluetoothDevice, status: IOReturn) {
    if stage == .query { dial() }
  }
  func dial() {
    var id: BluetoothRFCOMMChannelID = 0
    guard let r = device.getServiceRecord(for: serviceID), r.getRFCOMMChannelID(&id) == 0, id > 0
    else {
      if targeted { return end("请在手机开启接收") }
      targeted = true
      return query()
    }
    stage = .dial
    onState?("正在建立蓝牙连接")
    if device.openRFCOMMChannelAsync(&channel, withChannelID: id, delegate: self) != 0 {
      end("蓝牙连接失败")
    }
  }
  func rfcommChannelOpenComplete(_ ch: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
    guard stage == .dial else { return }
    if error != 0 { return end("蓝牙连接失败") }
    stage = .negotiate
    // SDP can consume ten seconds by itself. Give the route probes a
    // separate budget below the phone's 18 s negotiation timeout.
    later(15) { [weak self] in
      guard let self, self.stage == .negotiate else { return }
      radioLog("hello.timeout")
      self.end("协商连接超时")
    }
    let mode: UInt8 = usb ? 2 : (allowFast ? 1 : 0)
    var capabilities: UInt8 = requestDelta ? 0x40 : 0
    if requestRoutes { capabilities |= Routes.request(idleWiFi: idleWiFi) }
    bluetooth(0, Data([1, mode | capabilities]), {})
  }
  func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) { end("蓝牙已断开") }
  func rfcommChannelData(
    _ ch: IOBluetoothRFCOMMChannel!, data ptr: UnsafeMutableRawPointer!, length n: Int
  ) {
    input.append(ptr.assumingMemoryBound(to: UInt8.self), count: n)
    while input.count >= 5 {
      let len = input.dropFirst().prefix(4).reduce(0) { $0 * 256 + Int($1) }
      guard len <= limit else { return end("消息长度异常") }
      if input.count < len + 5 { return }
      let type = input.first!
      let b = Data(input.dropFirst(5).prefix(len))
      input.removeFirst(5 + len)
      if stage == .negotiate && type == 0 && !gotOffer {
        gotOffer = true
        negotiate(b)
      } else if stage == .online && fast == nil {
        onFrame?(type, b)
      } else {
        return end("协议不兼容")
      }
    }
  }
  func negotiate(_ message: Data) {
    if requestRoutes && message.starts(with: [1, 2]) {
      guard let routes = Routes(message) else { return end("无效的连接参数") }
      deltaEnabled = requestDelta && routes.flags & 1 != 0
      largeEnabled = deltaEnabled
      extended = routes.extended
      updateCapabilities(routes)
      radioLog(routes.peer.count == 51 ? "hello.peer.offered" : "hello.peer.absent")
      if usb && routes.usb.count == 39 {
        connectUSB(routes.usb) { [weak self] link in
          guard let self else { return }
          if let link { self.select(link, route: 1) } else { self.connectWireless(routes) }
        }
      } else { connectWireless(routes) }
      return
    }
    // v0.1 and the previous single-endpoint handshake.
    var offer = message
    if requestDelta && (offer.count == 2 || offer.count == 40) && offer.last == 1 {
      deltaEnabled = true
      offer.removeLast()
    }
    guard offer.first == 1, offer.count == 1 || offer.count == 39 else { return end("请更新两端版本") }
    if usb && offer.count == 39 && Array(offer[1...4]) == [127, 0, 0, 1] {
      connectUSB(offer) { [weak self] link in self?.select(link, route: 1) }
    } else if allowFast, let link = Fast(offer) {
      usb = false
      race([1: link], timeout: 2.5) { [weak self] _, winner in self?.select(winner, route: 1) }
    } else { select(nil, route: 0) }
  }

  private func connectUSB(_ offer: Data, completion: @escaping (Fast?) -> Void) {
    let port = Int(offer[5]) * 256 + Int(offer[6])
    guard port > 0 else { completion(nil); return }
    DispatchQueue.global().async { [weak self] in
      let local = USB.adb(["-d", "forward", "tcp:0", "tcp:\(port)"]).flatMap(UInt16.init)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.stage == .negotiate else {
          if let local { USB.remove(local) }
          return
        }
        guard let local else { completion(nil); return }
        self.localPort = local
        guard let link = Fast(offer, localPort: local) else {
          self.clearPort()
          completion(nil)
          return
        }
        self.race([1: link], timeout: 2) { [weak self] _, winner in
          if winner == nil { self?.clearPort() }
          completion(winner)
        }
      }
    }
  }

  private func connectWireless(_ routes: Routes) {
    usb = false
    guard allowFast else { select(nil, route: 0); return }
    wireless(routes) { [weak self] route, winner in self?.select(winner, route: route) }
  }

  func wireless(_ routes: Routes, completion: @escaping (UInt8, Fast?) -> Void) {
    guard stage == .negotiate || stage == .online, fast == nil, candidates.isEmpty
      else { completion(0, nil); return }
    var available = [UInt8: Fast]()
    available[2] = Fast(routes.ipv4)
    if routes.ipv6.count == 51, let name = CWWiFiClient.shared().interface()?.interfaceName {
      available[3] = Fast(routes.ipv6, linkLocalInterface: name)
    }
    race(available, timeout: 1.8) { [weak self] route, winner in
      guard let self else { winner?.close(); return }
      if let winner {
        radioLog(route == 2 ? "wireless.ipv4.ready" : "wireless.ipv6.ready")
        completion(route, winner)
        return
      }
      guard routes.peer.count == 51,
        let peer = Fast(routes.peer, linkLocalInterface: "awdl0", peerToPeer: true) else {
        radioLog(routes.peer.count == 51 ? "wireless.peer.unavailable" : "wireless.peer.absent")
        completion(0, nil)
        return
      }
      // Samsung publishes the link-local address before discovery has settled.
      // Start the one-shot authenticated socket only after that window.
      let generation = self.attempt
      later(2) { [weak self] in
        guard let self, self.stage != .closed, self.attempt == generation else {
          peer.close()
          return
        }
        radioLog("wireless.peer.probe")
        self.race([4: peer], timeout: 4) { route, winner in
          radioLog(winner == nil ? "wireless.peer.failed" : "wireless.peer.ready")
          completion(route, winner)
        }
      }
    }
  }

  // All callbacks run on the main queue. A timeout from an earlier phase
  // cannot close a later race, even when it reuses the same route number.
  func race(_ links: [UInt8: Fast], timeout: Double, completion: @escaping (UInt8, Fast?) -> Void) {
    guard !links.isEmpty else { completion(0, nil); return }
    attempt += 1
    let generation = attempt
    candidates = links
    func finish(_ id: UInt8) {
      guard self.attempt == generation, self.stage != .closed else { return }
      self.attempt += 1
      let winner = self.candidates.removeValue(forKey: id)
      winner?.onFrame = nil
      winner?.failed = nil
      for link in self.candidates.values { link.close() }
      self.candidates.removeAll()
      completion(id, winner)
    }
    for (id, link) in links {
      link.failed = { [weak link] in
        guard self.attempt == generation, let link, self.candidates[id] === link else { return }
        self.candidates.removeValue(forKey: id)?.close()
        if self.candidates.isEmpty { finish(0) }
      }
      link.onFrame = { [weak link] type, bytes in
        if type == 0 && bytes == Data([1]) { finish(id) } else { link?.failed?() }
      }
      link.start()
    }
    later(timeout) { finish(0) }
  }

  func use(_ link: Fast, peer: Bool = false) {
    fast = link
    peerActive = peer
    link.onFrame = onFrame
    link.failed = { [weak self] in self?.end("加速连接中断") }
  }

  private func select(_ winner: Fast?, route: UInt8) {
    guard stage == .negotiate else { winner?.close(); return }
    if let winner { use(winner, peer: route == 4) } else { clearPort() }
    stage = .online
    let mode: TransferMode = winner == nil ? .bluetooth : (usb ? .usb : .wireless)
    switch mode {
    case .bluetooth: radioLog("hello.selected.bluetooth")
    case .usb: radioLog("hello.selected.usb")
    case .wireless: radioLog(peerActive ? "hello.selected.peer" : "hello.selected.lan")
    }
    bluetooth(0, Data([1, winner == nil ? 0 : route])) { [weak self] in
      guard let self, self.stage == .online else { return }
      self.onReady?(mode)
    }
  }
  func send(_ type: UInt8, _ b: Data, _ done: @escaping () -> Void = {}) {
    guard stage == .online else { return }
    if let f = fast { f.send(type, b, done) } else { bluetooth(type, b, done) }
  }
  func bluetooth(_ type: UInt8, _ b: Data, _ done: @escaping () -> Void) {
    let frame = Data([type]) + UInt32(b.count).bytes + b
    queue.append((frame as NSData, done))
    if queue.count == 1 { pump() }
  }
  func pump() {
    guard let ch = channel, let (data, _) = queue.first, stage != .closed else { return }
    while inFlight < bluetoothWindow && offset < data.length {
      let n = min(Int(ch.getMTU()), data.length - offset)
      let p = UnsafeMutableRawPointer(mutating: data.bytes.advanced(by: offset))
      if n == 0 || ch.writeAsync(p, length: UInt16(n), refcon: nil) != 0 {
        if inFlight == 0 { end("蓝牙写入失败") }
        return
      }
      offset += n
      inFlight += 1
    }
  }
  func rfcommChannelWriteComplete(
    _ ch: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn
  ) {
    guard stage != .closed, let (d, cb) = queue.first else { return }
    if error != 0 { return end("蓝牙写入失败") }
    guard inFlight > 0 else { return }
    inFlight -= 1
    if offset == d.length && inFlight == 0 {
      queue.removeFirst()
      offset = 0
      if !queue.isEmpty { pump() }
      cb()
    } else {
      pump()
    }
  }
  func clearPort() {
    if let p = localPort {
      USB.remove(p)
      localPort = nil
    }
  }
  func end(_ why: String) {
    guard stage != .closed else { return }
    stage = .closed
    attempt += 1
    for link in candidates.values { link.close() }
    candidates.removeAll()
    fast?.close()
    peerActive = false
    clearPort()
    channel?.setDelegate(nil)
    channel?.close()
    onEnd?(why)
  }
}
