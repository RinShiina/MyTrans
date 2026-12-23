import CoreWLAN

// Observe only the original Wi-Fi interface. Don't read the network identifiers.
final class LinkEvents: NSObject, CWEventDelegate {
  let device: String
  init(_ device: String) { self.device = device }

  func start() {
    let client = CWWiFiClient.shared()
    client.delegate = self
    for kind in [CWEventType.linkDidChange, .ssidDidChange, .bssidDidChange] {
      do { try client.startMonitoringEvent(with: kind) }
      catch { log("Radio event monitor unavailable: \(kind.rawValue)") }
    }
  }

  func linkDidChangeForWiFiInterface(withName name: String) {
    if name == device { log("Original Wi-Fi link event") }
  }
  func ssidDidChangeForWiFiInterface(withName name: String) {
    if name == device { log("Original Wi-Fi SSID event") }
  }
  func bssidDidChangeForWiFiInterface(withName name: String) {
    if name == device { log("Original Wi-Fi BSSID event") }
  }
}
