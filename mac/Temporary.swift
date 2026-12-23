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
  enum Phase { case checking, requesting, joining, transferring, finished }
  var phase = Phase.requesting
  var rechecking = false
  var keepWiFi = false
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
    if mode == .bluetooth, transfer?.busy == false, !switching, resume == nil,
      link?.extended == true || (canAccelerate && Direct.eligibility() == "idle") {
      startTemporary(files, allowSwitch: false)
    } else {
      if transfer?.busy != true { state = "已连接" }
      open?()
    }
  }

  func startTemporary(_ files: [URL], allowSwitch: Bool, keepWiFi: Bool = false) {
    guard let link, mode == .bluetooth, transfer?.busy == false, !switching, resume == nil,
      link.extended || (canAccelerate && (allowSwitch || Direct.eligibility() == "idle")) else {
      if files.isEmpty { self.link?.send(10, Data([0])) }
      else { state = "暂时无法加速"; open?() }
      return
    }
    selection = []
    let session = Temporary(files, allowSwitch: allowSwitch)
    session.keepWiFi = keepWiFi && link.panelSupported
    session.phase = link.extended ? .checking : .requesting
    temporary = session
    state = link.extended ? "正在检查无线连接" : "正在建立临时连接"
    if session.keepWiFi {
      state = session.outgoing ? "请点手机上的 MyTrans 通知，保持快速分享打开" : "正在等待手机快速分享"
    }
    link.send(10, Data([session.keepWiFi ? 3 : link.extended ? 2 : 1]))
    later(link.extended ? 41 : 24) { [weak self, weak session] in
      guard let self, let session, self.temporary === session,
        session.phase != .transferring && session.phase != .finished else { return }
      self.stopTemporary("连接超时，请重新发送")
    }
  }

  // Always recheck at send time. HELLO can be hours older than the network.
  private func checkRoutes(_ packet: Data, _ session: Temporary, _ link: Transport) {
    guard let routes = Routes(packet), routes.extended, routes.usb.count == 1,
      transfer?.busy == false else {
      stopTemporary("无线连接参数无效，请重新发送")
      return
    }
    link.updateCapabilities(routes)
    link.wireless(routes) { [weak self, weak session, weak link] route, winner in
      guard let self, let session, self.temporary === session, let link else {
        winner?.close()
        return
      }
      if let winner {
        link.use(winner, peer: route == 4)
        link.bluetooth(13, Data([route + 1])) { [weak self, weak session] in
          guard let self, let session, self.temporary === session else { return }
          self.temporary = nil
          self.mode = .wireless
          self.state = "无线加速已连接"
          if session.outgoing { self.transfer?.enqueue(session.files.map(Item.file)) }
        }
        return
      }
      let status = Direct.eligibility()
      let direct = link.directEnabled && (status == "idle" || status == "busy")
      let canChoose = direct || (link.panelSupported && status == "busy")
      radioLog("Direct eligibility=\(status) enabled=\(direct) consent=\(session.allowSwitch)")
      guard !session.keepWiFi && direct && !session.rechecking && (session.allowSwitch || status == "idle") else {
        link.send(13, Data([session.keepWiFi ? 8 : canChoose ? 6 : 7]))
        self.temporary = nil
        self.state = session.rechecking ? "网络已变化，请重新选择" : (canChoose ? "已连接" : "当前仅可用蓝牙")
        if session.keepWiFi { self.state = "保网加速未就绪，请检查手机快速分享设置" }
        if session.outgoing {
          self.selection = session.files
          self.open?()
        }
        return
      }
      session.phase = .requesting
      self.state = "正在建立临时连接"
      link.send(10, Data([1]))
    }
  }

  func control(_ type: UInt8, _ data: Data) {
    guard let link, link.directEnabled || link.extended else { link?.end("不支持临时连接"); return }
    if type == 11 && mode == .bluetooth && data.count == 1 && data[0] <= (link.panelSupported ? 2 : 1) {
      guard temporary == nil else { stopTemporary("双方同时发起，请重新发送"); return }
      guard selection.isEmpty else { link.send(10, Data([0])); return }
      startTemporary([], allowSwitch: data[0] == 1, keepWiFi: data[0] == 2)
      return
    }
    guard let session = temporary else { link.end("临时连接已失效"); return }
    if type == 14 && data.isEmpty && session.phase == .transferring && !session.outgoing
      && transfer?.busy == false {
      stopTemporary("已接收")
      return
    }
    if type == 12, session.phase == .checking, mode == .bluetooth {
      if data.count <= 1 {
        fallbackToBluetooth(session, "手机暂时无法检查无线连接", release: false)
      } else { checkRoutes(data, session, link) }
      return
    }
    guard type == 12, session.phase == .requesting, mode == .bluetooth else {
      stopTemporary("临时连接已中断")
      return
    }
    if data.count <= 1 {
      let reasons = ["手机暂时无法建组", "手机直连正在使用中", "请允许手机访问附近设备",
                     "请开启手机 Wi-Fi", "手机建立临时网络失败", "手机未取得直连地址"]
      let code = Int(data.first ?? 0)
      fallbackToBluetooth(session, reasons.indices.contains(code) ? reasons[code] : reasons[0], release: false)
      return
    }
    guard data.count <= 1024, let group = try? JSONDecoder().decode(Temporary.Credentials.self, from: data),
      group.offer.count == 39, group.v6.isEmpty || group.v6.count == 51, transfer?.busy == false
    else { fallbackToBluetooth(session, "手机临时网络参数无效"); return }
    session.phase = .joining
    radioLog("Direct group ready, IPv6=\(!group.v6.isEmpty)")
    let gateway = group.offer[1...4].map { String($0) }.joined(separator: ".")
    session.network.join(name: group.ssid, password: group.pass, allowSwitch: session.allowSwitch,
                         ipv4Only: group.v6.isEmpty, gateway: gateway) {
      [weak self, weak session, weak link] reason in
      guard let self, let session, self.temporary === session, let link else { return }
      if let reason {
        // Auto-join may have found a usable LAN while the phone was creating its
        // group. Discard the old consent and try the new network only once.
        if session.network.networkChanged && link.extended && !session.rechecking {
          session.rechecking = true
          session.phase = .checking
          self.state = "正在检查新网络"
          radioLog("Direct network changed before join, rechecking")
          link.send(10, Data([2]))
        } else { self.fallbackToBluetooth(session, reason) }
        return
      }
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
        guard let winner else { self.fallbackToBluetooth(session, "已加入临时网络，但握手失败"); return }
        radioLog("Direct authenticated route=\(route)")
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

  private func fallbackToBluetooth(_ session: Temporary, _ reason: String, release: Bool = true) {
    radioLog("Direct failed: " + reason)
    if release { link?.send(13, Data([0])) }
    temporary = nil
    restore(session, message: reason)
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
    if session.outgoing && (session.phase == .requesting || session.phase == .checking ||
      session.phase == .joining) && message != "已停止临时传输" {
      selection = session.files
    }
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
      radioLog("Direct cleanup confirmed=\(ok)")
      self.checkWiFi = self.checkWiFi || !ok
      self.state = message
      self.lastResult = (message, Date().addingTimeInterval(10))
      if !ok { self.open?() }
      self.retryAfter = .distantPast
      self.tick()
    }
  }
}
