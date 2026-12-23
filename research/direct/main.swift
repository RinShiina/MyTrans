import AppKit
import CoreWLAN
import CryptoKit
import IOBluetooth
import SystemConfiguration

// Standalone probe. The production app never associates with a different network.
let args = CommandLine.arguments
func normalize(_ id: String) -> String { id.lowercased().filter(\.isHexDigit) }
if args.contains("--identity") {
  guard let addr = IOBluetoothHostController.default()?.addressAsString(),
    normalize(addr).count == 12 else { exit(1) }
  print(SHA256.hash(data: Data(normalize(addr).utf8)).map { String(format: "%02x", $0) }.joined())
  exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let join = args.contains("--join")
let peerMode = args.contains("--peer")
let lan6 = args.contains("--lan6") || peerMode
let auto = args.contains("--auto")
let safe = args.contains("--safe") || auto
let existing = args.contains("--lan") || lan6 || safe
let window = Int(ProcessInfo.processInfo.environment["WINDOW"] ?? "4") ?? 4
guard (1...16).contains(window) else { exit(2) }
@Sendable func radio(_ ch: CWChannel?) -> String {
  guard let ch else { return "unknown channel" }
  let width = [1:20, 2:40, 3:80, 4:160][ch.channelWidth.rawValue] ?? 0
  return "channel=\(ch.channelNumber) width=\(width)MHz"
}
@Sendable func now() -> Double { ProcessInfo.processInfo.systemUptime }
let started = now()
@Sendable func log(_ message: String) {
  print(String(format: "%.2fs ", now() - started) + message)
  fflush(stdout)
}
guard let target = readLine(), normalize(target).count == 12,
  let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
  let phone = devices.first(where: { normalize($0.addressString ?? "") == normalize(target) }),
  let wifi = CWWiFiClient.shared().interface(), wifi.powerOn()
else { log("Pair first and enable Wi-Fi"); exit(2) }

struct Credentials: Decodable {
  let ssid: String
  let pass: String
  let offer: Data
  let freq: Int
}
let events = ProcessInfo.processInfo.environment["MONITOR_LINK"] == "1"
  ? wifi.interfaceName.map(LinkEvents.init) : nil
events?.start()
let labID = UUID(uuidString: "60737216-ab7c-4375-9da8-39a087078149")!
let bt = Transport(phone, fast: false, serviceUUID: labID)
let incoming = ProcessInfo.processInfo.environment["BT_INIT"] == "phone" ? Incoming(bt) : nil
var reverse: Reverse?
var fast: Fast?
var linkLocal: Fast?
var direct = DirectState()
var peerLink: Fast?
var selected = false
var fallback = false
var fallbackSample = Data()
var done = false
var temporaryNetwork: String?

// Only forget the exact random name that was absent before this run.
func forgetTemporaryNetwork() -> Bool {
  guard let name = temporaryNetwork, let device = wifi.interfaceName else { return true }
  let tool = Process()
  tool.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
  tool.arguments = ["-removepreferredwirelessnetwork", device, name]
  tool.standardOutput = FileHandle.nullDevice
  tool.standardError = FileHandle.nullDevice
  do { try tool.run() } catch { return false }
  tool.waitUntilExit()
  return !isPreferred(name, device)
}

@Sendable func isPreferred(_ name: String, _ device: String) -> Bool {
  let tool = Process(), pipe = Pipe()
  tool.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
  tool.arguments = ["-listpreferredwirelessnetworks", device]
  tool.standardOutput = pipe
  tool.standardError = FileHandle.nullDevice
  do { try tool.run() } catch { return true }
  let output = pipe.fileHandleForReading.readDataToEndOfFile()
  tool.waitUntilExit()
  let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
  return tool.terminationStatus != 0 || lines.contains { $0.trimmingCharacters(in: .whitespaces) == name }
}

func stop(_ message: String, ok: Bool = false) {
  guard !done else { return }
  done = true
  log(message)
  reverse?.close()
  fast?.close()
  linkLocal?.close()
  peerLink?.close()
  let quit = { () -> Void in
    bt.onEnd = nil
    bt.end("")
    incoming?.close()
    let clean = forgetTemporaryNetwork()
    if temporaryNetwork != nil { log("Temporary network removed: \(clean)") }
    exit(ok && clean ? 0 : 1)
  }
  if bt.stage == .online { bt.send(11, Data()) { later(0.35, quit) } }
  later(1, quit)
}

// The Wi-Fi interface must have a route on the new subnet before connecting.
@Sendable func hasLease(_ offer: Data) -> Bool {
  var list: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&list) == 0 else { return false }
  defer { freeifaddrs(list) }
  let remote = offer[1...4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
  var ptr = list
  while let item = ptr?.pointee {
    ptr = item.ifa_next
    guard String(cString: item.ifa_name) == wifi.interfaceName,
      let address = item.ifa_addr, address.pointee.sa_family == AF_INET,
      let mask = item.ifa_netmask else { continue }
    func ip(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
      p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
      }
    }
    if ip(mask) != 0 && ip(address) != remote && (ip(address) ^ remote) & ip(mask) == 0 {
      return true
    }
  }
  return false
}

