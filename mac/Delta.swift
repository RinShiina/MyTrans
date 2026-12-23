import CryptoKit
import Darwin
import Foundation

enum Delta {
  static let blockSize = 256 * 1024
  static let legacyMax: Int64 = 1 << 30
  static let maxSize: Int64 = 16 << 30
  static let maxManifest = 128 * 1024
  private static let digestSize = 32

  // Derive the logical block from the announced full size, even for a short
  // partial file. Keep at most 4096 digests and the original 256 KiB wire limit.
  static func blockFor(_ total: Int64) -> Int {
    var block = blockSize
    while total > Int64(block * (maxManifest / digestSize)) && block < 4 << 20 { block *= 2 }
    return block
  }

  // Positional reads leave the caller's file offset untouched. Stop before
  // the sender's manifest timeout on slow storage and reuse the scanned prefix.
  static func manifest(_ file: FileHandle, size: Int64, total: Int64,
                       cancelled: () -> Bool = { false }) throws -> Data {
    guard total >= 0, total <= maxSize, size >= 0, size <= total else {
      throw CocoaError(.fileReadTooLarge)
    }
    if size == 0 { return Data() }
    let block = blockFor(total)
    let deadline = ProcessInfo.processInfo.systemUptime + 30
    let fd = file.fileDescriptor
    var result = Data(capacity: (Int(size) + block - 1) / block * digestSize)
    var buffer = Data(count: block)
    for offset in stride(from: 0, to: Int(size), by: block) {
      if cancelled() || ProcessInfo.processInfo.systemUptime >= deadline { break }
      let count = min(block, Int(size) - offset)
      try buffer.withUnsafeMutableBytes { dst in
        var done = 0
        while done < count {
          let n = pread(fd, dst.baseAddress! + done, count - done, off_t(offset + done))
          if n < 0 && errno == EINTR { continue }
          guard n > 0 else { throw CocoaError(.fileReadUnknown) }
          done += n
        }
      }
      result.append(contentsOf: SHA256.hash(data: buffer.prefix(count)))
    }
    return result
  }

  static func matches(_ manifest: Data, offset: Int64, data: Data, total: Int64) -> Bool {
    let block = blockFor(total)
    guard total <= maxSize, offset >= 0, offset < total, Int(offset) % block == 0,
      data.count == min(block, Int(total - offset)), manifest.count <= maxManifest,
      manifest.count % digestSize == 0
    else { return false }
    let start = Int(offset) / block * digestSize
    guard start + digestSize <= manifest.count else { return false }
    let index = manifest.startIndex + start
    return manifest[index..<(index + digestSize)].elementsEqual(SHA256.hash(data: data))
  }
}
