import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Flit

@Test func shotPixelSampling() throws {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let ctx = try #require(CGContext(data: nil, width: 120, height: 90, bitsPerComponent: 8,
    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  ctx.setFillColor(gray: 1, alpha: 1)
  ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
  ctx.setFillColor(red: 1, green: 0.2, blue: 0, alpha: 1)
  for p in [CGPoint.zero, CGPoint(x: 119, y: 89), CGPoint(x: 86, y: 26)] {
    ctx.fill(CGRect(origin: p, size: CGSize(width: 1, height: 1)))
  }
  let image = try ShotImage(#require(ctx.makeImage()))
  for p in [CGPoint.zero, CGPoint(x: 119, y: 89), CGPoint(x: 86.99, y: 26.1)] {
    let color = try #require(ShotColor.sample(image.original, at: p))
    #expect(color.hex == "#FF3300" && color.rgb == "rgb(255, 51, 0)")
    #expect(ShotColor.sample(color.tile, at: CGPoint(x: 5, y: 5))?.hex == color.hex)
  }
  #expect(ShotColor.sample(image.original, at: CGPoint(x: 86, y: 63))?.hex == "#FFFFFF")
  let crop = CGRect(x: 20, y: 10, width: 80, height: 60)
  var history = MarkHistory()
  let mark = Mark(tool: .number, points: [CGPoint(x: 50, y: 40)],
    ink: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), width: 5)
  history.add(mark)
  history.add(mark)
  history.undo()
  history.add(mark)
  #expect(history.marks.map(\.number) == [1, 2] && history.undone.isEmpty)
  history.redact([CGRect(x: 18, y: 8, width: 8, height: 8),
    CGRect(x: 85, y: 25, width: 4, height: 4)], within: crop)
  history.undo()
  #expect(history.marks.count == 2)
  history.redo()
  let png = try image.png(history.marks, selection: crop)
  let src = try #require(CGImageSourceCreateWithData(png as CFData, nil))
  let out = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
  #expect(out.width == 80 && out.height == 60)
  #expect(ShotColor.sample(out, at: .zero)?.hex == "#000000")
  #expect(ShotColor.sample(out, at: CGPoint(x: 66, y: 16))?.hex == "#000000")
  #expect(ShotColor.sample(out, at: CGPoint(x: 19, y: 30))?.hex == "#FF0000")
  for x in [1, 160, 319] {
    let p = CGPoint(x: x, y: 120)
    let bar = CGRect(x: 8, y: 8, width: 304, height: 84)
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
    let lens = try #require(ShotColor.placement(at: p, bounds: bounds, bar: bar))
    #expect(bounds.contains(lens) && !lens.contains(p) && !lens.intersects(bar))
  }
}
