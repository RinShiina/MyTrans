import Compression
import Foundation
import zlib

// Frame 6 contains a big-endian original size followed by one raw DEFLATE stream.
enum BlockCodec {
  static let limit = 32 * 1024
  enum Failure: Error { case malformed }

  static func encode(_ input: Data) -> Data? {
    guard (256...limit).contains(input.count) else { return nil }
    // The header counts toward the required 10% saving.
    let budget = input.count * 9 / 10
    var frame = Data(count: budget)
    let size = frame.withUnsafeMutableBytes { dst in
      dst.storeBytes(of: UInt32(input.count).bigEndian, as: UInt32.self)
      return input.withUnsafeBytes { src in
        compression_encode_buffer(
          dst.baseAddress!.advanced(by: 4).assumingMemoryBound(to: UInt8.self),
          budget - 4, src.baseAddress!.assumingMemoryBound(to: UInt8.self), src.count,
          nil, COMPRESSION_ZLIB)
      }
    }
    guard size > 0 else { return nil }
    frame.count = size + 4
    return frame
  }

  static func decode(_ frame: Data) throws -> Data {
    guard (5...limit).contains(frame.count) else { throw Failure.malformed }
    let size = frame.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
    guard (1...limit).contains(size) else { throw Failure.malformed }
    // One spare byte exposes overlong output instead of silently truncating it.
    var output = Data(count: size + 1)
    try output.withUnsafeMutableBytes { dst in
      try frame.withUnsafeBytes { src in
        // zlib exposes the exact input consumed, including a trailing-byte check.
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.malformed }
        defer { inflateEnd(&stream) }
        let source = src.baseAddress!.advanced(by: 4).assumingMemoryBound(to: UInt8.self)
        stream.next_in = UnsafeMutablePointer(mutating: source)
        stream.avail_in = uInt(src.count - 4)
        stream.next_out = dst.baseAddress!.assumingMemoryBound(to: UInt8.self)
        stream.avail_out = uInt(dst.count)
        guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.avail_in == 0,
          stream.avail_out == 1
        else { throw Failure.malformed }
      }
    }
    output.count = size
    return output
  }
}
