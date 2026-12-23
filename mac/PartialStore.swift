import CryptoKit
import Foundation

// Only incomplete file frames are cached. No clipboard data or plaintext device IDs.
struct PartialStore {
  let root: URL
  private let fm = FileManager.default
  static let shared = PartialStore(
    root: FileManager.default.urls(
      for: .cachesDirectory,
      in: .userDomainMask)[0].appendingPathComponent(
        "local.mytrans.desktop/partial-v1", isDirectory: true))
  static let maxBytes = Delta.maxSize
  static let block = Int64(Delta.blockSize)

  func key(peer: String, header: Data) -> String {
    let hash = SHA256.hash(data: Data(peer.utf8) + Data([0]) + header)
    return hash.map { String(format: "%02x", $0) }.joined()
  }

  func start(key: String) throws -> (URL, FileHandle) {
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let path = root.appendingPathComponent(key + "." + UUID().uuidString + ".part")
    let fd = open(path.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    return (path, FileHandle(fileDescriptor: fd, closeOnDealloc: true))
  }

  func previous(key: String, excluding current: URL, size: Int64) -> (FileHandle, Int64)? {
    for e in entries() where e.key == key && e.url.lastPathComponent != current.lastPathComponent && e.size <= size {
      let fd = open(e.url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
      guard fd >= 0 else { continue }
      let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      var meta = stat()
      guard fstat(fd, &meta) == 0, meta.st_size == e.size, (meta.st_mode & S_IFMT) == S_IFREG else {
        continue
      }
      let block = Int64(Delta.blockFor(size))
      let length = e.size / block * block
      if length > 0 { return (f, length) }
    }
    return nil
  }

  private struct Entry {
    let url: URL
    let key: String
    let date: Date
    let size: Int64
  }

  private func entries() -> [Entry] {
    let keys: Set<URLResourceKey> = [
      .contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]
    let files =
      (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
    return files.compactMap { path -> Entry? in
      let parts = path.lastPathComponent.split(separator: ".")
      guard parts.count == 3, parts[0].count == 64, parts[0].allSatisfy(\.isHexDigit),
        UUID(uuidString: String(parts[1])) != nil, parts[2] == "part",
        let v = try? path.resourceValues(forKeys: keys), v.isRegularFile == true,
        v.isSymbolicLink != true,
        let date = v.contentModificationDate, let size = v.fileSize
      else { return nil }
      return Entry(url: path, key: String(parts[0]), date: date, size: Int64(size))
    }.sorted { $0.size > $1.size }
  }

  // Called between transfers. A second interruption must not lose a longer prefix.
  func prune(completed key: String? = nil) {
    var keep = [Entry]()
    var seen = Set<String>()
    for e in entries() {
      if e.key == key || e.size < Self.block || e.size > Self.maxBytes
        || e.date.timeIntervalSinceNow < -86400 || !seen.insert(e.key).inserted
      {
        try? fm.removeItem(at: e.url)
      } else {
        keep.append(e)
      }
    }
    var left = Self.maxBytes
    for (i, e) in keep.sorted(by: { $0.date > $1.date }).enumerated() {
      if i >= 8 || e.size > left { try? fm.removeItem(at: e.url) } else { left -= e.size }
    }
  }
}
