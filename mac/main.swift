import AppKit
import Carbon.HIToolbox
import IOBluetooth
import SwiftUI

struct Panel: View {
  @ObservedObject var m: Model

  private var connectionHint: String {
    switch m.mode {
    case .bluetooth:
      return "无需联网。大文件可临时直连，切换已连接的 Wi-Fi 前会先询问。"
    case .wireless:
      if m.link?.peerActive == true { return "正在通过 AWDL 加速，请保持手机快速分享面板打开。" }
      return m.temporary == nil ? "通过现有 Wi-Fi 传输，请保持蓝牙开启。" : "正与手机临时直连。恢复网络会停止本次传输。"
    case .usb:
      return "文件走数据线，无需 Wi-Fi。适合大文件，请保持插线并开启蓝牙。"
    case nil:
      return "两端打开蓝牙并完成配对，在手机开启后台接收。没有 Wi-Fi 也能传。"
    }
  }

  private var directButton: some View {
    let active = m.temporary != nil
    return Button {
      if active { m.stopTemporary() }
      else { m.startTemporary(m.selection, allowSwitch: true) }
    } label: {
      Text(active ? (m.temporary?.phase == .checking ? "取消" : "停止传输并恢复网络") : "临时切网加速").frame(maxWidth: .infinity)
    }.buttonStyle(.borderedProminent).controlSize(.large)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Image(nsImage: logo(80)).resizable().frame(width: 36, height: 36)
        VStack(alignment: .leading, spacing: 3) {
          Menu {
            ForEach(m.devices, id: \.addressString) { d in
              Button(d.name ?? d.addressString) { m.choose(d) }.disabled(m.isPeer(d))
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
          Button {
            m.showConnection.toggle()
          } label: {
            HStack(spacing: 5) {
              Circle().fill(m.connected ? Color.green : .secondary).frame(width: 6, height: 6)
              Text(m.mode?.rawValue ?? m.state).lineLimit(1)
              Image(systemName: m.showConnection ? "chevron.up" : "chevron.down").imageScale(.small)
            }.font(.caption).foregroundStyle(.secondary).contentShape(Rectangle())
          }
          .buttonStyle(.plain).help("查看连接条件")
        }
        Spacer(minLength: 0)
        Menu {
          if m.resume != nil {
            Button("取消续传") {
              m.resume = nil
              m.state = "续传已取消"
            }
          }
          if m.address != nil {
            Button("重新连接") { m.reconnect() }.disabled(m.switching || m.transfer?.busy == true)
          }
          if !m.selection.isEmpty {
            Button("通过隔空投送发送…") { m.systemShare() }.disabled(m.switching)
          }
          Button("打开接收目录") { m.folder() }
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
      if m.showConnection {
        Text(connectionHint).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if m.checkWiFi {
        HStack {
          Text("未确认原网络已恢复").font(.callout)
          Spacer()
          Button("检查 Wi-Fi") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")!)
            m.checkWiFi = false
          }
        }
      }
      if m.switching {
        VStack(alignment: .leading, spacing: 8) {
          if !m.restoring || m.connected {
            Text(m.state).font(.callout).lineLimit(2)
          } else { ProgressView().controlSize(.small) }
          if !m.restoring { directButton }
        }
      } else if let first = m.selection.first {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text(m.selection.count == 1 ? first.lastPathComponent : "已选 \(m.selection.count) 项")
              .font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button { m.selection = []; m.state = "已取消" } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }.buttonStyle(.plain).help("取消发送")
          }
          if m.mode == .bluetooth && m.link?.panelSupported == true && Direct.eligibility() == "busy" {
            Button("保留 Mac 网络（快速分享）") {
              m.startTemporary(m.selection, allowSwitch: false, keepWiFi: true)
            }.controlSize(.large).help("需点手机通知打开快速分享，手机 Wi-Fi 可能暂时断开")
          }
          if m.canAccelerate {
            Text("临时加速会让 Mac 离开当前 Wi-Fi。传完自动尝试恢复，也可随时停止。")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          HStack {
            if m.canAccelerate { directButton }
            Button(m.mode == .bluetooth ? "用蓝牙发送" : "继续发送") { m.sendSelected() }
              .controlSize(.large)
          }
        }
      } else {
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
      }
      if !m.latest.isEmpty {
        Button {
          m.copyLatest()
        } label: {
          HStack {
            Text(m.latest).lineLimit(2).multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "doc.on.doc")
          }
          .padding(10).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).help("复制收到的文字")
      }
      if m.connected && !m.switching && (m.selection.isEmpty || m.state != "已连接") {
        Text(m.state == "已连接" ? "拖文件到菜单栏图标 · ⌃⌥V 发剪贴板" : m.state)
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }.padding(18).frame(width: 328).onDisappear { m.showConnection = false }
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
    b.toolTip = "MyTrans · 拖入文件发送"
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
    let host = NSHostingController(rootView: Panel(m: m))
    host.sizingOptions = [.preferredContentSize]
    panel.contentViewController = host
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
    Direct.recover()
    PartialStore.shared.prune()
    m.refresh()
    m.tick()
    Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.m.tick() }
    if m.address == nil { present() }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard m.switching else { return .terminateNow }
    m.stopTemporary()
    func finishWhenReady() {
      if !self.m.restoring { sender.reply(toApplicationShouldTerminate: true) }
      else { later(0.15, finishWhenReady) }
    }
    later(0.1, finishWhenReady)
    return .terminateLater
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
    if let b = item.button, !panel.isShown, let view = panel.contentViewController?.view {
      // Anchor using the current SwiftUI layout, before AppKit positions the popover.
      view.layoutSubtreeIfNeeded()
      panel.contentSize = view.fittingSize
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
