import Foundation

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let store = PartialStore(root: root)
defer { try? fm.removeItem(at: root) }
let header = Data("sample".utf8)
let key = store.key(peer: "a", header: header)
let other = store.key(peer: "b", header: header)
let block = PartialStore.block
func make(_ key: String, _ size: Int64) throws -> URL {
  let (url, f) = try store.start(key: key)
  try f.truncate(atOffset: UInt64(size))
  try f.close()
  return url
}
func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

let first = try make(key, 3 * block + 1)
let retry = try make(key, block)
precondition(store.previous(key: key, excluding: retry, size: 4 * block)?.1 == 3 * block)
precondition(store.previous(key: other, excluding: retry, size: 4 * block) == nil)
precondition(store.previous(key: key, excluding: retry, size: 2 * block) == nil)
let small = try make(other, block - 1)
let sentinel = root.appendingPathComponent("keep.txt")
try Data([1]).write(to: sentinel)
let symlink = root.appendingPathComponent(other + "." + UUID().uuidString + ".part")
try fm.createSymbolicLink(at: symlink, withDestinationURL: first)
store.prune()
precondition(exists(first) && !exists(retry) && !exists(small) && exists(symlink))
store.prune(completed: key)
precondition(!exists(first) && exists(sentinel))
let expired = try make(key, block)
try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90000)], ofItemAtPath: expired.path)
store.prune()
precondition(!exists(expired))
let files = try (0..<10).map { try make(store.key(peer: String($0), header: header), block) }
store.prune()
precondition(files.filter(exists).count == 8)
let oversized = try make(key, PartialStore.maxBytes + 1)
store.prune()
precondition(!exists(oversized) && exists(sentinel))
let video = try make(other, (2 << 30) + (1 << 20) + 13)
store.prune()
precondition(exists(video))
precondition(store.previous(key: other, excluding: retry, size: 10 << 30)?.1 == 2 << 30)
store.prune(completed: other)
precondition(!exists(video) && exists(sentinel))
print("Partial storage OK")
