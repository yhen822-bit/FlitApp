import Foundation
import CoreText
import Testing
@testable import Flit

// Always crop from one raster so that ground truth is independent of the matcher.
private struct TextPage {
  let image: CGImage
  let scale: Int
  enum Overlay { case none, header, footer, thumb, badge, rounding, seam }

  init(scale: Int = 1, period: Int = 48) throws {
    self.scale = scale
    let c = try ShotImage.bitmap(320 * scale, 960 * scale)
    c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 320, height: 960))
    c.setFillColor(gray: 0, alpha: 1)
    let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
    for i in 0..<48 {
      let n = i % period
      let text = NSAttributedString(string: "Entry \(n) about trees and birds \(n * 37)",
        attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
      c.textPosition = CGPoint(x: 8, y: 943 - i * 20)
      CTLineDraw(CTLineCreateWithAttributedString(text), c)
    }
    image = try #require(c.makeImage())
  }

  func crop(_ offset: Int, _ overlay: Overlay = .none, extra: Int = 0) throws -> CGImage {
    let width = image.width, height = 300 * scale + extra
    let part = try #require(image.cropping(to: CGRect(x: 0, y: offset, width: width, height: height)))
    if overlay == .none { return part }
    let c = try ShotImage.bitmap(width, height)
    c.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
    c.setFillColor(gray: 0.4, alpha: 1)
    let delta = offset == 0 ? 0 : 20
    switch overlay {
    case .none: break
    case .header: c.fill(CGRect(x: 0, y: height - 24, width: width, height: 24))
    case .footer: c.fill(CGRect(x: 0, y: 0, width: width, height: 24))
    case .thumb: c.fill(CGRect(x: 312, y: 200 - delta, width: 6, height: 40))
    case .badge: c.fill(CGRect(x: 155 + delta, y: 180, width: 8, height: 8))
    case .rounding, .seam:
      let y = overlay == .rounding ? 150 : height - offset - 1
      c.data!.advanced(by: y * c.bytesPerRow + 4)
        .storeBytes(of: UInt8(overlay == .rounding ? 254 : 0), as: UInt8.self)
    }
    return try #require(c.makeImage())
  }
}

@Test func scrollTextTruth() throws {
  for scale in [1, 2] {
    let page = try TextPage(scale: scale)
    let first = try ScrollFrame(page.crop(0))
    for d in [1, 120 * scale, 120 * scale + 1, 200 * scale] {
      var stitch = ScrollStitch(first)
      #expect(try stitch.append(ScrollFrame(page.crop(d))))
      #expect(try ScrollFrame(stitch.result().original) == ScrollFrame(page.crop(0, extra: d)))
    }
    #expect(throws: ScrollFailure.alignment) {
      try ScrollFrame(page.crop(200 * scale + 1)).advance(from: first)
    }
  }
}

@Test func scrollRejectsOcclusionsAndChecksSeam() throws {
  let page = try TextPage()
  for (overlay, side) in [(TextPage.Overlay.header, ScrollEdge.top), (.footer, .bottom), (.thumb, .right)] {
    let first = try ScrollFrame(page.crop(0, overlay))
    #expect(throws: ScrollFailure.edges([side])) {
      try ScrollFrame(page.crop(120, overlay)).advance(from: first)
    }
  }
  for overlay in [TextPage.Overlay.badge, .seam] {
    var stitch = try ScrollStitch(ScrollFrame(page.crop(0)))
    #expect(throws: ScrollFailure.self) { try stitch.append(ScrollFrame(page.crop(120, overlay))) }
    #expect(stitch.height == 300)
  }
}

@Test func scrollPeriodicAliases() throws {
  for (period, distance, overlay) in [(8, 20, TextPage.Overlay.rounding), (8, 260, .none),
                                      (8, 280, .none), (3, 80, .none), (3, 60, .none)] {
    let page = try TextPage(period: period)
    var stitch = try ScrollStitch(ScrollFrame(page.crop(0)))
    #expect(throws: ScrollFailure.ambiguous) {
      try stitch.append(ScrollFrame(page.crop(distance, overlay)))
    }
    #expect(stitch.height == 300)
  }
}

@Test @MainActor func scrollDelayedAndNoisyFrames() async throws {
  let page = try TextPage()
  let old = try page.crop(0), clean = try page.crop(120), noise = try page.crop(120, .rounding)
  var captures = 0, events = 0, after = 0
  let result = try await ScrollLoop.run(snapshot: {
    captures += 1
    // The first frame waits for its whole window; four frames after the event still show the
    // old page.
    guard events > 0 else { return old }
    after += 1
    if after <= 4 { return old }
    return after.isMultiple(of: 2) ? noise : clean
  }, scroll: { events += 1; return events == 1 }, delay: .zero)
  #expect(events == 2 && captures == 19)
  #expect(try ScrollFrame(result.original) == ScrollFrame(page.crop(0, extra: 120)))
}

@Test func scrollMaximumFrame() throws {
  for (width, height) in [(4000, 2000), (250, 32000)] {
    let c = try ShotImage.bitmap(width, height + 1)
    for row in 0...height {
      c.setFillColor(red: CGFloat(row % 251) / 255, green: CGFloat(row / 251) / 255,
        blue: 0, alpha: 1)
      c.fill(CGRect(x: 0, y: row, width: width, height: 1))
    }
    let image = try #require(c.makeImage())
    #expect(throws: ScrollFailure.limit) { try ScrollFrame(image) }
    func frame(_ y: Int) throws -> ScrollFrame {
      try ScrollFrame(#require(image.cropping(to: CGRect(x: 0, y: y, width: width, height: height))))
    }
    var stitch = try ScrollStitch(frame(0))
    let next = try frame(1)
    if height == 32000 {
      #expect(throws: ScrollFailure.limit) { try stitch.append(next) }
    } else {
      #expect(try stitch.append(next))
      #expect(stitch.height == 2001)
    }
  }
}

@Test @MainActor func scrollRejectsPersistentMotionAfterScroll() async throws {
  let page = try TextPage()
  let first = try page.crop(0), a = try page.crop(120), b = try page.crop(120, .badge)
  var events = 0, samples = 0
  do {
    _ = try await ScrollLoop.run(snapshot: {
      if events == 0 { return first }
      samples += 1
      return samples.isMultiple(of: 2) ? a : b
    }, scroll: { events += 1; return true }, delay: .zero)
    Issue.record("Motion must not be appended")
  } catch ScrollFailure.unstable {}
  #expect(events == 1 && samples == 12)
}
