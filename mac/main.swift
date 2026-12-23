import AppKit
import Carbon.HIToolbox
import IOBluetooth
import SwiftUI

struct Panel: View {
  @ObservedObject var m: Model

  private var connectionHint: String {
    switch m.mode {
    case .bluetooth:
      return "无需 Wi-Fi 就能传。想加速大文件，可让两端接入能互访的 Wi-Fi，再点「…」里的「重新连接」。"
    case .wireless:
      return "文件走现有 Wi-Fi，适合大文件。请保持两端网络互通，并开启蓝牙。"
    case .usb:
      return "文件走数据线，无需 Wi-Fi。适合大文件，请保持插线并开启蓝牙。"
    case nil:
      return "两端打开蓝牙并完成配对，在手机开启后台接收。没有 Wi-Fi 也能传。"
    }
  }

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
          Button("重新连接") { m.reconnect() }
          Button("打开接收目录") { m.folder() }
          if !m.fallback.isEmpty {
            Button("仍用 MyTrans 发送") {
              let items = m.fallback.map(Item.file)
              m.fallback = []
              m.send(items, direct: true)
            }
          }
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
    PartialStore.shared.prune()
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
