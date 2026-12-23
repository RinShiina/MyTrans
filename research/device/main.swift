import AppKit
import CryptoKit
import IOBluetooth

let app = NSApplication.shared
let block = 32768
let count = 512
func log(_ s: String) {
  print(s)
  fflush(stdout)
}
func now() -> Double { ProcessInfo.processInfo.systemUptime }
enum Policy: String, CaseIterable { case usb, early, late, hedge, earlyHedge }
struct Trial {
  let mode: Policy
  let delay: Int
  var index: Int {
    switch mode {
    case .usb: return -1
    case .early, .earlyHedge: return 0
    default: return 384
    }
  }
  var hedge: Bool { mode == .hedge || mode == .earlyHedge }
}
final class Bench {
  let link: Transport
  let data: Data
  let expected: Data
  var trials = [Trial]()
  var id = 0, next = 0, depth = 0
  var drained = false, verified = false, ended = false, requested = false
  var started = 0.0
  var trial: Trial { trials[id] }
  init(_ t: Transport) {
    link = t
    var raw = Data(count: block * count)
    let rc = raw.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
    }
    precondition(rc == errSecSuccess)
    data = raw
    expected = Data(SHA256.hash(data: data))
    for round in 0..<12 {
      let policies = Policy.allCases
      for k in 0..<policies.count {
        trials.append(
          Trial(mode: policies[(round + k) % policies.count], delay: round % 2 == 0 ? 0 : 250))
      }
    }
  }
  func launch() {
    link.usb = true
    link.onState = log
    link.onReady = { mode in
      guard mode == "USB 直连" else { return self.stop(1, "USB unavailable") }
      log("id,policy,delay_ms,elapsed_ms,requested,repaired")
      self.begin()
    }
    link.onFrame = receive
    link.onEnd = { s in self.stop(1, s) }
    link.start()
  }
  func stop(_ code: Int32, _ why: String) {
    if ended { return }
    ended = true
    log(why)
    link.clearPort()
    later(0.6) { exit(code) }
  }
  var token: Data { UInt32(id).bytes }
  func begin() {
    if id == trials.count {
      link.send(16, Data()) { self.stop(0, "all verified") }
      return
    }
    next = 0
    depth = 0
    drained = trial.index < 0
    verified = false
    requested = false
    let start = token + Int32(trial.index).bytes + Int32(trial.delay).bytes
    link.send(10, start)
  }
  func packet(_ index: Int) -> Data {
    let a = index * block
    return token + UInt32(index).bytes + data.subdata(in: a..<(a + block))
  }
  func pump() {
    while next < count && depth < 4 {
      let i = next
      next += 1
      if i == trial.index {
        link.bluetooth(11, packet(i), {})
        continue
      }
      depth += 1
      link.send(11, packet(i)) {
        self.depth -= 1
        self.pump()
      }
    }
    if depth == 0 && next == count && trial.hedge { link.send(12, token) }
  }
  func receive(_ type: UInt8, _ b: Data) {
    guard b.prefix(4) == token else { return stop(1, "bad id") }
    switch type {
    case 10:
      started = now()
      pump()
    case 13:
      let elapsed = (now() - started) * 1000
      guard b.count == 37, b.suffix(32) == expected else { return stop(1, "hash mismatch") }
      log("\(id),\(trial.mode.rawValue),\(trial.delay),\(elapsed),\(requested ? 1:0),\(b[4])")
      verified = true
    case 14:
      guard trial.hedge && !requested else { return stop(1, "invalid NACK") }
      requested = true
      link.send(11, packet(trial.index))
    case 15: drained = true
    default: return stop(1, "unknown frame")
    }
    if drained && verified {
      id += 1
      later(0.015) { self.begin() }
    }
  }
}
var bench: Bench?
later(0.3) {
  let peer =
    UserDefaults.standard.persistentDomain(forName: "local.mytrans.desktop")?["peer"] as? String
  let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
  guard let peer,
    let dev = devices.first(where: {
      $0.addressString?.filter(\.isHexDigit).lowercased() == peer.filter(\.isHexDigit).lowercased()
    })
  else {
    log("choose peer in MyTrans first")
    exit(1)
  }
  bench = Bench(Transport(dev, fast: true))
  bench?.launch()
}
later(135) { bench?.stop(1, "timeout") }
app.run()
