import AppKit
import Testing
@testable import Flit

@Test @MainActor func aimRasterAndHotspot() throws {
  _ = NSApplication.shared
  let cursor = ShotCursor.aim
  #expect(cursor.hotSpot == CGPoint(x: 24.5, y: 24.5))
  for scale in [1, 2] {
    let bitmap = try ShotImage.bitmap(49 * scale, 49 * scale)
    bitmap.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    cursor.image.draw(in: CGRect(x: 0, y: 0, width: 49, height: 49))
    NSGraphicsContext.restoreGraphicsState()
    let rep = NSBitmapImageRep(cgImage: try #require(bitmap.makeImage()))
    func color(_ x: Int, _ y: Int) throws -> NSColor {
      try #require(rep.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.deviceRGB))
    }
    #expect(try color(24, 24).alphaComponent == 0)
    #expect(try color(0, 0).alphaComponent == 0)
    let halo = try color(30, 30)
    #expect(halo.alphaComponent > 0.1 && halo.alphaComponent < 0.5)
    for (x, y) in [(12, 24), (36, 24), (24, 12), (24, 36)] {
      let white = try color(x, y)
      #expect(white.alphaComponent > 0.95 && white.redComponent > 0.9)
    }
    let outline = try color(12, 23)
    #expect(outline.alphaComponent > 0.95 && outline.redComponent < 0.1)
  }
}

@Test @MainActor func aimSelectionAndExport() throws {
  _ = NSApplication.shared
  for dark in [false, true] {
    let controller = ScreenshotController()
    defer { controller.finish() }
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)
    let background = try ShotImage.bitmap(1600, 1000)
    let shade: CGFloat = dark ? 0.12 : 0.97
    background.setFillColor(gray: shade, alpha: 1)
    background.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000))
    let image = try ShotImage(#require(background.makeImage()))
    let panel = controller.prepare(image, frame: bounds.offsetBy(dx: -800, dy: 100))
    let view = try #require(panel.contentView as? SelectionView)
    let bar = try #require(view.subviews.compactMap { $0 as? ShotModeBar }.first)
    controller.setScrolling(dark)
    let point = CGPoint(x: 490, y: 180)
    #expect(view.pointer(at: point) === ShotCursor.aim)
    #expect(view.pointer(at: CGPoint(x: bar.frame.minX + 18, y: bar.frame.midY)) === NSCursor.openHand)
    #expect(view.pointer(at: CGPoint(x: bar.frame.maxX - 70, y: bar.frame.midY)) === NSCursor.pointingHand)
    func event(_ type: NSEvent.EventType, _ location: CGPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
        timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
        clickCount: 1, pressure: 1))
    }
    func preview(_ name: String) throws {
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
      view.cacheDisplay(in: bounds, to: rep)
      if name == "drag" {
        // Compare in the same bitmap color space, before converting to display RGB.
        let outside = try #require(rep.colorAt(x: 10, y: 10))
        let inside = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        #expect(inside.redComponent > outside.redComponent)
        #expect(abs(outside.redComponent - inside.redComponent * 0.74) < 0.009)
      }
      guard let folder = ProcessInfo.processInfo.environment["FLIT_AIM_PREVIEW"] else { return }
      // Native cursors are absent from view pixels. Composite only in this preview.
      let cursor = view.pointer(at: point)
      let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      let origin = CGPoint(x: point.x - cursor.hotSpot.x, y: point.y - cursor.hotSpot.y)
      cursor.image.draw(in: CGRect(origin: origin, size: cursor.image.size))
      NSGraphicsContext.restoreGraphicsState()
      let data = try #require(rep.representation(using: .png, properties: [:]))
      let file = (dark ? "dark-" : "light-") + name + ".png"
      try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
    }
    try preview("start")
    view.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 170, y: 375)))
    view.mouseDragged(with: try event(.leftMouseDragged, point))
    #expect(view.pointer(at: point) === ShotCursor.aim)
    try preview("drag")
    view.mouseUp(with: try event(.leftMouseUp, point))
    let inside = CGPoint(x: 280, y: 245)
    #expect(view.pointer(at: inside) === (dark ? NSCursor.arrow : NSCursor.crosshair))
    #expect(view.pointer(at: CGPoint(x: 200, y: 145)) === NSCursor.arrow)
    if !dark {
      view.state.tool = .text
      #expect(view.pointer(at: inside) === NSCursor.iBeam)
    }
    let png = try image.png(view.state.history.marks, selection: view.crop)
    let output = try #require(NSBitmapImageRep(data: png)?.cgImage)
    let expected = try #require(image.original.cropping(to: CGRect(x: 340, y: 250, width: 640, height: 390)))
    #expect(try ScrollFrame(output) == ScrollFrame(expected))
    view.reset()
    #expect(view.pointer(at: inside) === ShotCursor.aim)
  }
}
