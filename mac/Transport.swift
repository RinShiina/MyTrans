import CryptoKit
import Foundation
import IOBluetooth
import Network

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
      if let self, self.stage != .online { self.end("未连上，请检查手机端") }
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
    let mode: UInt8 = usb ? 2 : (allowFast ? 1 : 0)
    bluetooth(0, Data([1, mode | (requestDelta ? 0x40 : 0)]), {})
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
      if stage == .negotiate && type == 0 {
        negotiate(b)
      } else if stage == .online && fast == nil {
        onFrame?(type, b)
      } else {
        return end("协议不兼容")
      }
    }
  }
  func negotiate(_ message: Data) {
    var offer = message
    if requestDelta && (offer.count == 2 || offer.count == 40) && offer.last == 1 {
      deltaEnabled = true
      offer.removeLast()
    }
    guard offer.first == 1 else { return end("请更新两端版本") }
    if usb && offer.count == 39 && Array(offer[1...4]) == [127, 0, 0, 1] {
      let port = Int(offer[5]) * 256 + Int(offer[6])
      DispatchQueue.global().async { [weak self] in
        let local = USB.adb(["-d", "forward", "tcp:0", "tcp:\(port)"]).flatMap(UInt16.init)
        DispatchQueue.main.async { [weak self] in
          guard let self, self.stage == .negotiate else {
            if let local { USB.remove(local) }
            return
          }
          self.localPort = local
          self.connect(offer)
        }
      }
    } else {
      connect(offer)
    }
  }
  func connect(_ offer: Data) {
    guard allowFast || usb, let f = Fast(offer, localPort: localPort) else { return select(false) }
    fast = f
    f.onFrame = { [weak self] type, b in
      if type == 0 && b == Data([1]) { self?.select(true) } else { self?.select(false) }
    }
    f.failed = { [weak self] in self?.select(false) }
    f.start()
    later(2.5) { [weak self] in if self?.stage == .negotiate { self?.select(false) } }
  }
  func select(_ useFast: Bool) {
    guard stage == .negotiate else { return }
    if !useFast {
      fast?.close()
      fast = nil
      clearPort()
    }
    fast?.onFrame = onFrame
    fast?.failed = { [weak self] in self?.end("加速连接中断") }
    stage = .online
    bluetooth(0, Data([1, useFast ? 1 : 0])) { [weak self] in
      guard let self else { return }
      self.onReady?(useFast ? (self.usb ? .usb : .wireless) : .bluetooth)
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
    fast?.close()
    clearPort()
    channel?.setDelegate(nil)
    channel?.close()
    onEnd?(why)
  }
}
