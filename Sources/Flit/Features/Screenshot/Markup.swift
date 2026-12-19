import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MarkTool: Int, CaseIterable, Sendable {
  case pen, arrow, rectangle, ellipse, text, number, mosaic, cover
  var symbol: String {
    [
      "pencil.tip", "arrow.up.right", "rectangle", "circle", "textformat", "1.circle", "square.grid.3x3.fill",
      "rectangle.fill",
    ][rawValue]
  }
}

struct Mark: Sendable {
  var tool: MarkTool
  var points: [CGPoint]
  var ink: CGColor
  var width: CGFloat
  var text = ""

  var number = 1

  // Bottom-left image pixels, matching SelectionView.crop. One operation per batch.
  var masks: [CGRect] = []

  var opaqueRegions: [CGRect] {
    guard tool == .cover, let a = points.first, let b = points.last else { return [] }
    return [CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized.integral] + masks
  }

  func draw(in ctx: CGContext, image: ShotImage) {
    guard let first = points.first, let last = points.last else { return }
    let rect = CGRect(
      x: min(first.x, last.x), y: min(first.y, last.y),
      width: abs(last.x - first.x), height: abs(last.y - first.y))
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(ink)
    ctx.setFillColor(ink)
    switch tool {
    case .pen:
      ctx.move(to: first)
      for p in points { ctx.addLine(to: p) }
      ctx.strokePath()
    case .arrow:
      let angle = atan2(last.y - first.y, last.x - first.x)
      let length = min(5 * width, hypot(rect.width, rect.height) * 0.45)
      ctx.move(to: first)
      ctx.addLine(to: last)
      for delta in [-0.52, 0.52] {
        ctx.move(to: last)
        ctx.addLine(
          to: CGPoint(
            x: last.x - length * cos(angle + delta), y: last.y - length * sin(angle + delta)))
      }
      ctx.strokePath()
    case .rectangle: ctx.stroke(rect)
    case .ellipse: ctx.strokeEllipse(in: rect)
    case .cover:
      ctx.setFillColor(CGColor(gray: 0, alpha: 1))
      ctx.fill(rect.integral)
      for mask in masks { ctx.fill(mask.integral) }
    case .number:
      let radius = width * 3
      let rgb = ink.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent,
        options: nil)?.components ?? [0, 0, 0]
      let light = 0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2] > 0.55
      let contrast = CGColor(gray: light ? 0 : 1, alpha: 1)
      let disk = CGRect(x: first.x - radius, y: first.y - radius, width: 2 * radius, height: 2 * radius)
      ctx.fillEllipse(in: disk)
      ctx.setStrokeColor(contrast)
      ctx.setLineWidth(radius / 12)
      ctx.strokeEllipse(in: disk)
      let label = String(number)
      let size = radius * min(1.28, 2.55 / CGFloat(label.count))
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): contrast,
      ]))
      let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      ctx.textMatrix = .identity
      ctx.textPosition = CGPoint(x: first.x - box.midX, y: first.y - box.midY)
      CTLineDraw(line, ctx)
    case .mosaic:
      ctx.clip(to: rect.integral)
      ctx.interpolationQuality = .none
      ctx.draw(image.tiles, in: image.bounds)
    case .text:
      let font = CTFontCreateWithName("Helvetica-Bold" as CFString, width * 6, nil)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: text,
          attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
          ]))
      ctx.textMatrix = .identity
      ctx.textPosition = first
      CTLineDraw(line, ctx)
    }
  }
}

struct MarkHistory {
  private(set) var marks: [Mark] = [] { didSet { revision = UUID() } }
  private(set) var revision = UUID()
  private(set) var undone: [Mark] = []
  mutating func add(_ mark: Mark) {
    var mark = mark
    if mark.tool == .number {
      mark.number = (marks.last { $0.tool == .number }?.number ?? 0) + 1
    }
    marks.append(mark)
    undone.removeAll()
  }
  mutating func redact(_ regions: [CGRect], within crop: CGRect) {
    let boxes = regions.map { $0.intersection(crop) }.filter { !$0.isEmpty }
    guard let first = boxes.first else { return }
    add(Mark(tool: .cover, points: [first.origin, CGPoint(x: first.maxX, y: first.maxY)],
      ink: CGColor(gray: 0, alpha: 1), width: 1, masks: Array(boxes.dropFirst())))
  }
  mutating func undo() { if let mark = marks.popLast() { undone.append(mark) } }
  mutating func redo() { if let mark = undone.popLast() { marks.append(mark) } }
}

struct ShotImage: Sendable {
  let original: CGImage
  let tiles: CGImage
  var bounds: CGRect { CGRect(x: 0, y: 0, width: original.width, height: original.height) }

  static func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileReadCorruptFile) }
    return context
  }

  init(_ image: CGImage) throws {
    original = image
    let ctx = try Self.bitmap(max(1, image.width / 18), max(1, image.height / 18))
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    guard let tiny = ctx.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
    tiles = tiny
  }

  static func load(_ url: URL) throws -> ShotImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= 64_000_000 / height,
      let image = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return try ShotImage(image)
  }

  // A later mosaic redraws original tiles. Always composite solid masks last.
  func annotate(_ marks: [Mark], in ctx: CGContext, draft: Mark? = nil) {
    for mark in marks where mark.tool != .cover { mark.draw(in: ctx, image: self) }
    draft?.draw(in: ctx, image: self)
    for mark in marks where mark.tool == .cover { mark.draw(in: ctx, image: self) }
  }

  func draw(_ marks: [Mark], in ctx: CGContext) {
    ctx.draw(original, in: bounds)
    annotate(marks, in: ctx)
  }

  func flattened(_ marks: [Mark], selection: CGRect? = nil) throws -> CGImage {
    let crop = (selection ?? bounds).integral.intersection(bounds)
    guard !crop.isEmpty else { throw CocoaError(.fileWriteUnknown) }
    let ctx = try Self.bitmap(Int(crop.width), Int(crop.height))
    ctx.translateBy(x: -crop.minX, y: -crop.minY)
    draw(marks, in: ctx)
    guard let output = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    return output
  }

  func png(_ marks: [Mark], selection: CGRect? = nil) throws -> Data {
    try Self.encodePNG(flattened(marks, selection: selection))
  }

  static func encodePNG(_ output: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        data, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, output, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
  }
}