// One association, paired forward/reverse orders. Only the window used by
// the Mac sender changes. Both directions use the specified frame length.
let tune = ProcessInfo.processInfo.environment["TUNE"] == "1"
let tests = tune
  ? [(256, 4), (64, 8), (256, 8), (64, 4), (64, 4), (256, 8), (64, 8), (256, 4)]
  : [(256, window)]
let mib = tune ? 8 : 32
let large = 1 << 18
var block = Data(count: large)
guard block.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, large, $0.baseAddress!) }) == 0
else { exit(2) }
let small = Data(block.prefix(65536))
func checksum(_ payload: Data) -> Data {
  var expected = SHA256()
  for _ in 0..<((mib << 20) / payload.count) { expected.update(data: payload) }
  return Data(expected.finalize())
}
let largeDigest = checksum(block)
let smallDigest = tune ? checksum(small) : Data()

// A privacy-masked SSID can be nil on a live network. Only consider the
// adapter idle if both the Wi-Fi radio and the system link report it idle.
func directEligibility() -> String {
  guard let name = wifi.interfaceName else { return "unknown" }
  let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState,
    name as CFString, kSCEntNetLink)
  let state = SCDynamicStoreCopyValue(nil, key) as? [String: Any]
  return DirectState.eligibility(power: wifi.powerOn(), inUse: wifi.interfaceMode() != .none,
    hasChannel: wifi.wlanChannel() != nil, active: state?[kSCPropNetLinkActive as String] as? Bool)
}

func keepNetwork() {
  guard !done && !selected && !fallback else { return }
  fallback = true
  for (name, candidate) in [("IPv4", fast), ("IPv6", linkLocal), ("peer", peerLink)] {
    if let path = candidate?.conn.currentPath {
      log("\(name) before fallback: " + (path.status == .unsatisfied
        ? "unsatisfied (\(path.unsatisfiedReason))" : "\(path.status)"))
    }
  }
  fast?.close()
  linkLocal?.close()
  peerLink?.close()
  if auto { log("Direct preflight (observation only): " + directEligibility()) }
  log("Existing network unreachable, keeping Wi-Fi and using Bluetooth")
  fallbackSample = block.prefix(32768)
  bt.send(17, fallbackSample)
  later(4) { if !done { stop("No Bluetooth receipt") } }
}

enum Candidate: UInt8 { case primary = 0, local = 1, peer = 2 }

