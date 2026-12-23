import Foundation

func offer(_ size: Int) -> Data {
  Data([UInt8(size), 1]) + Data(repeating: 42, count: size - 1)
}

for v4 in [1, 39] {
  for v6 in [1, 51] {
    for peer in [1, 51] {
      let packet = offer(v4) + offer(v6) + offer(peer)
      let parsed = Offers(packet)!
      precondition(parsed.ipv4.count == v4 && parsed.ipv6.count == v6 && parsed.peer.count == peer)
      precondition(Offers(packet + Data([0])) == nil)
      for length in 0..<packet.count {
        precondition(Offers(Data(packet.prefix(length))) == nil)
      }
      for offset in [0, 1 + v4, 2 + v4 + v6] {
        var bad = packet
        bad[offset + 1] = 2
        precondition(Offers(bad) == nil)
        bad = packet
        bad[offset] = 255
        precondition(Offers(bad) == nil)
      }
    }
  }
}
precondition(Offers(offer(51) + offer(39) + offer(51)) == nil)
print("All 8 offer combinations, truncation and invalid candidates verified")

for power in [true, false] {
  for used in [true, false] {
    for channel in [true, false] {
      for active in [true, false, nil] as [Bool?] {
        let result = DirectState.eligibility(power: power, inUse: used, hasChannel: channel, active: active)
        precondition((result == "idle") == (power && !used && !channel && active == false))
      }
    }
  }
}
for addressFirst in [true, false] {
  var direct = DirectState()
  if addressFirst { precondition(!direct.beginIPv6()) }
  direct.associated = true
  precondition(direct.beginIPv6())
  precondition(!direct.beginIPv6())
}
print("Wi-Fi eligibility and both IPv6 event orders verified")
