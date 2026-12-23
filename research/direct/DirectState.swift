// Per-transfer state. Only the explicit join experiment can change networks.
struct DirectState {
  var associated = false
  private var started = false

  // Called on either event, once a scoped candidate is available.
  mutating func beginIPv6() -> Bool {
    guard associated && !started else { return false }
    started = true
    return true
  }

  static func eligibility(power: Bool, inUse: Bool, hasChannel: Bool, active: Bool?) -> String {
    guard power else { return "Wi-Fi off" }
    if inUse || hasChannel || active == true { return "Wi-Fi in use" }
    return active == false ? "idle" : "unknown"
  }
}
