for n in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let rep = logo(n * scale).representations.first as! NSBitmapImageRep
    let name = "icon_\(n)x\(n)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: ".build/MyTrans.iconset/" + name))
  }
}
