import AppKit

@MainActor
enum ShotCursor {
  // A single native pointer follows the hotspot without repainting the frozen
  // screen or drawing any part of the guide into exported pixels.
  static let aim: NSCursor = {
    let size = NSSize(width: 49, height: 49)
    let center = NSPoint(x: size.width / 2, y: size.height / 2)
    let image = NSImage(size: size, flipped: false) { _ in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.saveGState()
      defer { context.restoreGState() }
      context.translateBy(x: center.x, y: center.y)
      let colors = [0, 0.38, 0.19, 0].map {
        CGColor(srgbRed: 0.25, green: 0.82, blue: 1, alpha: $0)
      }
      if let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: colors as CFArray, locations: [0, 0.22, 0.55, 1]) {
        context.drawRadialGradient(glow, startCenter: .zero, startRadius: 3,
          endCenter: .zero, endRadius: 24, options: [])
      }
      let arm = CGMutablePath()
      arm.move(to: CGPoint(x: 4, y: 0))
      arm.addLine(to: CGPoint(x: 18, y: 0))
      context.setLineCap(.round)
      for (width, gray) in [(3.0, 0.0), (1.0, 1.0)] {
        context.setLineWidth(width)
        context.setStrokeColor(gray: gray, alpha: 1)
        for _ in 0..<4 {
          context.addPath(arm)
          context.strokePath()
          context.rotate(by: .pi / 2)
        }
      }
      return true
    }
    return NSCursor(image: image, hotSpot: center)
  }()
}
