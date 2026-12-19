import AppKit
import Testing
@testable import Flit

extension ScreenshotBoardTests {
  @Test @MainActor func pinControls() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let area = CGRect(x: -50000, y: 50, width: 800, height: 480)
    let pins = PinnedShots(areas: { [area] })
    defer { for panel in pins.panels { panel.close() } }
    let bitmap = try ShotImage.bitmap(640, 400)
    func card(_ red: CGFloat) throws -> CGImage {
      bitmap.setFillColor(red: red, green: 0.38, blue: 0.76, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
      bitmap.setFillColor(gray: 1, alpha: 0.84)
      for i in 0...3 {
        bitmap.fill(CGRect(x: 44, y: 310 - i * 70, width: 450 - i * 65, height: 28))
      }
      return try #require(bitmap.makeImage())
    }
    let first = try card(0.12), second = try card(0.72)
    let rect = CGRect(x: area.minX + 120, y: 180, width: 320, height: 200)
    pins.show(first, at: rect)
    let a = try #require(pins.panels.first)
    #expect(pins.comparisonImages(for: a) == nil)
    let other = rect.offsetBy(dx: 275, dy: 94)
    pins.show(second, at: other)
    let b = try #require(pins.panels.last)
    let anchor = CGPoint(x: rect.minX + 80, y: rect.minY + 150)
    a.zoom(at: anchor, delta: 4, precise: false)
    #expect(a.frame.width > rect.width)
    #expect(abs(a.frame.minX + a.frame.width / 4 - anchor.x) <= 1)
    #expect(abs(a.frame.minY + a.frame.height * 0.75 - anchor.y) <= 1)
    #expect(b.frame == other)
    var compared = false
    pins.onCompare = { compared = $0 === first && $1 === second }
    let menu = try #require(a.controls())
    func select(_ label: String, in menu: NSMenu) throws {
      let index = menu.indexOfItem(withTitle: label)
      try #require(index >= 0)
      menu.performActionForItem(at: index)
    }
    try select(Strings.pinCompare, in: menu)
    #expect(compared)
    let opacity = try #require(menu.item(withTitle: Strings.pinOpacity)?.submenu)
    try select("60%", in: opacity)
    #expect(abs(a.alphaValue - 0.6) < 0.01 && b.alphaValue == 1)
    if let dir = ProcessInfo.processInfo.environment["FLIT_PIN_PREVIEW"] {
      let context = try ShotImage.bitmap(800, 480)
      context.setFillColor(gray: 0.16, alpha: 1)
      context.fill(CGRect(origin: .zero, size: area.size))
      for panel in pins.panels.reversed() {
        let view = try #require(panel.contentView as? PinView)
        context.setAlpha(panel.alphaValue)
        context.draw(view.image, in: panel.convertToScreen(view.imageRect)
          .offsetBy(dx: -area.minX, dy: -area.minY))
      }
      let rep = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
      try #require(rep.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: dir).appendingPathComponent("zoom-opacity.png"))
    }
    for delta: CGFloat in [5000, -5000, 5000] {
      a.zoom(at: anchor, delta: delta, precise: true)
      #expect(area.contains(a.frame))
    }
    try select(Strings.pinReset, in: menu)
    #expect(a.frame.size == rect.size)
    #expect((a.contentView as? PinView)?.image === first)
    #expect(menu.item(withTitle: Strings.pinPass)?.isEnabled == false)
    let status = NSMenu()
    var reachable = true
    pins.recovery.install(for: pins, in: status, at: 0) { reachable }
    let enabled = try #require(a.controls())
    #expect(enabled.item(withTitle: Strings.pinPass)?.isEnabled == true)
    pins.capturing = true
    try select(Strings.pinPass, in: enabled)
    #expect(!a.ignoresMouseEvents && a.controls() == nil)
    pins.capturing = false
    reachable = false
    try select(Strings.pinPass, in: enabled)
    #expect(!a.ignoresMouseEvents)
    reachable = true
    try select(Strings.pinPass, in: enabled)
    #expect(a.ignoresMouseEvents && !b.ignoresMouseEvents)
    try select(Strings.pinPass, in: #require(b.controls()))
    #expect(b.ignoresMouseEvents)
    try select(Strings.pinRecover, in: status)
    #expect(!a.ignoresMouseEvents && !b.ignoresMouseEvents)
    try select(Strings.pinPass, in: enabled)
    #expect(a.ignoresMouseEvents)
    status.removeAllItems()
    for _ in 0..<30 where a.ignoresMouseEvents { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!a.ignoresMouseEvents)
    b.close()
    compared = false
    try select(Strings.pinCompare, in: enabled)
    #expect(!compared)
  }
}
