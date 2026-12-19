import AppKit

extension Strings {
  static let sampleColor = "取色"
  static let lockColor = "单击锁定原图颜色"
  static let copyColor = "复制色值"
  static let copiedColor = "已复制"
  static let colorFailure = "取色失败"
  static let moveColorBar = "移动工具栏到另一侧"
  static let exitColor = "退出取色"
  static let redactShot = "本地脱敏"
  static let placeNumber = "单击添加序号"
  static let copyColorFailure = "复制失败"
  static let numberSize = "序号大小"
}

struct ShotColor: Sendable {
  let tile: CGImage
  let hex: String
  let rgb: String

  // AppKit pixels start at bottom left. CGImage crop rows start at the top.
  static func sample(_ source: CGImage, at pixel: CGPoint, masks: [CGRect] = []) -> ShotColor? {
    let x = Int(floor(pixel.x)), y = source.height - 1 - Int(floor(pixel.y))
    guard (0..<source.width).contains(x), (0..<source.height).contains(y),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(data: nil, width: 11, height: 11, bitsPerComponent: 8,
        bytesPerRow: 44, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          | CGBitmapInfo.byteOrder32Big.rawValue)
    else { return nil }
    let area = CGRect(x: x - 5, y: y - 5, width: 11, height: 11)
    let part = area.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
    guard let patch = source.cropping(to: part) else { return nil }
    ctx.interpolationQuality = .none
    ctx.draw(patch, in: CGRect(x: part.minX - area.minX, y: area.maxY - part.maxY,
      width: part.width, height: part.height))
    ctx.setFillColor(gray: 0, alpha: 1)
    for mask in masks {
      ctx.fill(mask.offsetBy(dx: 5 - CGFloat(x), dy: 5 - floor(pixel.y)))
    }
    guard let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self),
      let tile = ctx.makeImage() else { return nil }
    let center = 4 * 60
    let alpha = max(1, Int(bytes[center + 3]))
    let c = (0..<3).map { min(255, (Int(bytes[center + $0]) * 255 + alpha / 2) / alpha) }
    return ShotColor(tile: tile, hex: String(format: "#%02X%02X%02X", c[0], c[1], c[2]),
      rgb: "rgb(\(c[0]), \(c[1]), \(c[2]))")
  }

  static func placement(at p: CGPoint, bounds: CGRect, bar: CGRect) -> CGRect? {
    let area = bounds.insetBy(dx: 6, dy: 6)
    for side: CGFloat in [132, 88, 55] {
      let x = min(area.maxX - side, max(area.minX, p.x - side / 2))
      let y = min(area.maxY - side, max(area.minY, p.y - side / 2))
      for a in [p.x + 22, p.x - side - 22, x, area.minX, area.maxX - side] {
        for b in [y, p.y + 22, p.y - side - 22, area.minY, area.maxY - side] {
          let r = CGRect(x: a, y: b, width: side, height: side)
          if area.contains(r), !bar.intersects(r), !r.insetBy(dx: -16, dy: -16).contains(p) { return r }
        }
      }
    }
    return nil
  }

  func draw(in ctx: CGContext, frame: CGRect) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.interpolationQuality = .none
    ctx.setFillColor(gray: 0.2, alpha: 1)
    ctx.fill(frame)
    ctx.draw(tile, in: frame)
    let unit = frame.width / 11
    let center = frame.insetBy(dx: unit * 5, dy: unit * 5)
    for gray: CGFloat in [0, 1] {
      ctx.setStrokeColor(gray: gray, alpha: 1)
      ctx.setLineWidth(gray == 0 ? 3 : 1)
      ctx.stroke(frame)
      ctx.stroke(center)
      for angle in 0..<4 {
        ctx.saveGState()
        ctx.translateBy(x: frame.midX, y: frame.midY)
        ctx.rotate(by: CGFloat(angle) * .pi / 2)
        ctx.move(to: CGPoint(x: unit / 2, y: 0))
        ctx.addLine(to: CGPoint(x: unit * 2, y: 0))
        ctx.strokePath()
        ctx.restoreGState()
      }
    }
  }
}