func transfer(_ link: Fast, via route: Candidate = .primary) {
  var since = now(), received = 0, sent = 0, hash = SHA256()
  enum Phase { case hello, upload, download, finishing }
  var phase = Phase.hello
  var test = 0
  var payload: Data { tests[test].0 == 256 ? block : small }
  var count: Int { (mib << 20) / payload.count }
  var digest: Data { tests[test].0 == 256 ? largeDigest : smallDigest }
  func sendNext() {
    guard !done && phase == .upload && sent < count else { return }
    sent += 1
    link.send(3, payload, sendNext)
  }
  func startRound() {
    let round = test, (kib, depth) = tests[test]
    log("Round \(round + 1): \(mib) MiB, \(kib) KiB, window \(depth)")
    phase = .upload
    later(5) { if test == round && phase == .upload { stop("Upload timed out") } }
    sent = 0
    received = 0
    hash = SHA256()
    since = now()
    for _ in 0..<depth { sendNext() }
  }
  func speed(_ name: String) {
    log(String(format: "%@ SHA256 OK %.2f MiB/s", name, Double(mib) / (now() - since)))
  }
  // Limit slow associations and stalled data phases independently.
  if route == .primary && !safe {
    later(2.5) { if !selected { stop("Handshake timed out") } }
  }
  link.failed = {
    guard !done else { return }
    log("Channel failed before selection: \(!selected), route: \(route)")
    if phase != .hello || (!safe && route == .primary && linkLocal == nil) { stop("Wi-Fi channel closed") }
  }
  link.onFrame = { type, bytes in
    switch (phase, type) {
    case (.hello, 0) where bytes == Data([1]):
      guard !selected && !fallback && !done else { link.close(); return }
      selected = true
      for other in [fast, linkLocal, peerLink] where other !== link { other?.close() }
      bt.send(15, Data([route.rawValue, tune ? 1 : 0]))
      let ip = route == .peer || peerMode ? "peer IPv6" : (route == .local || lan6 ? "IPv6" : "IPv4")
      log("Encrypted TCP ready via " + ip + ", " + radio(wifi.wlanChannel()))
      startRound()
    case (.upload, 5) where sent == count && bytes == digest:
      speed("Mac -> phone")
      since = now()
      phase = .download
      let round = test
      later(5) { if test == round && phase == .download { stop("Download timed out") } }
    case (.download, 3) where received < count && bytes.count == payload.count:
      hash.update(data: bytes)
      received += 1
    case (.download, 4) where received == count && bytes == Data(hash.finalize()):
      speed("phone -> Mac")
      phase = .finishing
      link.send(5, Data()) {
        if test + 1 < tests.count {
          test += 1
          startRound()
        } else {
          later(0.15) { stop("Both directions verified", ok: true) }
        }
      }
    default: stop("Unexpected frame or digest mismatch")
    }
  }
  link.start()
}

// The scoped address and the association callback may arrive in either order.
// Both events reach the main queue, and only the second one starts the socket.
func tryScoped() {
  guard join && !done && !selected, let peer = linkLocal, direct.beginIPv6() else { return }
  log("Trying scoped IPv6 before DHCP")
  transfer(peer, via: .local)
}

// Use the exact generated name if CoreWLAN masks the scan result for this client.
// networksetup supports "-" for reading a password from stdin. Never log its output.
@Sendable func associateByName(_ group: Credentials) throws -> Bool {
  guard let device = wifi.interfaceName else { throw Fault.protocolError }
  let tool = Process()
  let input = Pipe()
  tool.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
  tool.arguments = ["-setairportnetwork", device, group.ssid, "-"]
  tool.standardInput = input
  let result = Pipe()
  tool.standardOutput = result
  tool.standardError = result
  try tool.run()
  try input.fileHandleForWriting.write(contentsOf: Data((group.pass + "\n").utf8))
  try input.fileHandleForWriting.close()
  // Some releases return zero even when the freshly created SSID is not
  // visible yet. Suppress diagnostics because they can contain network names.
  let response = result.fileHandleForReading.readDataToEndOfFile()
  tool.waitUntilExit()
  let output = String(decoding: response, as: UTF8.self)
  return tool.terminationStatus == 0 && !["could not", "not found", "failed", "error"].contains {
    output.localizedCaseInsensitiveContains($0)
  }
}

// A BSD interface name alone does not establish that it can act as a station.
// Probe only the fresh group. The regular Wi-Fi scan serves as a control.
@Sendable func checkInterfaces(_ group: Credentials) {
  let client = CWWiFiClient.shared()
  let listed = client.interfaceNames() ?? []
  log("CoreWLAN interfaces: " + listed.joined(separator: ", "))
  let names = Set(listed + ["ap1", "awdl0", "llw0", "nan0"])
  for name in names.sorted() where name != wifi.interfaceName && if_nametoindex(name) != 0 {
    guard let other = client.interface(withName: name), other.interfaceName == name else {
      log("\(name): no matching CoreWLAN interface"); continue
    }
    let channels = other.supportedWLANChannels()?.count ?? 0
    do {
      let target = Data(group.ssid.utf8)
      let results = try other.scanForNetworks(withSSID: target)
      log("\(name): channels=\(channels), results=\(results.count), exact=\(results.filter { $0.ssidData == target }.count)")
    } catch {
      log("\(name): channels=\(channels), scan error=\((error as NSError).code)")
    }
  }
}

