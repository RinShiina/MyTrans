import AppKit
import IOBluetooth

let app = NSApplication.shared
func report(_ s: String) {
  FileHandle.standardOutput.write(Data((s + "\n").utf8))
}
var transfer: Transfer?
var t: Transport?
later(0.2) {
  let ds = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
  report("paired \(ds.count)")
  let target = CommandLine.arguments.last!
  let matches = ds.filter { dev in
    guard !target.isEmpty else { return false }
    if dev.name?.contains(target) == true { return true }
    let address = target.filter(\.isHexDigit).lowercased()
    return address.count == 12 && dev.addressString?.filter(\.isHexDigit).lowercased() == address
  }
  report("matches \(matches.count); unique addresses \(Set(matches.compactMap{$0.addressString}).count)")
  if Set(matches.compactMap({ $0.addressString })).count == 1, let d = matches.first {
    report("found")
    t = Transport(d, fast: !CommandLine.arguments.contains("--slow"))
    t?.usb = USB.available() && !CommandLine.arguments.contains("--slow")
    report("usb: \(t!.usb)")
    t?.onState = report
    transfer = Transfer(t!)
    transfer?.status = report
    transfer?.received = { item in report("received " + item.name) }
    t?.onReady = { mode in
      report(mode)
      if let folder = ProcessInfo.processInfo.environment["BENCH"], let transfer {
        guard mode == "USB 直连" else { exit(2) }
        var i = 0
        let configs = [
          (32, 1), (256, 1), (256, 4), (64, 4), (64, 4), (256, 4), (256, 1), (32, 1), (256, 4),
          (32, 1), (64, 4), (256, 1),
        ]
        func run() {
          guard i < configs.count else {
            t?.clearPort()
            later(1) { exit(0) }
            return
          }
          let (k, w) = configs[i]
          let path = URL(fileURLWithPath: folder).appendingPathComponent("mytrans-bench-\(i).bin")
          transfer.chunkSize = k * 1024
          transfer.window = w
          let start = ProcessInfo.processInfo.systemUptime
          transfer.sent = {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            report("BENCH \(i) \(k) \(w) \(elapsed) \(32/elapsed)")
            i += 1
            later(0.25, run)
          }
          transfer.enqueue([.file(path)])
        }
        run()
        return
      }
      let date = Date()
      transfer?.sent = {
        report("ACK \(Date().timeIntervalSince(date))")
        if !CommandLine.arguments.contains("--wait") {
          t?.clearPort()
          later(0.5) { exit(0) }
        }
      }
      if let file = ProcessInfo.processInfo.environment["FILE"] {
        var items: [Item] = [.file(URL(fileURLWithPath: file))]
        if let extra = ProcessInfo.processInfo.environment["SECOND_FILE"] {
          items.append(.file(URL(fileURLWithPath: extra)))
        }
        transfer?.enqueue(items)
      }
    }
    t?.onEnd = { why in
      report(why)
      exit(1)
    }
    t?.start()
  } else {
    report("No unique paired device with this name")
    exit(2)
  }
}
later(200) {
  t?.clearPort()
  later(0.5) { exit(0) }
}
app.run()
