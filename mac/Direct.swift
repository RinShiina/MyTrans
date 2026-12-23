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
        nil, 0, NI_NUMERICHOST) == 0 { return String(cString: host) }
    }
    return nil
  }

  struct Network {
    let status: String
    let ssid: Data?
    let address: String?
    let router: String?
    private var identifiable: Bool { ssid != nil || address != nil || router != nil }

    func canJoin(allowSwitch: Bool, station: Bool, group: String) -> Bool {
      status == "idle" || (allowSwitch && status == "busy" && station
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
    let address = (ip?[kSCPropNetIPv4Addresses as String] as? [String])?.first
      ?? wifi.interfaceName.flatMap(localAddress)
    let globalKey = SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState,
      kSCEntNetIPv4)
    let global = SCDynamicStoreCopyValue(nil, globalKey) as? [String: Any]
    let primary = global?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    let router = ip?[kSCPropNetIPv4Router as String] as? String
      ?? (primary == wifi.interfaceName ? global?[kSCPropNetIPv4Router as String] as? String : nil)
    let ssid = wifi.ssidData().flatMap { $0.isEmpty ? nil : $0 }
    let status: String
    if !wifi.powerOn() { status = "off" }
    else if active == true || wifi.interfaceMode() != .none || wifi.wlanChannel() != nil
      || ssid != nil || address != nil || router != nil { status = "busy" }
    else { status = active == false ? "idle" : "unknown" }
    return Network(status: status, ssid: ssid, address: address, router: router)
  }

  static func eligibility() -> String {
    guard let wifi = CWWiFiClient.shared().interface(), wifi.interfaceName != nil else { return "unknown" }
    if !wifi.powerOn() { return "off" }
    if wifi.interfaceMode() != .none || wifi.wlanChannel() != nil { return "busy" }
    return state(wifi).status
  }

  // Never put a passphrase in arguments, diagnostics, preferences or the marker.
  private func command(_ args: [String], password: String? = nil) -> String? {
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
    DispatchQueue.global().asyncAfter(deadline: .now() + (password == nil ? 2 : 6)) {
      if task.isRunning { task.terminate() }
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)
  }

  // Listing failure must never be treated as evidence of a fresh name.
  private func preferred(_ g: Group) -> Bool? {
    guard let output = command(["-listpreferredwirelessnetworks", g.device]) else { return nil }
    return g.preferred(in: output)
  }

  private func forget(_ g: Group) -> Bool {
    guard Group.saved() == g, let exists = preferred(g) else { return false }
    if exists {
      _ = command(["-removepreferredwirelessnetwork", g.device, g.name])
      guard preferred(g) == false else { return false }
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

  func join(name: String, password: String, allowSwitch: Bool, completion: @escaping (Bool) -> Void) {
    Self.queue.async {
      let ok = self.associate(name: name, password: password, allowSwitch: allowSwitch)
      DispatchQueue.main.async { completion(ok && !self.cancelled) }
    }
  }

  private func associate(name: String, password: String, allowSwitch: Bool) -> Bool {
    guard !cancelled, Self.owner == nil, let wifi = CWWiFiClient.shared().interface(),
      let device = wifi.interfaceName else { return false }
    let g = Group(device: device, name: name)
    guard g.valid, password.utf8.count == 32,
      password.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
    let initial = Self.state(wifi)
    guard initial.canJoin(allowSwitch: allowSwitch, station: wifi.interfaceMode() == .station,
      group: name) else { return false }

    // Warm the cache, but never associate to an anonymous scan result.
    let scan = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
      _ = try? wifi.scanForNetworks(withSSID: Data(name.utf8))
      scan.signal()
    }
    let deadline = DispatchTime.now() + 5
    while scan.wait(timeout: .now() + 0.05) == .timedOut {
      if cancelled || DispatchTime.now() >= deadline { return false }
    }
    guard !cancelled, preferred(g) == false, initial.matches(Self.state(wifi)) else { return false }
    do { try g.record() } catch { return false }
    original = initial
    group = g
    Self.owner = self
    for attempt in 0...1 {
      if attempt == 1 { Thread.sleep(forTimeInterval: 0.25) }
      guard !cancelled, initial.matches(Self.state(wifi)),
        initial.status == "idle" || wifi.interfaceMode() == .station else { return false }
      pendingChange = true
      guard let reply = command(["-setairportnetwork", device, name, "-"], password: password)
      else { return false }
      pendingChange = false
      // networksetup sometimes exits successfully even when the network was not found.
      if !["could not", "not found", "failed", "error"].contains(where: {
        reply.localizedCaseInsensitiveContains($0)
      }) {
        if let current = wifi.ssidData(), !current.isEmpty { return current == Data(name.utf8) }
        // With redacted SSIDs only the authenticated transport can confirm the peer.
        return true
      }
    }
    return false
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
