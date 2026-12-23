import Foundation

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for url in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
    let data = try Data(contentsOf: url)
    switch url.pathExtension {
    case "raw":
        let frame = BlockCodec.encode(data)!
        precondition(frame.count <= data.count * 9 / 10)
        try frame.write(to: url.appendingPathExtension("swift"))
        let actual = try BlockCodec.decode(Data(contentsOf: url.appendingPathExtension("java")))
        precondition(actual == data)
    case "bad":
        precondition((try? BlockCodec.decode(data)) == nil, url.lastPathComponent)
    case "skip":
        precondition(BlockCodec.encode(data) == nil)
    default: break
    }
}
