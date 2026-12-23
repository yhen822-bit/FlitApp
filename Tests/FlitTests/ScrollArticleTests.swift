import CoreText
import Foundation
import Testing
@testable import Flit

// A white article as a page shows it: a title, section headings, paragraphs of wrapped
// long and short lines, bullet lists and the gaps between them. Always cropped from one
// raster, so the truth never depends on the matcher.
struct ArticlePage {
  enum Layout { case dense, spacious, repeated, marginMarks }
  let image: CGImage
  let scale: Int
  let pageHeight: Int
  static let width = 640

  init(scale: Int = 2, layout: Layout = .dense, sections: Int = 8) throws {
    self.scale = scale
    let extent = 9_000
    let c = try ShotImage.bitmap(Self.width * scale, extent * scale)
    c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: Self.width, height: extent))
    c.setFillColor(red: 0.13, green: 0.13, blue: 0.15, alpha: 1)
    func font(_ size: CGFloat, bold: Bool = false) -> CTFont {
      CTFontCreateWithName(bold ? "PingFangSC-Semibold" as CFString : "PingFangSC-Regular" as CFString, size, nil)
    }
    let sentences = [
      "清晨的山谷里雾气缓慢上升，观测员需要在日出前完成仪器校准，并记录当天的第一组数据，之后再逐项核对一遍。",
      "午后云层抬高，能见度明显好转。",
      "数据表里的每一列对应一个传感器，缺失值用短横线表示，补测结果单独标注，不与原始记录混写，方便日后复核。",
      "如果仪器在夜间断电，重启之后要重新对时，并检查存储卡是否已经写满。",
      "山路在雨后容易塌方，出发前务必查看沿途各站的天气摘要，并把备用路线写在记录本的最后一页。",
    ]
    let items = ["检查电池电量与备用电源。", "校准风向标零位，记录室温。", "短项。"]
    let spacious = layout == .spacious
    let gap: CGFloat = spacious ? 90 : 20
    var y = CGFloat(extent - 60)
    var line = 0
    func text(_ value: String, _ size: CGFloat, bold: Bool = false, x: CGFloat = 48, spacing: CGFloat) {
      let attributed = NSAttributedString(string: value, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font(size, bold: bold),
      ])
      let setter = CTFramesetterCreateWithAttributedString(attributed)
      let path = CGPath(rect: CGRect(x: 0, y: 0, width: CGFloat(Self.width) - x - 48, height: 400), transform: nil)
      let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
      for drawn in CTFrameGetLines(frame) as! [CTLine] {
        c.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(drawn, c)
        if layout == .marginMarks {
          // A mark in the margin whose place never repeats: the edges stay unique
          // while the body repeats.
          c.fill(CGRect(x: 6, y: y - 3 + CGFloat((line * 7) % 22), width: 6, height: 3))
        }
        y -= 30
        line += 1
      }
      y -= spacing
    }
    text("山地气象观测手册（合成样例）", 30, bold: true, spacing: spacious ? 60 : 24)
    for section in 0..<sections {
      // As on a web page, a heading is preceded by a wide gap.
      y -= spacious ? 110 : 52
      text("第\(section + 1)节 · \(["观测准备", "仪器校准", "数据记录", "异常处理", "交接班", "季节维护", "档案整理", "复核"][section % 8])", 22, bold: true,
        spacing: spacious ? 50 : 16)
      for paragraph in 0..<(layout == .repeated || layout == .marginMarks ? 24 : 4) {
        if layout == .repeated || layout == .marginMarks {
          text("重复的表格行　项目名称　数量　单价　备注　合计　审核　签字　日期　状态", 17, spacing: 12)
        } else {
          text(sentences[(section * 4 + paragraph) % sentences.count] + "〔\(String(format: "%04d", line))〕", 17, spacing: gap)
        }
      }
      if layout != .repeated && layout != .marginMarks {
        for item in items { text("•  第\(section + 1)节：" + item, 17, x: 64, spacing: 8) }
        y -= gap
      }
    }
    pageHeight = Int(CGFloat(extent) - y) + 200
    image = try #require(c.makeImage())
  }

  func crop(_ offset: Int, height: Int) throws -> CGImage {
    try #require(image.cropping(to: CGRect(x: 0, y: offset, width: Self.width * scale, height: height)))
  }

  // The result against the page it was cut from, in pieces that each fit one frame.
  func matches(_ result: CGImage) throws -> Bool {
    let width = Self.width * scale
    for top in stride(from: 0, to: pageHeight, by: 3_000) {
      let rows = min(3_000, pageHeight - top)
      let piece = try #require(result.cropping(to: CGRect(x: 0, y: top, width: width, height: rows)))
      let expected = try #require(image.cropping(to: CGRect(x: 0, y: top, width: width, height: rows)))
      if try ScrollFrame(piece) != ScrollFrame(expected) { return false }
    }
    return true
  }

  // Scrolls the way Flit does: a 360 point step at most, two fifths of the selection
  // at least, until the page ends, then one more frame of the same view.
  // `drawn` is what the screen does to a frame on its way to the capture.
  func stitch(selection: CGFloat, pixelLimit: Int = 32_000_000, drawn: (CGImage) throws -> CGImage = { $0 }) throws -> (ScrollStitch, [Int]) {
    let height = Int(selection) * scale
    let step = min(360, selection * 0.4) * CGFloat(scale)
    var stitch = ScrollStitch(try ScrollFrame(drawn(crop(0, height: height))), pixelLimit: pixelLimit)
    var offsets = [0]
    var offset = 0
    func append(_ at: Int) throws -> Bool { try stitch.append(try ScrollFrame(drawn(crop(at, height: height)))) }
    while offset + Int(step) < pageHeight - height {
      offset += Int(step)
      #expect(try append(offset))
      offsets.append(offset)
    }
    #expect(try append(pageHeight - height))
    offsets.append(pageHeight - height)
    #expect(try !append(pageHeight - height))
    return (stitch, offsets)
  }
}