func scan(_ group: Credentials) {
  do {
    let t = now()
    var match: CWNetwork?
    let preflight = ProcessInfo.processInfo.environment["PREFLIGHT"] != "0"
    for _ in 0..<(join ? (preflight ? 1 : 0) : 3) {
      let networks = try wifi.scanForNetworks(withSSID: Data(group.ssid.utf8))
      if join {
        // Cache warm-up only. Never use a redacted scan result for association.
        log(String(format: "Directed scan in %.2fs, results %d", now() - t, networks.count))
        break
      }
      let exact = networks.filter { $0.ssidData == Data(group.ssid.utf8) }
      if exact.count == 1 { match = exact.first; break }
      // On some Macs CoreWLAN conceals SSID bytes even on directed scans.
      // Only consider one result on the negotiated channel after a negative control.
      if networks.count == 1, let n = networks.first, n.ssidData == nil,
        let ch = n.wlanChannel?.channelNumber,
        (group.freq == 5000 + ch * 5 || group.freq == 2407 + ch * 5)
      {
        let absent = "DIRECT-zz-" + UUID().uuidString.prefix(16)
        if try wifi.scanForNetworks(withSSID: Data(absent.utf8)).isEmpty {
          log("Unique directed result, matching channel and negative control")
          match = n
          break
        }
      }
      log("Scan returned \(networks.count), exact matches \(exact.count)")
      Thread.sleep(forTimeInterval: 0.35)
    }
    if let network = match {
      log(String(format: "Found group in %.2fs, RSSI %d dBm ", now() - t, network.rssiValue)
        + radio(network.wlanChannel))
    }
    if args.contains("--interfaces") { checkInterfaces(group) }
    if !join {
      let found = match != nil
      DispatchQueue.main.async { stop(found ? "Scan only, no association" : "Group not found", ok: found) }
      return
    }
    guard now() - started < 10 else {
      DispatchQueue.main.async { stop("Insufficient time to associate") }
      return
    }
    guard let device = wifi.interfaceName, !isPreferred(group.ssid, device) else {
      DispatchQueue.main.async { stop("Cannot establish fresh network name") }
      return
    }
    let allowed = DispatchQueue.main.sync { () -> Bool in
      guard !done else { return false }
      temporaryNetwork = group.ssid
      return true
    }
    guard allowed else { return }
    let joinStart = now()
    // Use only the fresh group name and secret received over paired Bluetooth.
    // The scan warms the cache. Never join the first anonymous scan result.
    if try !associateByName(group) {
      log("First join failed, retrying the same ephemeral group once")
      Thread.sleep(forTimeInterval: 0.25)
      guard DispatchQueue.main.sync(execute: { !done }), now() - joinStart < 5,
        try associateByName(group) else {
        DispatchQueue.main.async { stop("Could not associate with temporary group") }
        return
      }
    }
    log(String(format: "Join request returned in %.2fs", now() - joinStart))
    log("Wi-Fi after join: " + radio(wifi.wlanChannel()))
    DispatchQueue.main.async {
      direct.associated = true
      tryScoped()
    }
    let deadline = now() + 5
    while now() < deadline && !hasLease(group.offer) { Thread.sleep(forTimeInterval: 0.1) }
    let ready = hasLease(group.offer)
    DispatchQueue.main.async {
      guard !selected && !done else { return }
      guard ready, let link = fast else { stop("No IPv4 lease"); return }
      log("Group IPv4 ready")
      transfer(link)
    }
  } catch {
    let e = error as NSError
    DispatchQueue.main.async { stop("CoreWLAN \(e.domain) \(e.code)") }
  }
}
bt.onState = log
bt.onReady = { _ in
  log("Paired RFCOMM ready")
  if args.contains("--reverse") {
    guard let name = wifi.interfaceName, let server = Reverse(interface: name) else {
      stop("No private Wi-Fi listener"); return
    }
    reverse = server
    server.start(offer: { offer in
      log("Listening on existing Wi-Fi")
      bt.send(18, offer)
    }, accepted: { link in
      fast = link
      log("Phone connected, verifying HELLO")
      transfer(link)
    }, failed: { stop("Reverse listener failed or expired") })
  } else if auto {
    // Test fixture only: allow an external system session to become available
    // after RFCOMM is established. Default negotiation has no artificial wait.
    guard let delay = Double(ProcessInfo.processInfo.environment["AUTO_DELAY"] ?? "0"),
      (0...8).contains(delay) else { stop("Invalid fixture delay"); return }
    later(delay) { if !done { bt.send(21, Data()) } }
  } else if peerMode {
    bt.send(19, Data())
  } else if existing {
    bt.send(safe ? 16 : (lan6 ? 14 : 13), Data())
  } else {
    if join { log("Direct preflight (explicit join): " + directEligibility()) }
    // Non-DFS 5 GHz primary channels where this Mac supports 80 MHz.
    let wide = (wifi.supportedWLANChannels() ?? []).filter {
      $0.channelBand.rawValue == 2 && $0.channelWidth.rawValue >= 3
    }.map { $0.channelNumber }
    let preferred = [149, 36, 153, 40, 157, 44, 161, 48].filter { wide.contains($0) }
    bt.send(12, Data(preferred.map { UInt8($0) }))
  }
}
bt.onEnd = { why in stop("Bluetooth closed: " + why) }
bt.onFrame = { type, data in
  if peerMode && type == 20 && data.isEmpty {
    log("Peer observation ready")
    return
  }
  if safe {
    if type == 17 && fallback && data == Data(SHA256.hash(data: fallbackSample)) {
      stop("32 KiB Bluetooth SHA256 OK with no Wi-Fi change", ok: true)
    } else if auto && type == 21 && fast == nil && linkLocal == nil && peerLink == nil && !fallback {
      guard let offers = Offers(data) else { stop("Invalid automatic route offers"); return }
      fast = Fast(offers.ipv4)
      linkLocal = Fast(offers.ipv6, linkLocalInterface: wifi.interfaceName)
      peerLink = Fast(offers.peer, linkLocalInterface:
        ProcessInfo.processInfo.environment["MAC_IF"] ?? "awdl0", peerToPeer: true)
      log("Available: IPv4=\(fast != nil), IPv6=\(linkLocal != nil), peer=\(peerLink != nil)")
      if let fast { transfer(fast) }
      if let linkLocal { transfer(linkLocal, via: .local) }
      if let peerLink { transfer(peerLink, via: .peer) }
      if fast == nil && linkLocal == nil && peerLink == nil { keepNetwork() }
      else { later(1.2, keepNetwork) }
    } else if !auto && type == 16 && fast == nil && linkLocal == nil && data.count >= 2 {
      let split = 1 + Int(data[0])
      guard split < data.count else { stop("Invalid candidate size"); return }
      fast = Fast(Data(data[1..<split]))
      linkLocal = Fast(Data(data.dropFirst(split)), linkLocalInterface: wifi.interfaceName)
      if let fast { transfer(fast) }
      if let linkLocal { transfer(linkLocal, via: .local) }
      later(1.2, keepNetwork)
    } else { stop("Unexpected control frame") }
    return
  }
  if !existing && type == 14 && fast != nil {
    if !selected && linkLocal == nil && ProcessInfo.processInfo.environment["IPV4_ONLY"] != "1" {
      linkLocal = Fast(data, linkLocalInterface: wifi.interfaceName)
      if linkLocal != nil { log("Scoped IPv6 available") }
      tryScoped()
    }
    return
  }
  if existing, type == (lan6 ? 14 : 13), fast == nil {
    let name = peerMode ? ProcessInfo.processInfo.environment["MAC_IF"] ?? "awdl0" : wifi.interfaceName
    guard let link = Fast(data, linkLocalInterface: lan6 ? name : nil, peerToPeer: peerMode) else {
      stop("No usable address for the requested interface"); return
    }
    fast = link
    if peerMode {
      let delay = Double(ProcessInfo.processInfo.environment["PEER_DELAY"] ?? "2")
      guard let delay, (0...10).contains(delay) else { stop("Invalid peer delay"); return }
      log("Peer listener ready, allowing \(delay)s for discovery")
      later(delay) { if !done { transfer(link) } }
    } else {
      log("Testing existing Wi-Fi without association")
      transfer(link)
    }
    return
  }
  guard !existing, type == 10, fast == nil, let g = try? JSONDecoder().decode(Credentials.self, from: data),
    g.ssid.range(of: "^DIRECT-[a-f0-9]{2}-MyTrans-[a-f0-9]{8}$", options: .regularExpression) != nil,
    g.pass.count == 32, g.pass.allSatisfy(\.isHexDigit),
    let link = Fast(g.offer)
  else { stop("Invalid group offer"); return }
  fast = link
  log("Received temporary group via Bluetooth, \(g.freq) MHz")
  DispatchQueue.global(qos: .userInitiated).async { scan(g) }
}
later(28) { stop("Timed out") }
later(0) { if let incoming { incoming.start() } else { bt.start() } }
app.run()
