import CryptoKit
import Darwin
import Foundation
import Network

// A single dial from the paired phone. Only the TCP roles change; the Mac
// still sends the encrypted HELLO first and uses the Mac-to-phone nonce space.
final class Reverse {
  private let address: IPv4Address
  private let listener: NWListener
  private let key = SymmetricKey(size: .bits256)
  private var announced = false
  private var finished = false

  init?(interface: String) {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return nil }
    defer { freeifaddrs(list) }
    var cursor = list
    var local: IPv4Address?
    while let entry = cursor?.pointee {
      cursor = entry.ifa_next
      guard String(cString: entry.ifa_name) == interface,
        let addr = entry.ifa_addr, addr.pointee.sa_family == AF_INET else { continue }
      var ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
      let bytes = Data(bytes: &ip, count: 4)
      guard bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
        || (bytes[0] == 192 && bytes[1] == 168) else { continue }
      local = IPv4Address(bytes)
      break
    }
    guard let local else { return nil }
    address = local
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    let parameters = NWParameters(tls: nil, tcp: tcp)
    parameters.requiredInterfaceType = .wifi
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(local), port: .any)
    guard let bound = try? NWListener(using: parameters) else { return nil }
    listener = bound
  }

  func start(offer: @escaping (Data) -> Void, accepted: @escaping (Fast) -> Void,
             failed: @escaping () -> Void) {
    let fail = { [weak self] in
      guard let self, !self.finished else { return }
      self.close()
      failed()
    }
    listener.stateUpdateHandler = { [weak self] state in
      guard let self, !self.finished else { return }
      switch state {
      case .ready:
        guard !self.announced else { return }
        guard let port = self.listener.port, port.rawValue != 0 else { fail(); return }
        self.announced = true
        var data = Data([1])
        data.append(self.address.rawValue)
        data.append(port.rawValue.bytes)
        self.key.withUnsafeBytes { data.append(contentsOf: $0) }
        offer(data)
      case .failed: fail()
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] connection in
      guard let self, self.announced, !self.finished else { connection.cancel(); return }
      self.close()
      accepted(Fast(connection: connection, key: self.key))
    }
    listener.start(queue: .main)
    later(5, fail)
  }

  func close() {
    finished = true
    listener.cancel()
  }
}
