import Foundation

func offer(_ address: [UInt8], port: UInt16 = 12345) -> Data {
  Data([1] + address) + port.bytes + Data(repeating: 1, count: 32)
}

// Construction only. No sockets are started.
let local = offer([10, 0, 0, 2])
let loopback = offer([127, 0, 0, 1])
let link = offer([0xfe, 0x80] + Array(repeating: 0, count: 13) + [1])
precondition(Fast(local) != nil)
precondition(Fast(loopback) == nil)
precondition(Fast(loopback, localPort: 10001) != nil)
precondition(Fast(offer([10, 0, 0, 2], port: 0)) == nil)
precondition(Fast(link) == nil)
precondition(Fast(link, linkLocalInterface: "lo0") != nil)
precondition(Fast(link, linkLocalInterface: "lo0", peerToPeer: true) != nil)
precondition(Fast(local, linkLocalInterface: "lo0", peerToPeer: true) == nil)
precondition(Fast(link, linkLocalInterface: "does-not-exist") == nil)
precondition(Fast(link, localPort: 10001, linkLocalInterface: "lo0") == nil)
precondition(Fast(offer(Array(repeating: 0, count: 16)), linkLocalInterface: "lo0") == nil)
for n in 0..<link.count {
  precondition(Fast(Data(link.prefix(n)), linkLocalInterface: "lo0") == nil)
}
print("IPv4, loopback and scoped IPv6 offer validation OK")

func routes(_ fields: Data...) -> Data {
  fields.reduce(Data([1, 2, 3])) { $0 + Data([UInt8($1.count)]) + $1 }
}
let absent = Data([1])
let all = routes(loopback, local, link)
let parsed = Routes(all)!
precondition(parsed.flags == 3 && parsed.usb == loopback && parsed.ipv4 == local && parsed.ipv6 == link)
precondition(!parsed.extended && parsed.peer == absent)
precondition(Routes(routes(absent, absent, absent)) != nil)
precondition(Routes(routes(absent, local, link)) != nil)
precondition(Routes(routes(local, local, link)) == nil)
precondition(Routes(routes(absent, link, local)) == nil)
precondition(Routes(all + Data([0])) == nil)
for n in 0..<all.count { precondition(Routes(all.prefix(n)) == nil) }
print("Negotiated route list validation OK")

precondition(Routes.request(idleWiFi: false) == 0xa0)
precondition(Routes.request(idleWiFi: true) == 0xb0)
let peer = offer([0xfe, 0x80] + Array(repeating: 0, count: 13) + [2])
func extended(_ packet: Data) -> Data {
  var result = packet
  result[2] |= 4
  return result
}
let packet = extended(routes(loopback, local, link, peer))
let four = Routes(packet)!
precondition(four.flags == 7 && four.extended && four.peer == peer)
precondition(four.usb == loopback && four.ipv4 == local && four.ipv6 == link)
precondition(Routes(extended(routes(absent, absent, absent, peer)))?.peer == peer)
precondition(Routes(extended(routes(absent, absent, absent, absent)))?.peer == absent)
precondition(Routes(routes(absent, absent, absent, peer)) == nil)
precondition(Routes(extended(routes(absent, absent, absent, local))) == nil)
precondition(Routes(extended(all)) == nil)
precondition(Routes(packet + Data([1, 1])) == nil)
for n in 0..<packet.count { precondition(Routes(packet.prefix(n)) == nil) }
print("Extended peer negotiation and backward compatibility OK")
