import AppKit
import IOBluetooth
import SwiftUI

final class Model: NSObject, ObservableObject, NSSharingServiceDelegate {
  @Published var devices = [IOBluetoothDevice]()
  @Published var name = "选择手机"
  @Published var mode: TransferMode?
  @Published var showConnection = false
  @Published var state = "请先在系统蓝牙中配对"
  @Published var latest = ""
  @Published var selection = [URL]()
  @Published var temporary: Temporary?
  @Published var restoring = false
  @Published var checkWiFi = false
  @Published var draft = ""
  @Published var autoCopy = UserDefaults.standard.bool(forKey: "autoCopy")
  var address = UserDefaults.standard.string(forKey: "peer")
  var link: Transport?
  var transfer: Transfer?
  var wantUSB = false
  var checking = false
  var epoch = 0, retries = 0
  var retryAfter = Date.distantPast, forceBT = Date.distantPast
  var lastResult: (message: String, until: Date)?
  var pending = [Item]()
  private var pendingDirect = false
  @Published var resume: FileRetry?
  var lastUSBCheck = Date.distantPast
  var feedback: (String) -> Void = { _ in }
  var open: (() -> Void)?
  var connected: Bool { mode != nil }
  func isPeer(_ dev: IOBluetoothDevice) -> Bool {
    guard let address, let raw = dev.addressString else { return false }
    return raw.filter(\.isHexDigit).lowercased() == address.filter(\.isHexDigit).lowercased()
  }
  func refresh() {
    var seen = Set<String>()
    let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
    devices = paired.filter { d in
      guard let key = d.addressString else { return false }
      return seen.insert(key).inserted
    }
    if let d = devices.first(where: isPeer) { name = d.name ?? "手机" }
  }
  func choose(_ d: IOBluetoothDevice?) {
    if transfer?.busy == true || switching {
      state = "传输完成后可切换"
      return
    }
    reset()
    address = d?.addressString
    name = d?.name ?? "选择手机"
    UserDefaults.standard.set(address, forKey: "peer")
    state = d == nil ? "请先在系统蓝牙中配对" : "正在连接"
    pending = []
    lastResult = nil
    resume = nil
    selection = []
    sharingFiles = []
    sharing?.delegate = nil
    sharing = nil
    latest = ""
    retries = 0
    retryAfter = .distantPast
    forceBT = .distantPast
    tick()
  }
  func reset() {
    epoch += 1
    link?.onEnd = nil
    link?.end("")
    transfer = nil
    link = nil
    mode = nil
  }
  func tick() {
    guard address != nil, !checking, !switching, transfer?.busy != true else { return }
    if link != nil && wantUSB && Date().timeIntervalSince(lastUSBCheck) < 30 && USB.plugged {
      return
    }
    lastUSBCheck = Date()
    checking = true
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let usb = USB.available()
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.checking = false
        guard self.address != nil, !self.switching, self.transfer?.busy != true else { return }
        // After fast-path failure allow one quiet Bluetooth interval, then retry
        // only while idle. Never interrupt an active item to change paths.
        let retryFast = self.connected && self.forceBT != .distantPast && Date() >= self.forceBT
        if usb != self.wantUSB || retryFast {
          self.wantUSB = usb
          self.forceBT = .distantPast
          self.retryAfter = .distantPast
          self.reset()
        }
        if self.link == nil && Date() >= self.retryAfter { self.connect() }
      }
    }
  }
  func reconnect() {
    guard !switching, transfer?.busy != true else { return }
    reset()
    retryAfter = .distantPast
    forceBT = .distantPast
    tick()
  }
  func connect() {
    refresh()
    guard let d = devices.first(where: isPeer) else {
      state = "请开启蓝牙或重新选择手机"
      retryAfter = Date().addingTimeInterval(8)
      return
    }
    let t = Transport(d, fast: Date() > forceBT)
    t.requestDelta = true
    t.requestRoutes = true
    t.idleWiFi = Direct.eligibility() == "idle"
    t.usb = wantUSB && Date() > forceBT
    let x = Transfer(t)
    let token = epoch
    transfer = x
    link = t
    let incoming = t.onFrame
    t.onFrame = { [weak self] type, data in
      guard let self, self.epoch == token else { return }
      self.temporary?.lastProgress = Date()
      if type == 11 || type == 12 || type == 14 { self.control(type, data) }
      else { incoming?(type, data) }
    }
    t.onState = { [weak self] message in
      guard let self, self.epoch == token else { return }
      self.state = message
    }
    t.onReady = { [weak self] mode in
      guard let self, token == self.epoch else { return }
      self.mode = mode
      self.retries = 0
      if let result = self.lastResult, Date() < result.until {
        self.state = result.message
      } else { self.state = "已连接" }
      self.lastResult = nil
      if let ticket = self.resume {
        self.resume = nil
        if ticket.valid() && self.link?.deltaEnabled == true {
          self.transfer?.enqueue(ticket.batch, retry: true)
        } else {
          self.state = "续传已取消，请重新选择文件"
        }
      }
      let items = self.pending
      self.pending = []
      if !items.isEmpty { self.send(items, direct: self.pendingDirect) }
    }
    t.onEnd = { [weak self] why in
      guard let self, token == self.epoch else { return }
      if self.temporary != nil {
        self.stopTemporary("临时连接中断，请重新发送")
        return
      }
      let busy = self.transfer?.busy == true
      if ["加速连接中断", "蓝牙已断开", "蓝牙写入失败"].contains(why),
        let ticket = self.transfer?.retryTicket()
      {
        self.resume = ticket
        let until = ticket.expires
        later(45) { [weak self] in
          if self?.resume?.expires == until {
            self?.resume = nil
            self?.state = "续传等待超时，请重新发送"
          }
        }
      }
      if why == "加速连接中断" && self.resume == nil && !busy {
        self.forceBT = Date().addingTimeInterval(30)
      }
      self.epoch += 1
      self.transfer = nil
      self.link = nil
      self.mode = nil
      self.state = busy ? "连接中断，请检查传输结果" : why
      if self.resume != nil {
        self.state = "连接中断 · 等待自动续传"
      } else if busy {
        self.feedback("exclamationmark.circle")
      }
      self.retries += 1
      self.retryAfter = Date().addingTimeInterval(min(30, Double(self.retries * 3)))
    }
    x.status = { [weak self] s in
      guard let self, self.epoch == token else { return }
      self.temporary?.lastProgress = Date()
      self.state = s
    }
    x.sent = { [weak self] in self?.sentBatch() }
    x.failed = { [weak self] in self?.stopTemporary("文件不可读，请重新选择") }
    x.received = { [weak self] item in
      guard let self else { return }
      switch item {
      case .file(let u):
        let saved = self.transfer?.receivedReuse ?? 0
        self.state =
          saved > 0
          ? String(format: "已保存 · 复用 %.2f MiB", Double(saved) / 1_048_576)
          : "已保存 · " + u.lastPathComponent
      case .text(let s):
        self.latest = s
        if self.autoCopy { self.copyLatest() } else { self.state = "已收到文字，点按复制" }
      default: break
      }
      self.feedback("arrow.down.circle.fill")
    }
    t.start()
  }
  func copyLatest() {
    let p = NSPasteboard.general
    p.clearContents()
    p.setString(latest, forType: .string)
    state = "已复制到剪贴板"
  }
  func send(_ items: [Item], direct: Bool = false) {
    if items.isEmpty { return }
    guard !switching, selection.isEmpty, sharing == nil else {
      feedback("exclamationmark.circle")
      open?()
      return
    }
    if connected {
      if !direct && mode == .bluetooth && resume == nil {
        let urls = items.compactMap { item -> URL? in
          if case .file(let url) = item { return url }
          return nil
        }
        if urls.count == items.count && largeBatch(urls) {
          offerAcceleration(urls)
          return
        }
      }
      transfer?.enqueue(items)
      feedback("arrow.up.circle.fill")
      return
    }
    guard address != nil else {
      state = "请先选择手机"
      open?()
      return
    }
    resume = nil
    pendingDirect = direct || (!pending.isEmpty && pendingDirect)
    pending += items
    state = "等待连接 · \(pending.count) 项"
    open?()
    retryAfter = .distantPast
    tick()
    let n = UUID()
    pendingID = n
    later(20) { [weak self] in
      if let self, self.pendingID == n && !self.pending.isEmpty {
        self.pending = []
        self.state = "未连接，已取消发送"
        self.feedback("exclamationmark.circle")
      }
    }
  }
  var pendingID = UUID()
  func paste(_ pb: NSPasteboard) {
    if let files = pb.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty
    {
      send(files.map(Item.file))
    } else if let b = pb.data(forType: .png) {
      send([.image(b)])
    } else if let t = pb.data(forType: .tiff),
      let b = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])
    {
      send([.image(b)])
    } else if let s = pb.string(forType: .string), !s.isEmpty {
      send([.text(s)])
    } else {
      state = "剪贴板里没有可发送的内容"
      open?()
    }
  }
  private var sharing: NSSharingService?
  private var sharingFiles = [URL]()
  private func largeBatch(_ files: [URL]) -> Bool {
    var remaining = 8 << 20
    for url in files {
      if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
        remaining -= size
        if remaining <= 0 { return true }
      }
    }
    return false
  }
  func sendSelected() {
    let files = selection
    selection = []
    send(files.map(Item.file), direct: true)
  }
  func systemShare() {
    if !airDrop(selection) { state = "隔空投送不可用" }
  }
  private func airDrop(_ urls: [URL]) -> Bool {
    guard sharing == nil else {
      state = "请先完成当前隔空投送，再发送新文件"
      feedback("exclamationmark.circle")
      return true
    }
    guard let service = NSSharingService(named: .sendViaAirDrop),
      service.canPerform(withItems: urls)
    else { return false }
    selection = []
    sharingFiles = urls
    sharing = service
    service.delegate = self
    state = "在隔空投送中选择设备"
    NSApp.activate(ignoringOtherApps: true)
    service.perform(withItems: urls)
    return true
  }
  func sharingService(_ service: NSSharingService, didShareItems items: [Any]) {
    guard sharing === service else { return }
    sharing = nil
    selection = []
    sharingFiles = []
    state = "已通过隔空投送分享"
  }
  func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: Error) {
    guard sharing === service else { return }
    sharing = nil
    selection = sharingFiles
    sharingFiles = []
    state = "隔空投送未完成"
  }
  func files() {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = true
    p.prompt = "发送"
    NSApp.activate(ignoringOtherApps: true)
    p.begin { [weak self] result in
      guard result == .OK, let self else { return }
      self.send(p.urls.map(Item.file))
    }
  }
  func folder() {
    try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    NSWorkspace.shared.open(inbox)
  }
}
