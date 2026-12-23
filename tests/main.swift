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
  report(
    "matches \(matches.count); unique addresses \(Set(matches.compactMap{$0.addressString}).count)")
  if Set(matches.compactMap({ $0.addressString })).count == 1, let d = matches.first {
    report("found")
    t = Transport(d, fast: !CommandLine.arguments.contains("--slow"))
    t?.requestDelta = !CommandLine.arguments.contains("--no-delta")
    t?.usb = USB.available() && !CommandLine.arguments.contains("--slow")
    report("usb: \(t!.usb)")
    t?.onState = report
    transfer = Transfer(t!)
    var interrupted = false
    transfer?.status = { status in
      report(status)
      if let str = ProcessInfo.processInfo.environment["STOP_PERCENT"], let cutoff = Int(str),
        status.hasSuffix("%"), let percent = Int(status.filter(\.isNumber)), percent >= cutoff,
        !interrupted
      {
        interrupted = true
        DispatchQueue.main.async { t?.end("intentional disconnect") }
      }
    }
    transfer?.received = { item in
      report("received, reused bytes: \(transfer?.receivedReuse ?? 0)")
      if CommandLine.arguments.contains("--receive-once") {
        later(0.5) {
          t?.clearPort()
          later(0.4) { exit(0) }
        }
      }
    }
    t?.onReady = { mode in
      report(mode.rawValue)
      report("delta enabled: \(t!.deltaEnabled)")
      if let folder = ProcessInfo.processInfo.environment["BENCH"], let transfer {
        guard mode == .usb else { exit(2) }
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
      if let path = ProcessInfo.processInfo.environment["REVISIONS"], let transfer {
        let base = URL(fileURLWithPath: path)
        let files = ["old", "new", "new"]
        var index = 0
        func run() {
          if index == files.count {
            t?.clearPort()
            later(0.6) { exit(0) }
            return
          }
          let started = ProcessInfo.processInfo.systemUptime
          transfer.sent = {
            report("DELTA \(index) \(ProcessInfo.processInfo.systemUptime-started)")
            index += 1
            later(0.3, run)
          }
          let dir = base.appendingPathComponent(files[index])
          let urls = try! FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
          precondition(urls.count == 1)
          transfer.enqueue([.file(urls[0])])
        }
        run()
        return
      }
      if let path = ProcessInfo.processInfo.environment["BT_SAMPLE"], let transfer {
        guard mode == .bluetooth else { exit(2) }
        var index = 0
        let windows = [1, 4, 4, 1, 1, 4]
        func run() {
          if index == windows.count { exit(0) }
          let started = ProcessInfo.processInfo.systemUptime
          let window = windows[index]
          t?.bluetoothWindow = window
          transfer.sent = {
            report("RFCOMM \(index) \(window) \(ProcessInfo.processInfo.systemUptime-started)")
            index += 1
            later(0.35, run)
          }
          transfer.enqueue([.file(URL(fileURLWithPath: path))])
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
      later(0.4) { exit(interrupted ? 0 : 1) }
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
