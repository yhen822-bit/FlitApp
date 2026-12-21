import AppKit
import SwiftUI
import Testing
@testable import Flit

@Test @MainActor func shotHintEdges() {
  let bounds = CGRect(x: 0, y: 0, width: 640, height: 400)
  for y in [8, 340] {
    for x in [2, 638] {
      let toolbar = CGRect(x: 8, y: y, width: 556, height: 48)
      let tip = ShotHint(Strings.selectAgain, x: CGFloat(x), toolbar: toolbar, bounds: bounds)
      #expect(bounds.contains(tip.frame))
      #expect(!toolbar.intersects(tip.frame))
    }
  }
}

@Test @MainActor func shotHintControlsAndRectangle() async throws {
  _ = NSApplication.shared
  let controller = ScreenshotController()
  defer { controller.finish() }
  let bounds = CGRect(x: 0, y: 0, width: 840, height: 520)
  let c = try ShotImage.bitmap(840, 520)
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(bounds)
  let image = try ShotImage(#require(c.makeImage()))
  // SwiftUI accepts synthetic button presses only in an ordered window.
  let left = NSScreen.screens.map { $0.frame.minX }.min() ?? 0
  let panel = controller.prepare(image, frame: bounds.offsetBy(dx: left - bounds.width - 100, dy: 0))
  panel.orderFrontRegardless()
  let view = try #require(panel.contentView as? SelectionView)
  func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  }
  func drag(_ a: CGPoint, _ b: CGPoint) throws {
    view.mouseDown(with: try event(.leftMouseDown, a))
    view.mouseDragged(with: try event(.leftMouseDragged, b))
    view.mouseUp(with: try event(.leftMouseUp, b))
  }
  func anchors(_ root: NSView) -> [ShotHintAnchor] {
    if let item = root as? ShotHintAnchor { return [item] }
    return root.subviews.flatMap { anchors($0) }
  }
  func preview(_ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["FLIT_HINT_PREVIEW"] else { return }
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
    view.cacheDisplay(in: bounds, to: rep)
    let data = try #require(rep.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
  }
  func verifyHints(_ labels: [String]) async throws {
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(60))
    view.layoutSubtreeIfNeeded()
    let controls = anchors(view)
    #expect(controls.count == labels.count)
    #expect(Set(controls.map(\.label)) == Set(labels))
    let responder = panel.firstResponder
    for tag in controls {
      let rect = view.convert(tag.bounds, from: tag)
      let point = CGPoint(x: rect.midX, y: rect.midY)
      #expect(view.hitTest(point) !== tag)
      panel.sendEvent(try event(.mouseMoved, point))
      #expect(view.hint?.label == tag.label)
      #expect(panel.firstResponder === responder)
      if tag.label == "矩形" && !view.state.palette { try preview("rectangle") }
      if tag.label == "蓝色" { try preview("palette") }
    }
    panel.sendEvent(try event(.mouseMoved, CGPoint(x: 25, y: 25)))
    #expect(view.hint == nil)
  }
  let start = CGPoint(x: 90, y: 155), end = CGPoint(x: 750, y: 460)
  try drag(start, end)
  #expect(view.state.tool == .rectangle && view.state.history.marks.isEmpty)
  try drag(CGPoint(x: 200, y: 230), CGPoint(x: 510, y: 373))
  let mark = try #require(view.state.history.marks.first)
  #expect(mark.tool == .rectangle && view.state.history.marks.count == 1)
  let png = try image.png(view.state.history.marks, selection: view.crop)
  let pixels = try #require(NSBitmapImageRep(data: png))
  let edge = try #require(pixels.colorAt(x: 110, y: 140)?.usingColorSpace(.deviceRGB))
  let inside = try #require(pixels.colorAt(x: 220, y: 140)?.usingColorSpace(.deviceRGB))
  #expect(edge.redComponent > 0.7 && edge.greenComponent < 0.5)
  #expect(inside.greenComponent > 0.95)
  // Every editor offers local text recognition; it does not depend on another feature.
  let names = [Strings.readShot] + Strings.tools + [Strings.sampleColor, Strings.redactShot, Strings.ink, Strings.stroke,
    Strings.undoMark, Strings.redoMark, Strings.selectAgain, Strings.pinShot, Strings.save, Strings.cancel, Strings.copy]
  try await verifyHints(names)
  func click(_ label: String) async throws {
    let tag = try #require(anchors(view).first { $0.label == label })
    let rect = view.convert(tag.bounds, from: tag)
    let point = CGPoint(x: rect.midX, y: rect.midY)
    panel.sendEvent(try event(.mouseMoved, point))
    #expect(view.hint?.label == label)
    let target = try #require(view.hitTest(point))
    #expect(target !== tag && target !== view)
    panel.sendEvent(try event(.leftMouseDown, point))
    try await Task.sleep(for: .milliseconds(25))
    panel.sendEvent(try event(.leftMouseUp, point))
    try await Task.sleep(for: .milliseconds(80))
    #expect(view.hint == nil)
  }
  try await click("椭圆")
  #expect(view.state.tool == .ellipse)
  try await click(Strings.ink)
  #expect(view.state.palette)
  try await verifyHints(names + Strings.shotColors)
  try await click("蓝色")
  #expect(!view.state.palette && view.state.ink == Color.blue)
  #expect(view.state.tool == .ellipse)
  view.reset()
  try drag(start, end)
  #expect(view.state.tool == .ellipse && view.state.history.marks.isEmpty)
  controller.setScrolling(true)
  try drag(start, end)
  try await verifyHints([Strings.scrollStart, Strings.selectAgain, Strings.cancel])
  let editor = controller.prepare(image, frame: bounds, editing: true)
  #expect((editor.contentView as? SelectionView)?.state.tool == .rectangle)
}
