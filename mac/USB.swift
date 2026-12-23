import Foundation
import IOKit

// Detect a physical Android debug interface before using the local platform-tools client.
enum USB {
  static var plugged: Bool {
    guard let match = IOServiceMatching("IOUSBHostInterface") else { return false }
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == 0 else {
      return false
    }
    defer { IOObjectRelease(iterator) }
    while true {
      let service = IOIteratorNext(iterator)
      if service == 0 { return false }
      defer { IOObjectRelease(service) }
      func value(_ name: String) -> Int? {
        IORegistryEntryCreateCFProperty(service, name as CFString, nil, 0)?.takeRetainedValue()
          as? Int
      }
      if value("bInterfaceClass") == 255 && value("bInterfaceSubClass") == 66
        && value("bInterfaceProtocol") == 1
      {
        return true
      }
    }
  }
  static func adb(_ args: [String]) -> String? {
    let p = Process()
    let pipe = Pipe()
    guard let bundled = Bundle.main.url(forResource: "adb", withExtension: nil) else { return nil }
    p.executableURL = bundled
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
      if p.isRunning { p.terminate() }
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
  static func available() -> Bool {
    plugged && adb(["-d", "get-state"]) == "device"
  }
  static func remove(_ port: UInt16) {
    DispatchQueue.global().async { _ = adb(["-d", "forward", "--remove", "tcp:\(port)"]) }
  }
}
