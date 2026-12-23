import CryptoKit
import Darwin
import Foundation

enum Delta {
  static let blockSize = 256 * 1024
  static let maxSize: Int64 = 4 << 30
  private static let digestSize = 32
  private static let maxManifest = Int(maxSize) / blockSize * digestSize

  // Each entry hashes the actual bytes of one block, without padding the tail.
  // Positional reads leave the caller's file offset untouched.
  static func manifest(_ file: FileHandle, size: Int64) throws -> Data {
    guard (0...maxSize).contains(size) else { throw CocoaError(.fileReadTooLarge) }
    if size == 0 { return Data() }
    let fd = file.fileDescriptor
    var result = Data(capacity: (Int(size) + blockSize - 1) / blockSize * digestSize)
    var buffer = Data(count: blockSize)
    for offset in stride(from: 0, to: Int(size), by: blockSize) {
      let count = min(blockSize, Int(size) - offset)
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

  static func matches(_ manifest: Data, offset: Int64, data: Data) -> Bool {
    guard (0..<maxSize).contains(offset), Int(offset) % blockSize == 0,
      (1...blockSize).contains(data.count), manifest.count <= maxManifest,
      manifest.count % digestSize == 0
    else { return false }
    let start = Int(offset) / blockSize * digestSize
    guard start + digestSize <= manifest.count,
      data.count == blockSize || start + digestSize == manifest.count
    else { return false }
    let index = manifest.startIndex + start
    return manifest[index..<(index + digestSize)].elementsEqual(SHA256.hash(data: data))
  }
}
