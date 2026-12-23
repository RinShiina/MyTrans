import AppKit
import Carbon.HIToolbox
import IOBluetooth
import SwiftUI

final class Model: ObservableObject {
  @Published var devices = [IOBluetoothDevice]()
  @Published var name = "选择手机"
  @Published var mode = ""
  @Published var state = "请先在系统蓝牙中配对"
  @Published var latest = ""
  @Published var draft = ""
  @Published var autoCopy = UserDefaults.standard.bool(forKey: "autoCopy")
  var address = UserDefaults.standard.string(forKey: "peer")
  var link: Transport?
  var transfer: Transfer?
  var wantUSB = false
  var checking = false
  var epoch = 0, retries = 0
  var retryAfter = Date.distantPast, forceBT = Date.distantPast
  var pending = [Item]()
  var lastUSBCheck = Date.distantPast
  var feedback: (String) -> Void = { _ in }
  var open: (() -> Void)?
  var connected: Bool { !mode.isEmpty }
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
    if transfer?.busy == true {
      state = "传输完成后可切换"
      return
    }
    reset()
    address = d?.addressString
    name = d?.name ?? "选择手机"
    UserDefaults.standard.set(address, forKey: "peer")
    state = d == nil ? "请先在系统蓝牙中配对" : "正在连接"
    pending = []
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
    mode = ""
  }
  func tick() {
    guard address != nil, !checking, transfer?.busy != true else { return }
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
        guard self.address != nil, self.transfer?.busy != true else { return }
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
    guard transfer?.busy != true else { return }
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
    t.usb = wantUSB && Date() > forceBT
    let x = Transfer(t)
    let token = epoch
    transfer = x
    link = t
    t.onState = { [weak self] in self?.state = $0 }
    t.onReady = { [weak self] mode in
      guard let self, token == self.epoch else { return }
      self.mode = mode
      self.retries = 0
      self.state = "已连接"
      let items = self.pending
      self.pending = []
      if !items.isEmpty { self.transfer?.enqueue(items) }
    }
    t.onEnd = { [weak self] why in
      guard let self, token == self.epoch else { return }
      let busy = self.transfer?.busy == true
      if why == "加速连接中断" { self.forceBT = Date().addingTimeInterval(30) }
      self.epoch += 1
      self.transfer = nil
      self.link = nil
      self.mode = ""
      self.state = busy ? "连接中断，请重发" : why
      if busy { self.feedback("exclamationmark.circle") }
      self.retries += 1
      self.retryAfter = Date().addingTimeInterval(min(30, Double(self.retries * 3)))
    }
    x.status = { [weak self] s in self?.state = s }
    x.sent = { [weak self] in self?.feedback("checkmark.circle.fill") }
    x.received = { [weak self] item in
      guard let self else { return }
      switch item {
      case .file(let u): self.state = "已保存 · " + u.lastPathComponent
      case .text(let s):
        self.latest = s
        if self.autoCopy { self.copy() } else { self.state = "已收到文字，点按复制" }
      default: break
      }
      self.feedback("arrow.down.circle.fill")
    }
    t.start()
  }
  func copy() {
    let p = NSPasteboard.general
    p.clearContents()
    p.setString(latest, forType: .string)
    state = "已复制到剪贴板"
  }
  func send(_ items: [Item]) {
    if items.isEmpty { return }
    if connected {
      transfer?.enqueue(items)
      feedback("arrow.up.circle.fill")
      return
    }
    guard address != nil else {
      state = "请先选择手机"
      open?()
      return
    }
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
  var sharing: NSSharingService?
  func files(_ air: Bool = false) {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = true
    p.prompt = air ? "隔空投送" : "发送"
    NSApp.activate(ignoringOtherApps: true)
    p.begin { [weak self] result in
      guard result == .OK, let self else { return }
      if air {
        self.sharing = NSSharingService(named: .sendViaAirDrop)
        self.sharing?.perform(withItems: p.urls)
      } else {
        self.send(p.urls.map(Item.file))
      }
    }
  }
  func folder() {
    try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    NSWorkspace.shared.open(inbox)
  }
}

