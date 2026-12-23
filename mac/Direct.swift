import CoreWLAN
import Foundation
import SystemConfiguration

// One instance per negotiated group. Only join() can change the association.
// The phone must also be told to remove its group when restore() is requested.
final class Direct {
  private static let queue = DispatchQueue(label: "MyTrans.Direct", qos: .userInitiated)
  private static weak var owner: Direct?
  private static let marker = FileManager.default.urls(for: .applicationSupportDirectory,
    in: .userDomainMask)[0].appendingPathComponent("MyTrans/direct-session")
  private let lock = NSLock()
  private var stopped = false
  private var joining: Process?
  private var cancelled: Bool { lock.withLock { stopped } }

  // Worker queue only. The old network's identity stays in memory.
  private var original: Network?
  private var group: Group?
  private var restored: Bool?
  private var pendingChange = false
  // Set only before recording a group or asking macOS to change association.
  private(set) var networkChanged = false

  struct Group: Codable, Equatable {
    let device: String
    let name: String

    var valid: Bool {
      device.range(of: #"\Aen[0-9]{1,5}\z"#, options: .regularExpression) != nil
        && name.range(of: #"\ADIRECT-([0-9a-f]{2})-MyTrans-\1[0-9a-f]{6}\z"#,
          options: .regularExpression) != nil
    }

    // A malformed, redacted or failed listing is not evidence of a fresh name.
    func preferred(in output: String) -> Bool? {
      let lines = output.split(whereSeparator: \.isNewline)
      guard let header = lines.first, header.hasSuffix(" \(device):"),
        !output.contains("** Error"), !output.localizedCaseInsensitiveContains("<redacted>")
      else { return nil }
      return lines.dropFirst().contains { $0.trimmingCharacters(in: .whitespaces) == name }
    }

    static func saved() -> Group? {
      guard let data = try? Data(contentsOf: Direct.marker),
        let g = try? JSONDecoder().decode(Group.self, from: data), g.valid else { return nil }
      return g
    }

    func record() throws {
      try FileManager.default.createDirectory(at: Direct.marker.deletingLastPathComponent(),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try JSONEncoder().encode(self).write(to: Direct.marker, options: .withoutOverwriting)
    }
  }

  private static func localAddress(_ device: String) -> String? {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return nil }
    defer { freeifaddrs(list) }
    var next = list
    while let item = next?.pointee {
      next = item.ifa_next
      guard let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET,
        String(cString: item.ifa_name) == device else { continue }
      var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
        nil, 0, NI_NUMERICHOST) == 0 {
        let address = String(cString: host)
        if Network.usable(address) { return address }
      }
    }
    return nil
  }

  struct Network {
    let status: String
    let ssid: Data?
    let address: String?
    let router: String?
    private var identifiable: Bool { ssid != nil || address != nil || router != nil }

    static func usable(_ address: String) -> Bool {
      !address.isEmpty && address != "0.0.0.0" && !address.hasPrefix("169.254.")
    }

    // CoreWLAN may retain the last scan channel after disassociating.
    // Require positive link-down evidence before treating a radio as free.
    static func classify(power: Bool, mode: CWInterfaceMode, active: Bool?, ssid: Data?,
                         address: String?, router: String?) -> Network {
      let ssid = ssid.flatMap { $0.isEmpty ? nil : $0 }
      let address = address.flatMap { usable($0) ? $0 : nil }
      let router = router.flatMap { $0.isEmpty || $0 == "0.0.0.0" ? nil : $0 }
      let status: String
      if !power { status = "off" }
      else if mode != .none || active == true || ssid != nil || address != nil || router != nil {
        status = "busy"
      } else { status = active == false ? "idle" : "unknown" }
      return Network(status: status, ssid: ssid, address: address, router: router)
    }

    func canJoin(allowSwitch: Bool, station: Bool, group: String) -> Bool {
      (status == "idle" && !station) || (allowSwitch && status == "busy" && station
        && ssid != Data(group.utf8) && identifiable)
    }

