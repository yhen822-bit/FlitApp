import AppKit
import Testing
@testable import Flit

@Test func modeBarSafeBounds() {
  let screen = CGRect(x: -1440, y: 100, width: 1440, height: 900)
  let visible = CGRect(x: -1400, y: 112, width: 1400, height: 864)
  let area = ShotLayout.usableArea(screen: screen, visible: visible, topInset: 40)
  #expect(area == CGRect(x: 40, y: 12, width: 1400, height: 848))
  let frame = ShotLayout.modeBar(in: area)
  #expect(frame.midX == area.midX)
  #expect(frame.size == CGSize(width: 260, height: 44))
  #expect(area.maxY - frame.maxY == 16)
  for bounds in [area, CGRect(x: 0, y: 0, width: 280, height: 180)] {
    #expect(bounds.contains(ShotLayout.modeBar(in: bounds)))
    for x in [-5000, 5000] {
      for y in [-5000, 5000] {
        let clamped = ShotLayout.modeBar(in: bounds, origin: CGPoint(x: x, y: y))
        #expect(bounds.insetBy(dx: 12, dy: 12).contains(clamped))
        #expect((x < 0 ? clamped.minX - bounds.minX : bounds.maxX - clamped.maxX) == 12)
        #expect((y < 0 ? clamped.minY - bounds.minY : bounds.maxY - clamped.maxY) == 12)
      }
    }
  }
}

@Test @MainActor func modeBarPointerSequence() throws {
  _ = NSApplication.shared
  let controller = ScreenshotController()
  defer { controller.finish() }
  let rect = CGRect(x: 0, y: 0, width: 840, height: 540)
  let c = try ShotImage.bitmap(1680, 1080)
  let colors = [CGColor(red: 0.2, green: 0.42, blue: 0.85, alpha: 1),
                CGColor(red: 0.62, green: 0.7, blue: 0.92, alpha: 1)] as CFArray
  let gradient = try #require(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
    colors: colors, locations: nil))
  c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1680, y: 1080), options: [])
  let image = try ShotImage(#require(c.makeImage()))
  let panel = controller.prepare(image, frame: rect)
  let other = controller.prepare(image, frame: rect.offsetBy(dx: -840, dy: 0))
  let second = try #require(other.contentView as? SelectionView)
  let view = try #require(panel.contentView as? SelectionView)
  let bar = try #require(view.subviews.compactMap { $0 as? ShotModeBar }.first)
  let initial = bar.frame
  let button = try #require(bar.subviews.compactMap { $0 as? NSButton }.last)
  #expect(button.frame.size == CGSize(width: 110, height: 36))
  let font = button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
  #expect(font?.pointSize == 14)
  func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  }
  func gesture(_ start: CGPoint, _ end: CGPoint, back: Bool = false) throws {
    let target = try #require(view.hitTest(start))
    #expect(target === bar)
    target.mouseDown(with: try event(.leftMouseDown, start))
    target.mouseDragged(with: try event(.leftMouseDragged, end))
    target.mouseUp(with: try event(.leftMouseUp, back ? start : end))
    #expect(view.selection.isEmpty)
  }
  func preview(_ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["FLIT_MODE_PREVIEW"] else { return }
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let png = try #require(rep.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
  }
  try preview("region")
  let start = CGPoint(x: initial.maxX - 70, y: initial.midY)
  let end = CGPoint(x: start.x + 90, y: start.y - 150)
  try gesture(start, end, back: true)
  #expect(!view.scrolling && bar.frame == initial)
  try gesture(start, end)
  let moved = initial.offsetBy(dx: 90, dy: -150)
  #expect(!view.scrolling && bar.frame == moved)
  try gesture(end, CGPoint(x: end.x + 3, y: end.y + 2))
  #expect(view.scrolling && second.scrolling && bar.frame == moved)
  try preview("scroll")
  let grip = CGPoint(x: moved.minX + 18, y: moved.midY)
  try gesture(grip, CGPoint(x: -500, y: -500))
  #expect(bar.frame.origin == CGPoint(x: 12, y: 12))
  #expect(view.scrolling && second.scrolling)
  view.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 100, y: 80)))
  view.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 320, y: 180)))
  #expect(bar.isHidden && view.crop == CGRect(x: 200, y: 160, width: 440, height: 200))
  view.reset()
  #expect(!bar.isHidden && bar.frame.origin == CGPoint(x: 12, y: 12))
  let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
  panel.sendEvent(escape)
  #expect(!controller.capturing)
}
