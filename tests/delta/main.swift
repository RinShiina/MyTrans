import Foundation

let path = CommandLine.arguments[1]
let source = URL(fileURLWithPath: path)
let bytes = try Data(contentsOf: source)
let file = try FileHandle(forReadingFrom: source)
defer { try? file.close() }
let block = Delta.blockSize
let size = Int64(bytes.count)
try file.seek(toOffset: 7)
let manifest = try Delta.manifest(file, size: size)
let reference = try Data(contentsOf: source.appendingPathExtension("sha"))
precondition(manifest == reference)
let position = try file.offset()
precondition(position == 7)
for invalid in [-1, size + 1, Delta.maxSize + 1, Int64.max] {
  precondition((try? Delta.manifest(file, size: invalid)) == nil)
}
for offset in stride(from: 0, to: bytes.count, by: block) {
  var chunk = bytes[offset..<min(bytes.count, offset + block)]
  let off = Int64(offset)
  precondition(Delta.matches(manifest, offset: off, data: chunk))
  precondition(Delta.matches((Data([0]) + manifest).dropFirst(), offset: off, data: chunk))
  precondition(!Delta.matches(manifest, offset: off + 1, data: chunk))
  precondition(!Delta.matches(manifest.dropLast(), offset: off, data: chunk))
  precondition(!Delta.matches(manifest, offset: off, data: chunk.dropLast()))
  chunk[chunk.startIndex] ^= 0x80
  precondition(!Delta.matches(manifest, offset: off, data: chunk))
}
let first = bytes.prefix(block)
for offset in [Int64.min, -1, Delta.maxSize, Int64.max] {
  precondition(!Delta.matches(manifest, offset: offset, data: first))
}
precondition(!Delta.matches(manifest, offset: 0, data: Data()))
if bytes.count >= block {
  let last = Delta.maxSize - Int64(block)
  let maxList = Data(count: Int(last) / block * 32) + manifest.prefix(32)
  precondition(Delta.matches(maxList, offset: last, data: first))
  precondition(!Delta.matches(maxList + Data(count: 32), offset: last, data: first))
}