    // A masked SSID is common on macOS. Never infer "idle" from a nil SSID.
    func matches(_ now: Network) -> Bool {
      guard status == now.status else { return false }
      if status == "idle" { return true }
      guard status == "busy", identifiable else { return false }
      if let ssid, ssid != now.ssid { return false }
      if let router, router != now.router { return false }
      if let address, address != now.address { return false }
      return true
    }

    // A failed association may leave the interface unassociated. Do not
    // retry over a different network that auto-joined in the meantime.
    func mayRetry(_ now: Network, station: Bool) -> Bool {
      now.status == "idle" ? !station : (station && matches(now))
    }

    // The helper may return before the old address disappears. A visible
    // target SSID or a new matching router can also confirm a late success.
    // The authenticated transport is still required to identify the peer.
    func ready(after old: Network, name: String, station: Bool, accepted: Bool,
               ipv4Only: Bool, gateway: String?) -> Bool {
      guard station, status == "busy" else { return false }
      let changedRouter = router != nil && router == gateway && router != old.router
      if let ssid {
        guard ssid == Data(name.utf8) else { return false }
      } else if !changedRouter {
        guard accepted, !old.matches(self) else { return false }
        if let address, address == old.address { return false }
      }
      if !ipv4Only { return true }
      guard let address, Self.usable(address) else { return false }
      return changedRouter || address != old.address
    }
  }