struct Panel: View {
  @ObservedObject var m: Model
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Image(nsImage: logo(80)).resizable().frame(width: 36, height: 36)
        VStack(alignment: .leading, spacing: 3) {
          Menu {
            ForEach(m.devices, id: \.addressString) { d in
              Button(d.name ?? d.addressString) { m.choose(d) }
            }
            Divider()
            Button("打开蓝牙设置") {
              NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
            }
            if m.address != nil { Button("移除当前设备") { m.choose(nil) } }
          } label: {
            Text(m.name).font(.headline).lineLimit(1).truncationMode(.tail)
          }
          .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 5) {
            Circle().fill(m.connected ? Color.green : .secondary).frame(width: 6, height: 6)
            Text(m.connected ? m.mode : m.state).font(.caption).foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 0)
        Menu {
          Button("重新连接") { m.reconnect() }
          Button("打开接收目录") { m.folder() }
          Button("用系统隔空投送…") { m.files(true) }
          Divider()
          Toggle("收到文字时自动复制", isOn: $m.autoCopy).onChange(of: m.autoCopy) { _, v in
            UserDefaults.standard.set(v, forKey: "autoCopy")
          }
          Divider()
          Button("退出 MyTrans") { NSApp.terminate(nil) }
        } label: {
          Image(systemName: "ellipsis.circle").font(.system(size: 17))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      }
      HStack(spacing: 8) {
        TextField("写点文字…", text: $m.draft, axis: .vertical).textFieldStyle(.plain).lineLimit(1...5)
        Button {
          m.send([.text(m.draft)])
          m.draft = ""
        } label: {
          Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)).foregroundStyle(
            m.draft.isEmpty ? Color.secondary.opacity(0.35) : Color.accentColor)
        }.buttonStyle(.plain).disabled(m.draft.isEmpty || m.address == nil).keyboardShortcut(
          .return, modifiers: .command)
      }.padding(10).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
      HStack(spacing: 10) {
        Button {
          m.paste(.general)
        } label: {
          Label("发剪贴板", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).help("⌃⌥V")
        Button {
          m.files()
        } label: {
          Label("发文件", systemImage: "folder").frame(maxWidth: .infinity)
        }
      }.controlSize(.large).disabled(m.address == nil)
      if !m.latest.isEmpty {
        Button {
          m.copy()
        } label: {
          HStack {
            Text(m.latest).lineLimit(2).multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "doc.on.doc")
          }
          .padding(10).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).help("复制收到的文字")
      }
      if m.connected {
        HStack {
          Text(m.state == "已连接" ? "拖文件到菜单栏图标 · ⌃⌥V 发剪贴板" : m.state).font(.caption).foregroundStyle(
            .secondary
          ).lineLimit(1)
          Spacer()
          Button {
            m.folder()
          } label: {
            Image(systemName: "tray")
          }.buttonStyle(.plain).help("接收目录")
        }
      }
    }.padding(18).frame(width: 328)
  }
}

final class DropZone: NSView {
  var action: ((NSPasteboard) -> Void)?
  override func hitTest(_ p: NSPoint) -> NSView? { nil }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    action?(sender.draggingPasteboard)
    return true
  }
}
final class Delegate: NSObject, NSApplicationDelegate {
  let m = Model(), panel = NSPopover()
  var item: NSStatusItem!
  var icon: NSImage!
  var hotkey: EventHotKeyRef?
  var serial = 0
  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: 32)
    icon = logo(60)
    icon.size = NSSize(width: 21, height: 21)
    guard let b = item.button else { return }
    b.image = icon
    b.target = self
    b.action = #selector(toggle)
    b.toolTip = "MyTrans"
    let area = DropZone(frame: b.bounds)
    area.autoresizingMask = [.width, .height]
    area.registerForDraggedTypes([.fileURL, .string, .png, .tiff])
    area.action = { [weak self] in self?.m.paste($0) }
    b.addSubview(area)
    m.feedback = { [weak self] symbol in
      guard let self else { return }
      self.serial += 1
      let n = self.serial
      b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MyTrans")
      later(2) { if self.serial == n { b.image = self.icon } }
    }
    m.open = { [weak self] in self?.present() }
    panel.contentViewController = NSHostingController(rootView: Panel(m: m))
    panel.behavior = .transient
    panel.animates = false
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
    let menu = NSMenu()
    let edit = NSMenu(title: "编辑")
    let root = NSMenuItem()
    root.submenu = edit
    menu.addItem(root)
    for (s, sel, k) in [
      ("拷贝", "copy:", "c"), ("剪切", "cut:", "x"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
      ("撤销", "undo:", "z"),
    ] {
      edit.addItem(withTitle: s, action: NSSelectorFromString(sel), keyEquivalent: k)
    }
    NSApp.mainMenu = menu
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, _ in
        (NSApp.delegate as? Delegate)?.m.paste(.general)
        return noErr
      }, 1, &spec, nil, nil)
    RegisterEventHotKey(
      UInt32(kVK_ANSI_V), UInt32(controlKey | optionKey),
      EventHotKeyID(signature: 0x4d54_5253, id: 1), GetApplicationEventTarget(), 0, &hotkey)
    m.refresh()
    m.tick()
    Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.m.tick() }
    if m.address == nil { present() }
  }
  func applicationWillTerminate(_ notification: Notification) {
    if let port = m.link?.localPort {
      m.link?.localPort = nil
      _ = USB.adb(["-d", "forward", "--remove", "tcp:\(port)"])
    }
    m.reset()
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    present()
    return true
  }
  @objc func sendSelection(
    _ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) { m.paste(pb) }
  @objc func toggle() { if panel.isShown { panel.performClose(nil) } else { present() } }
  func present() {
    m.refresh()
    m.retryAfter = .distantPast
    m.tick()
    NSApp.activate(ignoringOtherApps: true)
    if let b = item.button, !panel.isShown {
      panel.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    }
    panel.contentViewController?.view.window?.makeKey()
  }
}
let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