@Test func scrollArticleStitchesAtAnySelectionHeight() throws {
  let page = try ArticlePage()
  for selection in [300, 500, 728] {
    let (stitch, offsets) = try page.stitch(selection: CGFloat(selection))
    #expect(offsets.count > 6)
    #expect(stitch.height == page.pageHeight)
    #expect(try page.matches(stitch.result().original))
  }
}

@Test func scrollSpaciousArticleIsNotRejectedForBlankWindows() throws {
  let page = try ArticlePage(layout: .spacious)
  for selection in [500, 728] {
    let (stitch, _) = try page.stitch(selection: CGFloat(selection))
    #expect(stitch.height == page.pageHeight)
    #expect(try page.matches(stitch.result().original))
  }
}

@Test func scrollRepeatedBodyWithUniqueEdgesIsNotAnEdgeConflict() throws {
  // The body repeats every 42 points while a mark in the margins does not: the whole
  // overlap matches at the true offset alone, and only the body matches at its aliases.
  let page = try ArticlePage(layout: .marginMarks)
  let first = try ScrollFrame(page.crop(600, height: 1_200))
  #expect(try ScrollFrame(page.crop(600 + 504, height: 1_200)).advance(from: first) == 504)
}

@Test func scrollBlankWindowIsNotAnEdgeConflict() throws {
  // A change inside the body breaks the true match; a blank gap elsewhere must not be
  // reported as edges that failed to scroll with the body.
  let page = try ArticlePage(layout: .spacious)
  let next = try page.crop(840, height: 1_200)
  let changed = try ShotImage.bitmap(next.width, next.height)
  changed.draw(next, in: CGRect(x: 0, y: 0, width: next.width, height: next.height))
  changed.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
  changed.fill(CGRect(x: 700, y: 150, width: 40, height: 40))
  #expect(throws: ScrollFailure.alignment) {
    try ScrollFrame(try #require(changed.makeImage())).advance(from: ScrollFrame(page.crop(0, height: 1_200)))
  }
}

