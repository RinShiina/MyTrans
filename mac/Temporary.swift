import CoreWLAN
import Foundation

// A temporary network belongs to exactly one batch. Late callbacks cannot
// attach to a new transfer, even if the Bluetooth device has not changed.
final class Temporary {
  struct Credentials: Decodable {
    let ssid: String
    let pass: String
    let offer: Data
    let v6: Data
  }
  let network = Direct()
  let files: [URL]
  let allowSwitch: Bool
  var outgoing: Bool { !files.isEmpty }
  enum Phase { case requesting, joining, transferring, finished }
  var phase = Phase.requesting
  var lastProgress = Date()

  init(_ files: [URL], allowSwitch: Bool) {
    self.files = files
    self.allowSwitch = allowSwitch
  }
}

extension Model {
  var switching: Bool { temporary != nil || restoring }
  var canAccelerate: Bool {
    guard mode == .bluetooth, link?.directEnabled == true, transfer?.busy == false,
      !switching, resume == nil else { return false }
    return ["busy", "idle"].contains(Direct.eligibility())
  }

  func offerAcceleration(_ files: [URL]) {
    selection = files
    if canAccelerate && Direct.eligibility() == "idle" {
      startTemporary(files, allowSwitch: false)
    } else {
      if transfer?.busy != true { state = "已连接" }
      open?()
    }
  }

  func startTemporary(_ files: [URL], allowSwitch: Bool) {
    guard let link, canAccelerate, allowSwitch || Direct.eligibility() == "idle" else {
      if files.isEmpty { self.link?.send(10, Data([0])) }
      else { state = "暂时无法加速"; open?() }
      return
    }
    selection = []
    let session = Temporary(files, allowSwitch: allowSwitch)
    temporary = session
    state = "正在建立临时连接"
    link.send(10, Data([1]))
    later(24) { [weak self, weak session] in
      guard let self, let session, self.temporary === session,
        session.phase == .requesting || session.phase == .joining else { return }
      self.stopTemporary("连接超时，请重新发送")
    }
  }

  func control(_ type: UInt8, _ data: Data) {
    guard let link, link.directEnabled else { link?.end("不支持临时连接"); return }
    if type == 11 && mode == .bluetooth && data.count == 1 && data[0] <= 1 {
      guard temporary == nil else { stopTemporary("双方同时发起，请重新发送"); return }
      guard selection.isEmpty else { link.send(10, Data([0])); return }
      startTemporary([], allowSwitch: data[0] == 1)
      return
    }
    guard let session = temporary else { link.end("临时连接已失效"); return }
    if type == 14 && data.isEmpty && session.phase == .transferring && !session.outgoing
      && transfer?.busy == false {
      stopTemporary("已接收")
      return
    }
    guard type == 12, session.phase == .requesting, mode == .bluetooth else {
      stopTemporary("临时连接已中断")
      return
    }
    if data.isEmpty { fallbackToBluetooth(session, release: false); return }
    guard data.count <= 1024, let group = try? JSONDecoder().decode(Temporary.Credentials.self, from: data),
      group.offer.count == 39, group.v6.isEmpty || group.v6.count == 51, transfer?.busy == false
    else { fallbackToBluetooth(session); return }
    session.phase = .joining
    session.network.join(name: group.ssid, password: group.pass, allowSwitch: session.allowSwitch) {
      [weak self, weak session, weak link] ok in
      guard let self, let session, self.temporary === session, let link else { return }
      guard ok else { self.fallbackToBluetooth(session); return }
      var candidates = [UInt8: Fast]()
      candidates[1] = Fast(group.offer)
      if let name = CWWiFiClient.shared().interface()?.interfaceName {
        candidates[2] = Fast(group.v6, linkLocalInterface: name)
      }
      link.race(candidates, timeout: 5) { [weak self, weak session, weak link] route, winner in
        guard let self, let session, self.temporary === session, let link else {
          winner?.close()
          return
        }
        guard let winner else { self.fallbackToBluetooth(session); return }
        link.use(winner)
        self.mode = .wireless
        session.phase = .transferring
        session.lastProgress = Date()
        self.state = "无线加速已连接"
        link.bluetooth(13, Data([route])) { [weak self, weak session] in
          guard let self, let session, self.temporary === session else { return }
          if session.outgoing { self.transfer?.enqueue(session.files.map(Item.file)) }
          self.watch(session)
        }
      }
    }
  }

  private func watch(_ session: Temporary) {
    later(5) { [weak self, weak session] in
      guard let self, let session, self.temporary === session, session.phase == .transferring else { return }
      let limit: TimeInterval = self.transfer?.waitingOnDisk == true ? 300 : 60
      if -session.lastProgress.timeIntervalSinceNow > limit {
        self.stopTemporary("传输超时，请重新发送")
      } else { self.watch(session) }
    }
  }

  private func fallbackToBluetooth(_ session: Temporary, release: Bool = true) {
    if release { link?.send(13, Data([0])) }
    temporary = nil
    restore(session, message: "加速未成功，已保留蓝牙")
    if session.outgoing {
      selection = session.files
      open?()
    }
  }

  func sentBatch() {
    feedback("checkmark.circle.fill")
    guard let session = temporary, session.phase == .transferring, session.outgoing else { return }
    session.phase = .finished
    link?.send(14, Data())
    // The phone closes Bluetooth after reading the batch delimiter.
    later(1.5) { [weak self, weak session] in
      guard let self, let session, self.temporary === session else { return }
      self.stopTemporary("已发送")
    }
  }

  func stopTemporary(_ message: String = "已停止临时传输") {
    guard let session = temporary else { return }
    temporary = nil
    reset() // Closing RFCOMM also releases the phone's temporary group.
    restore(session, message: session.phase == .finished ? "已发送" : message)
  }

  private func restore(_ session: Temporary, message: String) {
    restoring = true
    state = "正在恢复网络"
    session.network.restore { [weak self] ok in
      guard let self else { return }
      self.restoring = false
      self.checkWiFi = !ok
      self.state = message
      self.lastResult = (message, Date().addingTimeInterval(10))
      if !ok { self.open?() }
      self.retryAfter = .distantPast
      self.tick()
    }
  }
}
