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
private let receiptAttribute = "local.mytrans.received"
private let maxText = 512 * 1024

private final class Incoming {
  private var partialKey: String?
  private var invalid = false
  private let store = PartialStore.shared
  private(set) var resumed: Int64 = 0
  var tmp: URL?
  var dest: URL?
  var out: FileHandle?
  var old: FileHandle?
  var preparing = false
  func existingManifest(cancelled: () -> Bool) -> Data {
    guard let dest, size >= 1_048_576 && size <= Delta.maxSize else { return Data() }
    if let partialKey, let tmp,
      let (file, length) = store.previous(key: partialKey, excluding: tmp, size: size),
      let list = try? Delta.manifest(file, size: length, total: size, cancelled: cancelled)
    {
      old = file
      return list
    }
    let fd = open(dest.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return Data() }
    let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
      info.st_size > 0,
      fgetxattr(fd, receiptAttribute, nil, 0, 0, 0) == 1,
      let list = try? Delta.manifest(f, size: min(info.st_size, size), total: size, cancelled: cancelled)
    else { return Data() }
    old = f
    return list
  }
  func reuse(_ b: Data) throws {
    guard b.count == 4 else { throw Fault.protocolError }
    let length = b.reduce(0) { $0 * 256 + Int($1) }
    let block = Delta.blockFor(size)
    guard let old, count % Int64(block) == 0,
      length > 0, length == min(block, Int(size - count))
    else { throw Fault.protocolError }
    try old.seek(toOffset: UInt64(count))
    guard let data = try old.read(upToCount: length), data.count == length else {
      throw Fault.protocolError
    }
    try append(data)
    resumed += Int64(length)
  }
  var text = Data()
  var hash = SHA256()
  let size: Int64
  var count: Int64 = 0
  init(_ isText: Bool, _ b: Data, peer: String?) throws {
    guard (8...1024).contains(b.count) else { throw Fault.protocolError }
    size = Int64(bitPattern: b.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    guard size >= -1, !isText || size <= maxText else { throw Fault.protocolError }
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
      if let peer, !peer.isEmpty, (1_048_576...Delta.maxSize).contains(size) {
        store.prune()
        let key = store.key(peer: peer, header: b)
        if let (url, handle) = try? store.start(key: key) {
          partialKey = key
          tmp = url
          out = handle
          return
        }
      }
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
      invalid = true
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
      _ = setxattr(tmp.path, receiptAttribute, "1", 1, 0, 0)
      try fm.moveItem(at: tmp, to: u)
      self.tmp = nil
      if let partialKey { store.prune(completed: partialKey) }
      return .file(u)
    }
    guard let s = String(data: text, encoding: .utf8) else { throw Fault.protocolError }
    return .text(s)
  }
  deinit {
    try? out?.close()
    guard let tmp else { return }
    if partialKey == nil || invalid || count < Int64(Delta.blockFor(size)) {
      try? FileManager.default.removeItem(at: tmp)
    } else {
      store.prune()
    }
  }
}

struct FileRetry {
  let batch: [Item]
  let expires: TimeInterval
  let source: FileHandle
  let size: Int64
  let modified: timespec
  func valid() -> Bool {
    guard ProcessInfo.processInfo.systemUptime < expires, case .file(let url) = batch.first else {
      return false
    }
    var old = stat()
    var current = stat()
    return fstat(source.fileDescriptor, &old) == 0 && lstat(url.path, &current) == 0
      && old.st_ino == current.st_ino && old.st_dev == current.st_dev && current.st_size == size
      && current.st_mtimespec.tv_sec == modified.tv_sec
      && current.st_mtimespec.tv_nsec == modified.tv_nsec
  }
}

