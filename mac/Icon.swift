import AppKit

// Same 32-unit geometry and stroke as android/res/drawable/logo.xml.
func logo(_ side: Int) -> NSImage {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let ctx = NSGraphicsContext.current!.cgContext
  let unit = CGFloat(side) / 32
  ctx.scaleBy(x: unit, y: unit)
  ctx.translateBy(x: 0, y: 32)
  ctx.scaleBy(x: 1, y: -1)
  NSColor(srgbRed: 17 / 255, green: 99 / 255, blue: 232 / 255, alpha: 1).setFill()
  NSBezierPath(roundedRect: CGRect(x: 1, y: 1, width: 30, height: 30), xRadius: 7, yRadius: 7)
    .fill()
  ctx.translateBy(x: 16, y: 16)
  ctx.scaleBy(x: 0.76, y: 0.76)
  ctx.translateBy(x: -16, y: -16)
  NSColor.white.setStroke()
  let path = NSBezierPath()
  path.lineWidth = 2.7
  path.lineJoinStyle = .round
  path.lineCapStyle = .round
  for line in [
    [5, 11, 26, 11], [20, 5, 26, 11, 20, 17], [27, 21, 6, 21], [12, 15, 6, 21, 12, 27],
  ] {
    path.move(to: NSPoint(x: line[0], y: line[1]))
    for i in stride(from: 2, to: line.count, by: 2) {
      path.line(to: NSPoint(x: line[i], y: line[i + 1]))
    }
  }
  path.stroke()
  NSGraphicsContext.restoreGraphicsState()
  let image = NSImage(size: NSSize(width: side, height: side))
  image.addRepresentation(rep)
  return image
}
