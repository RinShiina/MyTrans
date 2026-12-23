import Foundation
import IOBluetooth

// Keep the RFCOMM dial direction independent from the roles in the wire protocol.
// Only listen for the test session, and only accept the selected bonded peer.
final class Incoming: NSObject {
  let link: Transport
  private var service: IOBluetoothSDPServiceRecord?
  private var token: IOBluetoothUserNotification?
  init(_ link: Transport) { self.link = link }

  func start() {
    guard link.device.isPaired() else { link.end("Not paired"); return }
    let record: [String: Any] = [
      "0001 - ServiceClassIDList": [link.serviceID],
      "0004 - ProtocolDescriptorList": [
        [IOBluetoothSDPUUID(uuid16: 0x0100)],
        [IOBluetoothSDPUUID(uuid16: 0x0003), NSNumber(value: UInt8.random(in: 1...30))]
      ],
      "0100 - ServiceName": "MyTrans Lab",
      "LocalAttributes": ["Persistent": false]
    ]
    service = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: record)
    var port: BluetoothRFCOMMChannelID = 0
    guard let service, service.getRFCOMMChannelID(&port) == 0, port > 0 else {
      link.end("Cannot publish Bluetooth service"); return
    }
    token = IOBluetoothRFCOMMChannel.register(forChannelOpenNotifications: self,
      selector: #selector(incoming(_:channel:)), withChannelID: port,
      direction: kIOBluetoothUserNotificationChannelDirectionIncoming)
    guard token != nil else { link.end("No Bluetooth listener"); return }
    link.onState?("Waiting for the paired phone on RFCOMM \(port)")
    later(15) { [weak self] in
      if let self, self.link.stage != .online { self.link.end("Incoming RFCOMM timeout") }
    }
  }

  @objc func incoming(_ observer: IOBluetoothUserNotification, channel: IOBluetoothRFCOMMChannel) {
    guard link.stage == .opening, channel.isIncoming(), let peer = channel.getDevice(),
      peer.isPaired(), let actual = peer.addressString, let expected = link.device.addressString,
      normalize(actual) == normalize(expected), channel.setDelegate(link) == 0
    else { channel.close(); return }
    token?.unregister()
    token = nil
    link.channel = channel
    link.stage = .dial
    link.rfcommChannelOpenComplete(channel, status: 0)
  }

  func close() {
    token?.unregister()
    token = nil
    service?.remove()
    service = nil
  }
}
