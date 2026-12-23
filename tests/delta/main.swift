import Foundation

let path = CommandLine.arguments[1]
let source = URL(fileURLWithPath: path)
if CommandLine.arguments.count == 3 {
  let sparse = try FileHandle(forReadingFrom: source)
  let total = Int64(try sparse.seekToEnd())
  let cancelled = try Delta.manifest(sparse, size: Delta.legacyMax, total: total) { true }
  precondition(cancelled.isEmpty)
  let list = try Delta.manifest(sparse, size: Delta.legacyMax, total: total)
  let expected = try Data(contentsOf: source.appendingPathExtension("sha"))
  precondition(list == expected)
  try sparse.close()
  exit(0)
}
let bytes = try Data(contentsOf: source)
let file = try FileHandle(forReadingFrom: source)
defer { try? file.close() }
let block = Delta.blockSize
let size = Int64(bytes.count)
try file.seek(toOffset: 7)
func matches(_ list: Data, offset: Int64, data: Data) -> Bool {
  Delta.matches(list, offset: offset, data: data, total: size)
}
let manifest = try Delta.manifest(file, size: size, total: size)
let reference = try Data(contentsOf: source.appendingPathExtension("sha"))
precondition(manifest == reference)
let position = try file.offset()
precondition(position == 7)
for invalid in [-1, size + 1, Delta.maxSize + 1, Int64.max] {
  precondition((try? Delta.manifest(file, size: invalid, total: invalid)) == nil)
}
for offset in stride(from: 0, to: bytes.count, by: block) {
  var chunk = bytes[offset..<min(bytes.count, offset + block)]
  let off = Int64(offset)
  precondition(matches(manifest, offset: off, data: chunk))
  precondition(matches((Data([0]) + manifest).dropFirst(), offset: off, data: chunk))
  precondition(!matches(manifest, offset: off + 1, data: chunk))
  precondition(!matches(manifest.dropLast(), offset: off, data: chunk))
  precondition(!matches(manifest, offset: off, data: chunk.dropLast()))
  chunk[chunk.startIndex] ^= 0x80
  precondition(!matches(manifest, offset: off, data: chunk))
}
let first = bytes.prefix(block)
for offset in [Int64.min, -1, Delta.maxSize, Int64.max] {
  precondition(!matches(manifest, offset: offset, data: first))
}
precondition(!matches(manifest, offset: 0, data: Data()))
if size == 0 {
  let large = try FileHandle(forUpdating: source)
  for power in 0...4 {
    let total = Delta.legacyMax << power
    let length = block << power
    precondition(Delta.blockFor(total) == length)
    if power > 0 { precondition(Delta.blockFor(total / 2 + 1) == length) }
    try large.truncate(atOffset: UInt64(length))
    let digest = try Delta.manifest(large, size: Int64(length), total: total)
    precondition(digest.count == 32)
    let tail = total - Int64(length)
    let data = Data(count: length)
    let full = Data(count: Delta.maxManifest - 32) + digest
    precondition(Delta.matches(full, offset: tail, data: data, total: total))
    precondition(!Delta.matches(full + digest, offset: tail, data: data, total: total))
    precondition(!Delta.matches(full, offset: tail + 1, data: data, total: total))
  }
  try large.truncate(atOffset: 0)
  try large.close()
}