@Test func scrollDitheredFramesStitchExactly() throws {
  // Safari draws the same content at another scroll position with a few percent of the
  // pixels moved by up to three levels in one channel. The offsets are still found, and
  // a seam broken by one row and noise beyond three levels are refused, and a gradient
  // moved by one row is still a scroll.
  let page = try ArticlePage()
  var state: UInt64 = 7
  func dither(_ image: CGImage, least: UInt8 = 1) throws -> CGImage {
    let c = try ShotImage.bitmap(image.width, image.height)
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let base = c.data!.assumingMemoryBound(to: UInt8.self)
    for row in 0..<image.height {
      for column in 0..<image.width {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        // One pixel in thirty-two, one channel, three levels from `least` up.
        guard state >> 59 == 0 else { continue }
        let at = row * c.bytesPerRow + column * 4 + Int(state >> 56 % 3)
        let level = least &+ UInt8(state >> 53 % 3)
        base[at] = base[at] > 128 ? base[at] - level : base[at] + level
      }
    }
    return try #require(c.makeImage())
  }
  let first = try ScrollFrame(page.crop(600, height: 1_200))
  #expect(try ScrollFrame(dither(page.crop(1_104, height: 1_200))).advance(from: first) == 504)
  // The top half continues the page at 504, the rest at 505.
  #expect(throws: ScrollFailure.self) {
    let top = try page.crop(1_104, height: 600), bottom = try page.crop(1_705, height: 600)
    let c = try ShotImage.bitmap(page.image.width, 1_200)
    c.draw(top, in: CGRect(x: 0, y: 0, width: CGFloat(page.image.width), height: 600))
    c.draw(bottom, in: CGRect(x: 0, y: 600, width: CGFloat(page.image.width), height: 600))
    try ScrollFrame(dither(try #require(c.makeImage()))).advance(from: first)
  }
  #expect(throws: ScrollFailure.self) {
    try ScrollFrame(dither(page.crop(1_104, height: 1_200), least: 5)).advance(from: first)
  }
  let (stitch, offsets) = try page.stitch(selection: 728, drawn: { try dither($0) })
  #expect(offsets.count > 6)
  #expect(stitch.height == page.pageHeight)

  // A gradient two levels per row, moved by one row: every pixel differs from the frame
  // before at the same place. That is a scroll and not noise, and one row is the only
  // offset at which the two match.
  let gradient = try ShotImage.bitmap(page.image.width, 110)
  for row in 0..<110 {
    gradient.setFillColor(red: CGFloat(row * 2) / 255, green: CGFloat(row * 2) / 255, blue: CGFloat(row * 2) / 255, alpha: 1)
    gradient.fill(CGRect(x: 0, y: CGFloat(row), width: CGFloat(page.image.width), height: 1))
  }
  let image = try #require(gradient.makeImage())
  func part(_ y: Int) throws -> ScrollFrame {
    try ScrollFrame(try #require(image.cropping(to: CGRect(x: 0, y: CGFloat(y), width: CGFloat(image.width), height: 109))))
  }
  let before = try part(0), after = try part(1)
  #expect(try !after.isStill(comparedTo: before))
  #expect(try after.advance(from: before) == 1)
  #expect(throws: ScrollFailure.self) { try before.advance(from: after) }
}

@Test func scrollShadedTopOfAShortSelectionIsNotAFixedBar() throws {
  // Safari shades the top of the page under its toolbar by up to three levels in every
  // channel once the page has scrolled. In a short selection those rows are a large part
  // of the overlap: the shade is noise to the pixel count, not a band that stayed put.
  let page = try ArticlePage()
  let height = 776, shift = 310
  let next = try page.crop(600 + shift, height: height)
  let shaded = try ShotImage.bitmap(next.width, height)
  shaded.draw(next, in: CGRect(x: 0, y: 0, width: CGFloat(next.width), height: CGFloat(height)))
  for row in 0..<30 {
    let level = UInt8(3 - row / 10)
    shaded.setFillColor(red: CGFloat(255 - level) / 255, green: CGFloat(255 - level) / 255, blue: CGFloat(255 - level) / 255, alpha: 1)
    shaded.fill(CGRect(x: 0, y: CGFloat(row), width: CGFloat(next.width), height: 1).insetBy(dx: CGFloat(row * 7 % 13), dy: 0))
  }
  #expect(try ScrollFrame(try #require(shaded.makeImage())).advance(from: ScrollFrame(page.crop(600, height: height))) == shift)
}

@Test func scrollContentMovingDownIsNotAppended() throws {
  // A page scrolled back by hand moves down: nothing of it continues the image, and no
  // part of it is mistaken for a step forward.
  let page = try ArticlePage()
  var stitch = ScrollStitch(try ScrollFrame(page.crop(600, height: 1_200)))
  for offset in [599, 540, 0] {
    #expect(throws: ScrollFailure.alignment) {
      try stitch.append(try ScrollFrame(page.crop(offset, height: 1_200)))
    }
    #expect(stitch.height == 1_200)
  }
}

@Test func scrollRepeatedBodyUnderAFixedBarStaysAmbiguous() throws {
  // A fixed bar hides the true offset and the body offers several others: neither a
  // long image nor a claim about a single conflict follows.
  let page = try ArticlePage(layout: .repeated)
  let bar = try ShotImage.bitmap(page.image.width, 1_200)
  let base = try page.crop(600, height: 1_200)
  bar.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
  bar.setFillColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1)
  bar.fill(CGRect(x: 0, y: 1_176, width: base.width, height: 24))
  #expect(throws: ScrollFailure.ambiguous) {
    try ScrollFrame(try #require(bar.makeImage())).advance(from: ScrollFrame(page.crop(12, height: 1_200)))
  }
}
