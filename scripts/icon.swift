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
    NSGradient(colors: [color(69, 224, 246), color(19, 138, 232), color(58, 50, 185)])!.draw(
      in: tile, angle: -65)
    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    let wave = NSBezierPath()
    wave.move(to: NSPoint(x: 60, y: 270))
    wave.curve(
      to: NSPoint(x: 960, y: 860), controlPoint1: NSPoint(x: 490, y: 810),
      controlPoint2: NSPoint(x: 570, y: 380))
    wave.line(to: NSPoint(x: 960, y: 60))
    wave.line(to: NSPoint(x: 60, y: 60))
    wave.close()
    NSGradient(
      starting: color(108, 235, 255).withAlphaComponent(0.7),
      ending: color(55, 39, 204).withAlphaComponent(0.45))!.draw(in: wave, angle: -65)
    NSColor.white.withAlphaComponent(0.22).setStroke()
    wave.lineWidth = 5
    wave.stroke()
    let lens = NSBezierPath(ovalIn: NSRect(x: -92, y: 477, width: 1140, height: 651))
    NSGradient(starting: .clear, ending: NSColor.white.withAlphaComponent(0.4))!.draw(
      in: lens, angle: 78)
    NSGraphicsContext.restoreGraphicsState()
    tile.lineWidth = 9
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
    NSGraphicsContext.saveGraphicsState()
    shadow.shadowColor = color(16, 30, 130).withAlphaComponent(0.38)
    shadow.shadowBlurRadius = 32 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -17 * scale)
    shadow.set()
    color(184, 228, 255).setFill()
    wing.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [.white, color(234, 254, 255), color(165, 232, 255)])!.draw(
      in: wing, angle: -70)
    NSColor.white.withAlphaComponent(0.9).setStroke()
    wing.lineJoinStyle = .round
    wing.lineWidth = 7
    wing.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let suffix = multiplier == 2 ? "@2x" : ""
    let name = "icon_\(dimension)x\(dimension)\(suffix).png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appending(path: name))
  }
}