final class Transfer {
  let link: Transport
  var status: (String) -> Void = { _ in }
  var received: (Item) -> Void = { _ in }
  var sent: (() -> Void)?
  var failed: (() -> Void)?
  private var maxDeltaSize: Int64 { link.largeEnabled ? Delta.maxSize : Delta.legacyMax }
  private var current: Incoming?
  private var batch = [Item]()
  private var file: FileHandle?
  private var originalModified: timespec?
  private var retried = false
  func retryTicket() -> FileRetry? {
    // Never replay after END. The receiver may have already published the file.
    guard !retried, link.deltaEnabled, waitID == nil, n > 0, n < total,
      (1_048_576...maxDeltaSize).contains(total), let file, let originalModified
    else { return nil }
    return FileRetry(
      batch: batch, expires: ProcessInfo.processInfo.systemUptime + 45,
      source: file, size: total, modified: originalModified)
  }
  private var memory = Data()
  private var total: Int64 = 0, n: Int64 = 0
  private var hash = SHA256()
  private var waitID: UUID?
  private var manifestID: UUID?
  private var manifest = Data()
  private var remaining = Data()
  private var reused: Int64 = 0
  var receivedReuse: Int64 = 0
  var chunkSize = 65536
  var window = 4
  private var outstanding = 0
  private var lastUpdate = Date.distantPast
  var busy: Bool { !batch.isEmpty || current != nil }
  var waitingOnDisk: Bool {
    if let current, current.preparing, current.size > Delta.legacyMax { return true }
    return total > Delta.legacyMax && (manifestID != nil || waitID != nil)
  }
  init(_ t: Transport) {
    link = t
    t.onFrame = { [weak self] type, b in
      do { try self?.handle(type, b) } catch { self?.link.end("接收失败，已丢弃未完成内容") }
    }
  }
  func enqueue(_ items: [Item], retry: Bool = false) {
    let idle = batch.isEmpty
    batch += items
    if idle {
      retried = retry
      begin()
    }
  }
  private func begin() {
    guard let item = batch.first else { return }
    hash = SHA256()
    memory = Data()
    manifest = Data()
    remaining = Data()
    reused = 0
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
        var meta = stat()
        originalModified = fstat(f.fileDescriptor, &meta) == 0 ? meta.st_mtimespec : nil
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
      let header = total.bytes + Data(item.name.utf8)
      if file != nil && link.deltaEnabled && (1_048_576...maxDeltaSize).contains(total) {
        let id = UUID()
        manifestID = id
        if total > Delta.legacyMax { status("正在核对已有内容") }
        link.send(7, header)
        later(45) { [weak self] in
          if self?.manifestID == id { self?.link.end("未收到分块清单") }
        }
      } else {
        link.send(item.name.isEmpty ? 2 : 1, header) { [weak self] in self?.chunk() }
      }
    } catch {
      batch.removeAll()
      status("请选普通文件或 512 KB 以内的文字")
      failed?()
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
        if reused > Delta.legacyMax { status("正在等待对方保存") }
        link.send(4, Data(hash.finalize()))
        // A compact reference may still require the receiver to copy GiBs on disk.
        let wait = 45 + max(0, reused - Delta.legacyMax) / (64 << 20)
        later(Double(wait)) { [weak self] in
          if self?.waitID == id { self?.link.end("未收到确认，请检查手机") }
        }
        return
      }
      let depth = link.fast == nil ? 1 : window
      while n < total && outstanding < depth {
        let len = min(Int(total - n), link.fast == nil ? 32768 : chunkSize)
        let data: Data
        var reference = false
        if let file {
          if !manifest.isEmpty {
            if remaining.isEmpty {
              let size = min(Int(total - n), Delta.blockFor(total))
              guard let raw = try file.read(upToCount: size), raw.count == size else {
                throw Fault.protocolError
              }
              remaining = raw
              reference = Delta.matches(manifest, offset: n, data: raw, total: total)
            }
            let take = reference ? remaining.count : min(remaining.count, len)
            data = Data(remaining.prefix(take))
            remaining.removeFirst(take)
          } else {
            data = try file.read(upToCount: len) ?? Data()
          }
        } else {
          data = memory.subdata(in: Int(n)..<(Int(n) + len))
        }
        guard !data.isEmpty else { throw Fault.protocolError }
        n += Int64(data.count)
        hash.update(data: data)
        progress("发送", n, total)
        outstanding += 1
        let packed = !reference && link.fast == nil ? BlockCodec.encode(data) : nil
        if reference { reused += Int64(data.count) }
        link.send(
          reference ? 9 : (packed == nil ? 3 : 6),
          reference ? UInt32(data.count).bytes : (packed ?? data)
        ) { [weak self] in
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
    case 1, 2, 7:
      guard current == nil, type != 7 || link.deltaEnabled else { throw Fault.protocolError }
      let incoming = try Incoming(
        type == 2, data, peer: type == 7 ? link.device.addressString : nil)
      if type == 7 && !(1_048_576...maxDeltaSize).contains(incoming.size) {
        throw Fault.protocolError
      }
      current = incoming
      if type == 7 {
        incoming.preparing = true
        if incoming.size > Delta.legacyMax { status("正在核对已有内容") }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
          let list = incoming.existingManifest { self == nil }
          DispatchQueue.main.async { [weak self] in
            guard let self, self.current === incoming else { return }
            incoming.preparing = false
            self.link.send(8, list)
          }
        }
      }
    case 8:
      guard manifestID != nil, data.count <= Delta.maxManifest, data.count % 32 == 0 else {
        throw Fault.protocolError
      }
      manifestID = nil
      manifest = data
      chunk()
    case 9:
      guard let c = current, !c.preparing else { throw Fault.protocolError }
      try c.reuse(data)
      progress("接收", c.count, c.size)
    case 3, 6:
      guard let c = current, !c.preparing else { throw Fault.protocolError }
      try c.append(type == 6 ? BlockCodec.decode(data) : data)
      progress("接收", c.count, c.size)
    case 4:
      guard let c = current, !c.preparing else { throw Fault.protocolError }
      let item = try c.finish(data)
      receivedReuse = c.resumed
      current = nil
      received(item)
      link.send(5, Data())
    case 5:
      guard waitID != nil, !batch.isEmpty, data.isEmpty else { throw Fault.protocolError }
      waitID = nil
      batch.removeFirst()
      retried = false
      if batch.isEmpty {
        status(
          reused == 0 ? "已发送" : String(format: "已发送 · 复用 %.2f MiB", Double(reused) / 1_048_576))
        sent?()
      } else {
        begin()
      }
    default: throw Fault.protocolError
    }
  }
}