  private static func state(_ wifi: CWInterface) -> Network {
    func entity(_ type: CFString) -> [String: Any]? {
      guard let device = wifi.interfaceName else { return nil }
      let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState,
        device as CFString, type)
      return SCDynamicStoreCopyValue(nil, key) as? [String: Any]
    }
    let active = entity(kSCEntNetLink)?[kSCPropNetLinkActive as String] as? Bool
    let ip = entity(kSCEntNetIPv4)
    let address = (ip?[kSCPropNetIPv4Addresses as String] as? [String])?.first(where: Network.usable)
      ?? wifi.interfaceName.flatMap(localAddress)
    let globalKey = SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState,
      kSCEntNetIPv4)
    let global = SCDynamicStoreCopyValue(nil, globalKey) as? [String: Any]
    let primary = global?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    let router = ip?[kSCPropNetIPv4Router as String] as? String
      ?? (primary == wifi.interfaceName ? global?[kSCPropNetIPv4Router as String] as? String : nil)
    return Network.classify(power: wifi.powerOn(), mode: wifi.interfaceMode(), active: active,
                            ssid: wifi.ssidData(), address: address, router: router)
  }

  static func eligibility() -> String {
    guard let wifi = CWWiFiClient.shared().interface(), wifi.interfaceName != nil else { return "unknown" }
    return state(wifi).status
  }

  // Never put a passphrase in arguments, diagnostics, preferences or the marker.
  private func command(_ args: [String], password: String? = nil,
                       until deadline: DispatchTime = .distantFuture) -> String? {
    guard DispatchTime.now() < deadline else { return nil }
    let task = Process(), output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
    task.arguments = args
    task.standardOutput = output
    task.standardError = output
    if let password {
      let input = Pipe()
      input.fileHandleForWriting.write(Data((password + "\n").utf8))
      input.fileHandleForWriting.closeFile()
      task.standardInput = input
    }
    do {
      try lock.withLock {
        if password != nil && stopped { throw CancellationError() }
        try task.run()
        if password != nil { joining = task }
      }
    } catch { return nil }
    defer { lock.withLock { if joining === task { joining = nil } } }
    let end = min(deadline, .now() + (password == nil ? 2 : 5.5))
    DispatchQueue.global().asyncAfter(deadline: end) {
      if task.isRunning { task.terminate() }
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationReason == .exit, let reply = String(data: data, encoding: .utf8)
      else { return nil }
    if task.terminationStatus == 0 { return reply }
    return password == nil ? nil : "error " + reply
  }

  // Listing failure must never be treated as evidence of a fresh name.
  private func preferred(_ g: Group, until end: DispatchTime = .distantFuture) -> Bool? {
    for attempt in 0...1 {
      if attempt == 1 {
        guard DispatchTime.now() + 0.2 < end else { return nil }
        Thread.sleep(forTimeInterval: 0.15)
      }
      if let output = command(["-listpreferredwirelessnetworks", g.device], until: end),
         let exists = g.preferred(in: output) { return exists }
    }
    return nil
  }

  private func forget(_ g: Group, until end: DispatchTime = .distantFuture) -> Bool {
    guard Group.saved() == g, let exists = preferred(g, until: end) else { return false }
    if exists {
      guard Group.saved() == g else { return false }
      _ = command(["-removepreferredwirelessnetwork", g.device, g.name], until: end)
      guard preferred(g, until: end) == false else { return false }
    }
    guard Group.saved() == g else { return false }
    do { try FileManager.default.removeItem(at: Self.marker); return true }
    catch { return false }
  }

  static func recover() {
    queue.async {
      guard owner == nil, let g = Group.saved() else { return }
      _ = Direct().forget(g)
    }
  }

  func join(name: String, password: String, allowSwitch: Bool, ipv4Only: Bool = false,
            gateway: String? = nil, completion: @escaping (String?) -> Void) {
    let deadline = DispatchTime.now() + 13
    Self.queue.async {
      let reason = self.associate(name: name, password: password, allowSwitch: allowSwitch,
                                  ipv4Only: ipv4Only, gateway: gateway, until: deadline)
      DispatchQueue.main.async { completion(self.cancelled ? "已取消临时连接" : reason) }
    }
  }

  // Only warm the cache. Do not require an unredacted scan and never
  // associate to an anonymous result. The exact name comes from Bluetooth.
  private func scan(_ wifi: CWInterface, name: String, until end: DispatchTime) {
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
      _ = try? wifi.scanForNetworks(withSSID: Data(name.utf8))
      finished.signal()
    }
    while !cancelled && DispatchTime.now() < end {
      if finished.wait(timeout: .now() + 0.05) == .success { break }
    }
  }

  enum JoinReply: String {
    case accepted = "临时网络还未就绪"
    case denied = "Mac 未获准更改 Wi-Fi"
    case missing = "Mac 找不到手机临时网络"
    case failed = "Mac 未能加入手机临时网络"
    case interrupted = "Mac 加入临时网络超时或中断"

    init(_ output: String?) {
      guard let output else { self = .interrupted; return }
      func has(_ words: [String]) -> Bool {
        words.contains { output.localizedCaseInsensitiveContains($0) }
      }
      if has(["permission denied", "not authorized", "administrator privileges", "无权", "未授权"]) {
        self = .denied
      } else if has(["could not find", "not found", "找不到", "未找到"]) {
        self = .missing
      } else if has(["failed", "could not", "error", "unable to", "失败", "错误", "无法"]) {
        self = .failed
      } else { self = .accepted }
    }
  }

  private func associate(name: String, password: String, allowSwitch: Bool,
                         ipv4Only: Bool, gateway: String?, until end: DispatchTime) -> String? {
    guard !cancelled, Self.owner == nil else { return "上次临时连接尚未结束" }
    guard let wifi = CWWiFiClient.shared().interface(), let device = wifi.interfaceName
      else { return "找不到 Mac 的 Wi-Fi 接口" }
    let g = Group(device: device, name: name)
    guard g.valid, password.utf8.count == 32,
      password.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return "手机临时网络参数无效" }
    // A previous cleanup can fail while the interface is resetting. Retry
    // only the exact name recorded by this app before writing a new marker.
    if let stale = Group.saved() {
      guard stale != g, forget(stale, until: min(end, .now() + 3))
        else { return "上次临时网络未清理，请稍后重试" }
    }
    var initial = Self.state(wifi)
    // SystemConfiguration can lag CoreWLAN for a moment after disconnect.
    let settleLink = min(end, .now() + 0.8)
    while initial.status != "idle" && initial.status != "off" && wifi.interfaceMode() == .none
      && !cancelled && DispatchTime.now() < settleLink {
      Thread.sleep(forTimeInterval: 0.1)
      initial = Self.state(wifi)
    }
    if initial.status == "off" { return "请开启 Mac 的 Wi-Fi" }
    if !allowSwitch && initial.status == "busy" { networkChanged = true }
    guard initial.canJoin(allowSwitch: allowSwitch, station: wifi.interfaceMode() == .station,
      group: name) else { return allowSwitch ? "无法确认 Mac 当前网络" : "Mac 正在使用 Wi-Fi" }

    scan(wifi, name: name, until: min(end, .now() + 3.5))
    guard !cancelled, let known = preferred(g, until: end) else { return "无法读取 Mac 已保存的网络" }
    guard !known else { return "临时网络与已保存网络重名" }
    guard initial.matches(Self.state(wifi)) else {
      networkChanged = true
      return "Mac 的 Wi-Fi 已变化"
    }
    do { try g.record() } catch { return "无法记录临时网络，请检查 Mac 存储" }
    original = initial
    group = g
    Self.owner = self
    var failure = "Mac 加入临时网络超时"
    var accepted = false
    for attempt in 0...1 {
      if attempt == 1 {
        guard !cancelled, DispatchTime.now() + 1 < end else { return failure }
        scan(wifi, name: name, until: min(end, .now() + 1.5))
      }
      guard !cancelled, DispatchTime.now() < end else { return failure }
      let current = Self.state(wifi)
      let station = wifi.interfaceMode() == .station
      if attempt == 0 {
        guard initial.matches(current),
          current.canJoin(allowSwitch: allowSwitch, station: station, group: name)
          else { return "Mac 的 Wi-Fi 已变化" }
      } else {
        if current.ready(after: initial, name: name, station: station, accepted: accepted,
                         ipv4Only: ipv4Only, gateway: gateway) { return nil }
        guard initial.mayRetry(current, station: station) else { return failure }
      }
      let result = JoinReply(command(["-setairportnetwork", device, name, "-"],
                                     password: password, until: end))
      pendingChange = result == .interrupted
      if result == .denied { return result.rawValue }
      accepted = result == .accepted
      failure = result == .accepted && ipv4Only ? "Mac 未取得临时网络地址" : result.rawValue
      let settle = min(end, .now() + (result == .accepted ? (ipv4Only ? 4.0 : 2.0) : 0.7))
      repeat {
        guard !cancelled else { return "已取消临时连接" }
        let state = Self.state(wifi)
        let associated = wifi.interfaceMode() == .station
        if state.ready(after: initial, name: name, station: associated,
                       accepted: accepted, ipv4Only: ipv4Only, gateway: gateway) {
          pendingChange = false
          return nil
        }
        // A slow DHCP lease is not a failed association. Keep the remaining
        // budget for it instead of issuing another join on the new link.
        if DispatchTime.now() >= settle {
          let waitingForIP = ipv4Only && state.ready(after: initial, name: name, station: associated,
            accepted: accepted, ipv4Only: false, gateway: gateway)
          if !waitingForIP && !(attempt == 1 && accepted) { break }
        }
        Thread.sleep(forTimeInterval: 0.1)
      } while DispatchTime.now() < end
    }
    return failure
  }

  func restore(_ completion: @escaping (Bool) -> Void) {
    lock.withLock {
      stopped = true
      if let joining, joining.isRunning { joining.terminate() }
    }
    Self.queue.async {
      let ok = self.restored ?? self.cleanup()
      self.restored = ok
      DispatchQueue.main.async { completion(ok) }
    }
  }

  private func cleanup() -> Bool {
    guard let group, let original else { return true }
    defer { Self.owner = nil }
    // An interrupted helper may already have submitted a request to the Wi-Fi daemon.
    if pendingChange { Thread.sleep(forTimeInterval: 0.7) }
    let clean = forget(group)
    if original.status == "idle" { return clean }
    // Let macOS auto-join a known network. Never force a user off a different one.
    let deadline = DispatchTime.now() + 16
    repeat {
      if let wifi = CWWiFiClient.shared().interface(), wifi.interfaceName == group.device,
        wifi.interfaceMode() == .station, original.matches(Self.state(wifi)) { return clean }
      Thread.sleep(forTimeInterval: 0.25)
    } while DispatchTime.now() < deadline
    return false
  }
}
