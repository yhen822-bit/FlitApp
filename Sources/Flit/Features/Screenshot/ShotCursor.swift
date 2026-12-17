import AppKit

@MainActor
enum ShotCursor {
  static func resize(_ handle: SelectionHandle) -> NSCursor {
    if #available(macOS 15, *) {
      let position: NSCursor.FrameResizePosition = switch handle {
      case .topLeft: .topLeft
      case .top: .top
      case .topRight: .topRight
      case .right: .right
      case .bottomRight: .bottomRight
      case .bottom: .bottom
      case .bottomLeft: .bottomLeft
      case .left: .left
      }
      return .frameResize(position: position, directions: .all)
    }
    switch handle {
    case .top, .bottom: return .resizeUpDown
    case .left, .right: return .resizeLeftRight
    case .topLeft, .bottomRight: return descending
    case .topRight, .bottomLeft: return ascending
    }
  }

  // macOS 14 has no public diagonal frame resize cursors.
  private static let ascending = diagonal(ascending: true)
  private static let descending = diagonal(ascending: false)

  private static func diagonal(ascending: Bool) -> NSCursor {
    let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
      ctx.saveGState()
      defer { ctx.restoreGState() }
      ctx.translateBy(x: 10, y: 10)
      if !ascending { ctx.scaleBy(x: 1, y: -1) }
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      for (width, shade) in [(4.0, 1.0), (2.0, 0.0)] {
        ctx.setLineWidth(width)
        ctx.setStrokeColor(gray: shade, alpha: 1)
        ctx.move(to: CGPoint(x: -7, y: -7))
        ctx.addLine(to: CGPoint(x: 7, y: 7))
        for _ in 0..<2 {
          ctx.move(to: CGPoint(x: 1, y: 7))
          ctx.addLine(to: CGPoint(x: 7, y: 7))
          ctx.addLine(to: CGPoint(x: 7, y: 1))
          ctx.rotate(by: .pi)
        }
        ctx.strokePath()
      }
      return true
    }
    return NSCursor(image: image, hotSpot: NSPoint(x: 10, y: 10))
  }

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
