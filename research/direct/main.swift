import AppKit
import CoreWLAN
import CryptoKit
import IOBluetooth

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
func now() -> Double { ProcessInfo.processInfo.systemUptime }
let started = now()
func log(_ message: String) {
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
let bt = Transport(phone, fast: false)
var fast: Fast?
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
  fast?.close()
  let quit = { () -> Void in
    bt.onEnd = nil
    bt.end("")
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

let count = 128, blockSize = 1 << 18
var block = Data(count: blockSize)
guard block.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, blockSize, $0.baseAddress!) }) == 0
else { exit(2) }
var expected = SHA256()
for _ in 0..<count { expected.update(data: block) }
let digest = Data(expected.finalize())
func transfer(_ link: Fast) {
  var since = now(), received = 0, sent = 0, hash = SHA256()
  enum Phase { case hello, upload, download, finishing }
  var phase = Phase.hello
  func sendNext() {
    guard sent < count && !done else { return }
    sent += 1
    link.send(3, block, sendNext)
  }
  func speed(_ name: String) {
    log(String(format: "%@ SHA256 OK %.2f MiB/s", name, 32 / (now() - since)))
  }
  link.failed = { stop("Wi-Fi channel closed") }
  link.onFrame = { type, bytes in
    switch (phase, type) {
    case (.hello, 0) where bytes == Data([1]):
      log("Encrypted TCP ready")
      phase = .upload
      since = now()
      for _ in 0..<4 { sendNext() }
    case (.upload, 5) where sent == count && bytes == digest:
      speed("Mac -> phone")
      since = now()
      phase = .download
    case (.download, 3) where received < count && bytes.count == blockSize:
      hash.update(data: bytes)
      received += 1
    case (.download, 4) where received == count && bytes == Data(hash.finalize()):
      speed("phone -> Mac")
      phase = .finishing
      link.send(5, Data()) { later(0.3) { stop("Both directions verified", ok: true) } }
    default: stop("Unexpected frame or digest mismatch")
    }
  }
  link.start()
}

// Use the exact generated name if CoreWLAN masks the scan result for this client.
// networksetup supports "-" for reading a password from stdin. Never log its output.
@Sendable func associateByName(_ group: Credentials) throws {
  guard let device = wifi.interfaceName else { throw Fault.protocolError }
  let tool = Process()
  let input = Pipe()
  tool.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
  tool.arguments = ["-setairportnetwork", device, group.ssid, "-"]
  tool.standardInput = input
  tool.standardOutput = FileHandle.nullDevice
  tool.standardError = FileHandle.nullDevice
  try tool.run()
  try input.fileHandleForWriting.write(contentsOf: Data((group.pass + "\n").utf8))
  try input.fileHandleForWriting.close()
  tool.waitUntilExit()
  log("Join tool status \(tool.terminationStatus)")
}

func scan(_ group: Credentials) {
  do {
    let t = now()
    var match: CWNetwork?
    for _ in 0..<3 {
      let networks = try wifi.scanForNetworks(withSSID: Data(group.ssid.utf8))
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
    guard let network = match else {
      DispatchQueue.main.async { stop("Group not found") }
      return
    }
    log(String(format: "Found group in %.2fs, RSSI %d dBm", now() - t, network.rssiValue))
    guard join else {
      DispatchQueue.main.async { stop("Scan only, no association", ok: true) }
      return
    }
    guard now() - started < 28 else {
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
    let joined = now()
    if network.ssidData == nil {
      try associateByName(group)
    } else {
      try wifi.associate(to: network, password: group.pass)
    }
    log(String(format: "Join request returned in %.2fs", now() - joined))
    let deadline = now() + 9
    while now() < deadline && !hasLease(group.offer) { Thread.sleep(forTimeInterval: 0.1) }
    let ready = hasLease(group.offer)
    DispatchQueue.main.async {
      guard ready, let link = fast, !done else { stop("No IPv4 lease"); return }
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
  bt.send(12, Data())
}
bt.onEnd = { why in stop("Bluetooth closed: " + why) }
bt.onFrame = { type, data in
  guard type == 10, fast == nil, let g = try? JSONDecoder().decode(Credentials.self, from: data),
    g.ssid.range(of: "^DIRECT-[a-f0-9]{2}-MyTrans-[a-f0-9]{8}$", options: .regularExpression) != nil,
    g.pass.count == 32, g.pass.allSatisfy(\.isHexDigit),
    let link = Fast(g.offer)
  else { stop("Invalid group offer"); return }
  fast = link
  log("Received temporary group via Bluetooth, \(g.freq) MHz")
  DispatchQueue.global(qos: .userInitiated).async { scan(g) }
}
later(52) { stop("Timed out") }
later(0.2) { bt.start() }
app.run()
