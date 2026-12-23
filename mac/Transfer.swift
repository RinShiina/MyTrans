import CryptoKit
import Foundation

enum Item {
  case file(URL)
  case text(String)
  case image(Data)
  var name: String {
    switch self {
    case .file(let u): return u.lastPathComponent
    case .text: return ""
    case .image: return "剪贴板图片.png"
    }
  }
}
let inbox = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
  "Downloads/MyTrans", isDirectory: true)
private let maxText = 512 * 1024

private final class Incoming {
  var tmp: URL?
  var dest: URL?
  var out: FileHandle?
  var text = Data()
  var hash = SHA256()
  let size: Int64
  var count: Int64 = 0
  init(_ isText: Bool, _ b: Data) throws {
    guard (8...1024).contains(b.count) else { throw Fault.protocolError }
    size = Int64(bitPattern: b.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    guard size >= -1 else { throw Fault.protocolError }
    if !isText {
      let fm = FileManager.default
      try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
      var name = String(decoding: b.dropFirst(8), as: UTF8.self)
      name = name.components(
        separatedBy: CharacterSet.controlCharacters.union(
          CharacterSet(charactersIn: "/:\\\u{202e}"))
      ).joined(separator: "_")
      if name.hasPrefix(".") || name.isEmpty { name = "MyTrans" + name }
      dest = inbox.appendingPathComponent(name)
      let u = inbox.appendingPathComponent(".\(UUID().uuidString).part")
      guard fm.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o600])
      else { throw Fault.protocolError }
      tmp = u
      out = try FileHandle(forWritingTo: u)
    }
  }
  func append(_ b: Data) throws {
    count += Int64(b.count)
    if size >= 0 && count > size { throw Fault.protocolError }
    hash.update(data: b)
    if let out {
      try out.write(contentsOf: b)
    } else {
      guard count <= maxText else { throw Fault.protocolError }
      text.append(b)
    }
  }
  func finish(_ digest: Data) throws -> Item {
    guard count == size || size == -1, Data(hash.finalize()) == digest else {
      throw Fault.protocolError
    }
    if let tmp, let dest {
      try out?.close()
      let fm = FileManager.default
      var u = dest
      var i = 1
      while fm.fileExists(atPath: u.path) {
        i += 1
        let ext = dest.pathExtension
        let stem = dest.deletingPathExtension().lastPathComponent
        u = inbox.appendingPathComponent(stem + " (\(i))" + (ext.isEmpty ? "" : "." + ext))
      }
      let q = "0081;\(String(Int(Date().timeIntervalSince1970),radix:16));MyTrans;"
      _ = q.withCString { setxattr(tmp.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
      try fm.moveItem(at: tmp, to: u)
      self.tmp = nil
      return .file(u)
    }
    guard let s = String(data: text, encoding: .utf8) else { throw Fault.protocolError }
    return .text(s)
  }
  deinit {
    try? out?.close()
    if let tmp { try? FileManager.default.removeItem(at: tmp) }
  }
}

final class Transfer {
  let link: Transport
  var status: (String) -> Void = { _ in }
  var received: (Item) -> Void = { _ in }
  var sent: (() -> Void)?
  private var current: Incoming?
  private var batch = [Item]()
  private var file: FileHandle?
  private var memory = Data()
  private var total: Int64 = 0, n: Int64 = 0
  private var hash = SHA256()
  private var waitID: UUID?
  var chunkSize = 65536
  var window = 4
  private var outstanding = 0
  private var lastUpdate = Date.distantPast
  var busy: Bool { !batch.isEmpty || current != nil }
  init(_ t: Transport) {
    link = t
    t.onFrame = { [weak self] type, b in
      do { try self?.handle(type, b) } catch { self?.link.end("接收失败，已丢弃未完成内容") }
    }
  }
  func enqueue(_ items: [Item]) {
    let idle = batch.isEmpty
    batch += items
    if idle { begin() }
  }
  private func begin() {
    guard let item = batch.first else { return }
    hash = SHA256()
    memory = Data()
    n = 0
    file = nil
    do {
      switch item {
      case .file(let u):
        guard try u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          throw Fault.protocolError
        }
        let f = try FileHandle(forReadingFrom: u)
        file = f
        total = Int64(try f.seekToEnd())
        try f.seek(toOffset: 0)
      case .image(let b):
        memory = b
        total = Int64(b.count)
      case .text(let s):
        memory = Data(s.utf8)
        total = Int64(memory.count)
        guard total <= maxText else { throw Fault.protocolError }
      }
      status("正在发送" + (batch.count > 1 ? " · 剩余 \(batch.count) 项" : ""))
      link.send(item.name.isEmpty ? 2 : 1, total.bytes + Data(item.name.utf8)) { [weak self] in
        self?.chunk()
      }
    } catch {
      batch.removeAll()
      status("请选普通文件或 512 KB 以内的文字")
    }
  }
  private func chunk() {
    do {
      if n == total {
        guard outstanding == 0 else { return }
        try file?.close()
        file = nil
        memory = Data()
        let id = UUID()
        waitID = id
        link.send(4, Data(hash.finalize()))
        later(45) { [weak self] in if self?.waitID == id { self?.link.end("未收到确认，请检查手机") } }
        return
      }
      let depth = link.fast == nil ? 1 : window
      while n < total && outstanding < depth {
        let len = min(Int(total - n), link.fast == nil ? 32768 : chunkSize)
        let data: Data
        if let file {
          data = try file.read(upToCount: len) ?? Data()
        } else {
          data = memory.subdata(in: Int(n)..<(Int(n) + len))
        }
        guard !data.isEmpty else { throw Fault.protocolError }
        n += Int64(data.count)
        hash.update(data: data)
        progress("发送", n, total)
        outstanding += 1
        let packed = link.fast == nil ? BlockCodec.encode(data) : nil
        link.send(packed == nil ? 3 : 6, packed ?? data) { [weak self] in
          guard let self else { return }
          self.outstanding -= 1
          self.chunk()
        }
      }
    } catch { link.end("文件读取失败") }
  }
  private func progress(_ action: String, _ n: Int64, _ total: Int64) {
    if -lastUpdate.timeIntervalSinceNow > 0.25 {
      lastUpdate = Date()
      status("正在" + action + " · " + (total > 0 ? "\(n*100/total)%" : "\(n/1024) KB"))
    }
  }
  private func handle(_ type: UInt8, _ data: Data) throws {
    switch type {
    case 1, 2:
      guard current == nil else { throw Fault.protocolError }
      current = try Incoming(type == 2, data)
    case 3, 6:
      guard let c = current else { throw Fault.protocolError }
      try c.append(type == 6 ? BlockCodec.decode(data) : data)
      progress("接收", c.count, c.size)
    case 4:
      guard let c = current else { throw Fault.protocolError }
      let item = try c.finish(data)
      current = nil
      received(item)
      link.send(5, Data())
    case 5:
      guard waitID != nil, !batch.isEmpty else { throw Fault.protocolError }
      waitID = nil
      batch.removeFirst()
      if batch.isEmpty {
        status("已发送")
        sent?()
      } else {
        begin()
      }
    default: throw Fault.protocolError
    }
  }
}
