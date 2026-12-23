import Foundation

// Positions must match Runner. Each candidate has a distinct listener and session key.
struct Offers {
  let ipv4: Data
  let ipv6: Data
  let peer: Data

  init?(_ data: Data) {
    var rest = data[...]
    func next(_ size: Int) -> Data? {
      guard let n = rest.popFirst(), n == 1 || n == size, rest.count >= Int(n),
            rest.first == 1 else { return nil }
      defer { rest = rest.dropFirst(Int(n)) }
      return Data(rest.prefix(Int(n)))
    }
    guard let a = next(39), let b = next(51), let c = next(51), rest.isEmpty else { return nil }
    ipv4 = a
    ipv6 = b
    peer = c
  }
}
