import AppKit
import Testing
@testable import Flit

@Test func pinPlacement() {
  let screen = CGRect(x: -1280, y: 58, width: 1280, height: 720)
  let small = CGRect(x: -400, y: 100, width: 200, height: 120)
  #expect(PinLayout.fit(small, in: screen) == small)
  let tall = PinLayout.fit(CGRect(x: -1800, y: 0, width: 800, height: 4000), in: screen)
  #expect(tall == CGRect(x: -1280, y: 58, width: 144, height: 720))
  let wide = PinLayout.fit(CGRect(x: -50, y: 900, width: 2560, height: 360), in: screen)
  #expect(wide == CGRect(x: -1280, y: 598, width: 1280, height: 180))
}

extension ScreenshotBoardTests {
  @Test(.privateBoard) @MainActor func pinMultipleShots() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let count = Board.current.changeCount
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let history = Clipboard()
    history.store = try await Storage.open(at: root)
    let previous = Board.history
    Board.history = history
    defer {
      Board.history = previous
      try? FileManager.default.removeItem(at: root)
    }
    let left = NSScreen.screens.map { $0.frame.minX }.min() ?? 0
    let area = CGRect(x: left - 1100, y: 0, width: 960, height: 600)
    let pins = PinnedShots(areas: { [area] })
    let controller = ScreenshotController(pins: pins)
    defer {
      controller.finish()
      for panel in pins.panels { panel.close() }
    }
    func page(_ width: Int, _ height: Int) throws -> ShotImage {
      let c = try ShotImage.bitmap(width, height)
      c.setFillColor(gray: 1, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: width, height: height))
      for i in 0..<(height / 120) {
        c.setFillColor(red: 0.15, green: 0.35, blue: 0.7, alpha: 1)
        c.fill(CGRect(x: 30, y: i * 120 + 16, width: width / 3 + (i % 4) * 36, height: 20))
        c.setFillColor(gray: 0.85, alpha: 1)
        c.fill(CGRect(x: 30, y: i * 120 + 60, width: width - 70, height: 28))
      }
      return try ShotImage(#require(c.makeImage()))
    }
    func mouse(_ window: NSWindow, _ type: NSEvent.EventType, _ point: CGPoint,
      clicks: Int = 1) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
    }
    func tag(_ root: NSView) -> ShotHintAnchor? {
      if let item = root as? ShotHintAnchor, item.label == "钉在桌面" { return item }
      for child in root.subviews { if let item = tag(child) { return item } }
      return nil
    }
    func preview(_ view: NSView, _ name: String) throws {
      guard let dir = ProcessInfo.processInfo.environment["FLIT_PIN_PREVIEW"] else { return }
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      try #require(rep.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
    for long in [false, true] {
      let frames = pins.panels.map(\.frame)
      let image = try long ? page(600, 1800) : page(1920, 1200)
      let window = controller.prepare(image, frame: area, editing: long)
      window.orderFrontRegardless()
      #expect(controller.blocksRestart)
      #expect(pins.capturing && pins.panels.allSatisfy { $0.isVisible })
      #expect(pins.panels.map(\.frame) == frames)
      let view = try #require(window.contentView as? SelectionView)
      view.review = long
      func drag(_ a: CGPoint, _ b: CGPoint) throws {
        view.mouseDown(with: try mouse(window, .leftMouseDown, a))
        view.mouseDragged(with: try mouse(window, .leftMouseDragged, b))
        view.mouseUp(with: try mouse(window, .leftMouseUp, b))
      }
      if !long {
        try drag(CGPoint(x: 120, y: 156), CGPoint(x: 810, y: 510))
        try drag(CGPoint(x: 170, y: 230), CGPoint(x: 510, y: 380))
      }
      let expected = try image.flattened(view.state.history.marks, selection: view.crop)
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(80))
      let button = try #require(tag(view))
      let rect = view.convert(button.bounds, from: button)
      let point = CGPoint(x: rect.midX, y: rect.midY)
      window.sendEvent(try mouse(window, .mouseMoved, point))
      #expect(view.hint?.label == "钉在桌面")
      if !long { try preview(view, "toolbar") }
      window.sendEvent(try mouse(window, .leftMouseDown, point))
      window.sendEvent(try mouse(window, .leftMouseUp, point))
      for _ in 0..<100 where controller.capturing { try await Task.sleep(for: .milliseconds(20)) }
      #expect(!controller.capturing && view.controller == nil)
      #expect(controller.blocksRestart)
      #expect(pins.panels.count == (long ? 2 : 1))
      let panel = try #require(pins.panels.last)
      #expect(!panel.canBecomeKey && !panel.isKeyWindow && panel.level == .floating)
      #expect(area.contains(panel.frame))
      let pinned = try #require(panel.contentView as? PinView)
      #expect(try ScrollFrame(pinned.image) == ScrollFrame(expected))
      if !long {
        #expect(panel.frame.size == CGSize(width: 690, height: 354))
        let color = try #require(NSBitmapImageRep(cgImage: pinned.image)
          .colorAt(x: 100, y: 320)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent > 0.7 && color.greenComponent < 0.5)
        try preview(pinned, "pinned")
      } else {
        #expect(abs(panel.frame.width * 3 - panel.frame.height) < 3)
        #expect(abs(pinned.imageRect.width * 3 - pinned.imageRect.height) < 0.001)
        try preview(pinned, "long")
      }
      #expect(Board.current.changeCount == count)
    }
    let cancelled = controller.prepare(try page(400, 300), frame: area, editing: true)
    let cancelledView = try #require(cancelled.contentView as? SelectionView)
    let locked = pins.panels.map(\.frame)
    for pin in pins.panels {
      pin.sendEvent(try mouse(pin, .leftMouseDown, CGPoint(x: 10, y: 10), clicks: 2))
      pin.sendEvent(try mouse(pin, .leftMouseUp, CGPoint(x: 10, y: 10), clicks: 2))
    }
    #expect(pins.panels.map(\.frame) == locked && pins.panels.allSatisfy { $0.isVisible })
    cancelledView.export(.pin)
    controller.finish()
    try await Task.sleep(for: .milliseconds(100))
    #expect(pins.panels.count == 2)
    let first = try #require(pins.panels.first)
    let second = try #require(pins.panels.last)
    if let dir = ProcessInfo.processInfo.environment["FLIT_PIN_PREVIEW"] {
      // Composite the actual pin images and frames on a synthetic desktop.
      let context = try ShotImage.bitmap(Int(area.width), Int(area.height))
      context.setFillColor(red: 0.24, green: 0.35, blue: 0.54, alpha: 1)
      context.fill(CGRect(origin: .zero, size: area.size))
      context.setShadow(offset: CGSize(width: 0, height: -4), blur: 12)
      for panel in pins.panels {
        let pin = try #require(panel.contentView as? PinView)
        let frame = panel.convertToScreen(pin.imageRect).offsetBy(dx: -area.minX, dy: -area.minY)
        context.draw(pin.image, in: frame)
      }
      let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
      try #require(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: dir).appendingPathComponent("together.png"))
      if let path = ProcessInfo.processInfo.environment["FLIT_LAUNCHER_FIXTURE"] {
        let launcher = try ShotImage.load(URL(fileURLWithPath: path)).original
        // Supply a solid backing for the transparent SwiftUI list.
        let frame = CGRect(x: 30, y: 172, width: 490,
          height: 490 * CGFloat(launcher.height) / CGFloat(launcher.width))
        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 14, cornerHeight: 14, transform: nil))
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.draw(launcher, in: frame)
        let desktop = try ShotImage(#require(context.makeImage()))
        let overlay = controller.prepare(desktop, frame: area)
        try preview(#require(overlay.contentView), "coexist")
        controller.finish()
      }
    }
    let old = first.frame, other = second.frame
    func gesture(_ clicks: Int, dx: CGFloat) throws {
      let p = CGPoint(x: 45, y: 45)
      let end = first.convertPoint(toScreen: CGPoint(x: p.x + dx, y: p.y))
      first.sendEvent(try mouse(first, .leftMouseDown, p, clicks: clicks))
      if dx != 0 {
        first.sendEvent(try mouse(first, .leftMouseDragged, first.convertPoint(fromScreen: end), clicks: clicks))
      }
      first.sendEvent(try mouse(first, .leftMouseUp, first.convertPoint(fromScreen: end), clicks: clicks))
    }
    try gesture(2, dx: 50)
    #expect(first.frame == old.offsetBy(dx: 50, dy: 0))
    #expect(second.frame == other && pins.panels.count == 2)
    try gesture(1, dx: 0)
    try gesture(2, dx: 0)
    #expect(!first.isVisible && first.contentView == nil)
    #expect(pins.panels.count == 1 && second.isVisible)
    // A click during pass-through must not close the remaining pin.
    let point = CGPoint(x: 20, y: 20)
    func doubleClickSecond() throws {
      for clicks in 1...2 {
        second.sendEvent(try mouse(second, .leftMouseDown, point, clicks: clicks))
        second.sendEvent(try mouse(second, .leftMouseUp, point, clicks: clicks))
      }
    }
    second.ignoresMouseEvents = true
    try doubleClickSecond()
    #expect(second.isVisible && pins.panels.count == 1)
    pins.restoreAllInteractions()
    try doubleClickSecond()
    #expect(!second.isVisible && second.contentView == nil)
    second.close()
    #expect(!controller.blocksRestart)
    #expect(pins.panels.isEmpty && Board.current.changeCount == count)
    #expect(history.entries.isEmpty)
  }
}
