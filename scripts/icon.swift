import AppKit

// Render the lightning mark at native resolution for each macOS icon slot.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for dimension in [16, 32, 128, 256, 512] {
  for multiplier in [1, 2] {
    let n = dimension * multiplier
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(n) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
      NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 190, yRadius: 190)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 22 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
    shadow.set()
    color(18, 83, 159).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(15, 201, 187), color(6, 128, 196), color(29, 52, 146)])!.draw(
      in: tile, angle: -65)
    tile.lineWidth = 4
    NSColor.white.withAlphaComponent(0.3).setStroke()
    tile.stroke()
    let wing = NSBezierPath()
    wing.move(to: NSPoint(x: 266, y: 476))
    wing.line(to: NSPoint(x: 518, y: 777))
    wing.curve(
      to: NSPoint(x: 569, y: 801), controlPoint1: NSPoint(x: 530, y: 793),
      controlPoint2: NSPoint(x: 549, y: 801))
    wing.line(to: NSPoint(x: 776, y: 801))
    wing.line(to: NSPoint(x: 556, y: 568))
    wing.line(to: NSPoint(x: 749, y: 568))
    wing.line(to: NSPoint(x: 350, y: 207))
    wing.curve(
      to: NSPoint(x: 321, y: 228), controlPoint1: NSPoint(x: 334, y: 192),
      controlPoint2: NSPoint(x: 311, y: 207))
    wing.line(to: NSPoint(x: 451, y: 444))
    wing.line(to: NSPoint(x: 279, y: 444))
    wing.curve(
      to: NSPoint(x: 266, y: 476), controlPoint1: NSPoint(x: 260, y: 444),
      controlPoint2: NSPoint(x: 254, y: 461))
    wing.close()
    NSGradient(starting: NSColor.white, ending: color(172, 247, 255))!.draw(in: wing, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    let suffix = multiplier == 2 ? "@2x" : ""
    let name = "icon_\(dimension)x\(dimension)\(suffix).png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appending(path: name))
  }
}
