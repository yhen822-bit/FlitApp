import AppKit
import Testing

@testable import Flit

@Test func markupExportAndHistory() throws {
  let bitmap = try ShotImage.bitmap(180, 120)
  bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
  bitmap.fill(CGRect(x: 0, y: 0, width: 180, height: 120))
  let image = try ShotImage(#require(bitmap.makeImage()))
  var history = MarkHistory()
  let original = try image.png([])
  for tool in MarkTool.allCases where tool != .mosaic {
    let mark = Mark(
      tool: tool, points: [CGPoint(x: 10, y: 20), CGPoint(x: 120, y: 90)],
      ink: CGColor(gray: 0, alpha: 1), width: 3, text: "Flit")
    #expect(try image.png([mark]) != original)
    history.add(mark)
  }
  history.undo()
  #expect(history.undone.last?.tool == .cover)
  history.redo()
  let data = try image.png(history.marks)
  let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
  defer { try? FileManager.default.removeItem(at: file) }
  try data.write(to: file)
  let edited = try ShotImage.load(file)
  #expect(edited.bounds == image.bounds)
  let pixel = try ShotImage.bitmap(1, 1)
  pixel.draw(edited.original, in: CGRect(x: -60, y: -45, width: 180, height: 120))
  #expect(pixel.data?.load(as: UInt8.self) == 0)
  let mosaic = Mark(
    tool: .mosaic, points: [.zero, CGPoint(x: 180, y: 120)], ink: CGColor(gray: 1, alpha: 1),
    width: 4)
  #expect(try edited.png([mosaic]) != edited.png([]))
  history.undo()
  history.add(mosaic)
  #expect(history.undone.isEmpty)
}

@Test @MainActor func featureBindingsPersist() throws {
  let domain = "Flit.Test." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }
  let app = "app:org.yhen.flit.windowfixture"
  let keys = Hotkeys(preferences: Preferences(defaults)) { _, _ in true }
  let key = Shortcut(code: 21, modifiers: 2048, label: "4")
  keys.assign(key, to: app)
  keys.assign(key, to: "capture")
  #expect(keys.message(for: "capture") != nil)
  let fresh = Hotkeys(preferences: Preferences(defaults)) { _, _ in true }
  #expect(fresh.values[app] == key)
  #expect(fresh.values["capture"] == nil)
  fresh.assign(nil, to: app)
  fresh.assign(key, to: "capture")
  #expect(fresh.values["capture"] == key)
}

@Test func selectionToolbarPlacement() {
  let screen = CGRect(x: 0, y: 0, width: 960, height: 540)
  let toolbar = CGSize(width: 556, height: 48)
  for x in [0, 300, 850] {
    let selection = CGRect(x: x, y: 120, width: 80, height: 160)
    let below = ShotLayout.toolbar(toolbar, selection: selection, bounds: screen)
    #expect(screen.contains(below))
    #expect(below.maxY < selection.minY)
    let low = selection.offsetBy(dx: 0, dy: -118)
    let above = ShotLayout.toolbar(toolbar, selection: low, bounds: screen)
    #expect(screen.contains(above))
    #expect(above.minY > low.maxY)
  }
}

@Test func croppedPNGUsesBottomLeftCoordinates() throws {
  let context = try ShotImage.bitmap(200, 140)
  context.setFillColor(CGColor(gray: 0, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 200, height: 140))
  context.setFillColor(CGColor(gray: 1, alpha: 1))
  let selection = CGRect(x: 45, y: 11, width: 60, height: 30)
  context.fill(selection)
  let shot = try ShotImage(#require(context.makeImage()))
  let data = try shot.png([], selection: selection)
  let result = try #require(NSBitmapImageRep(data: data))
  #expect(result.pixelsWide == 60)
  #expect(result.pixelsHigh == 30)
  #expect(result.colorAt(x: 30, y: 15)?.usingColorSpace(.deviceRGB)?.redComponent == 1)
}

@Test @MainActor func cancelledEditorDetachesFromController() throws {
  _ = NSApplication.shared
  let bitmap = try ShotImage.bitmap(200, 200)
  let image = try ShotImage(#require(bitmap.makeImage()))
  let controller = ScreenshotController()
  let frame = CGRect(x: -800, y: 40, width: 800, height: 600)
  let old = controller.prepare(image, frame: frame, editing: true)
  let view = try #require(old.contentView as? SelectionView)
  controller.finish()
  let next = controller.prepare(image, frame: frame, editing: true)
  defer { controller.finish() }
  #expect(view.controller == nil)
  #expect((next.contentView as? SelectionView)?.controller === controller)
}

@Suite(.serialized) struct ScreenshotBoardTests {
  @Test(.privateBoard) @MainActor func scaledSelectionAndCancelledCopy() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let bitmap = try ShotImage.bitmap(1280, 720)
    bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
    bitmap.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    let image = try ShotImage(#require(bitmap.makeImage()))
    let controller = ScreenshotController()
    defer { controller.finish() }
    let panel = controller.prepare(image, frame: CGRect(x: -960, y: 10, width: 960, height: 540))
    let view = try #require(panel.contentView as? SelectionView)
    func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int, clicks: Int = 1) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 1,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: clicks,
        pressure: 1))
    }
    func select() throws {
      view.mouseDown(with: try event(.leftMouseDown, 840, 465))
      view.mouseDragged(with: try event(.leftMouseDragged, 120, 120))
      view.mouseUp(with: try event(.leftMouseUp, 120, 120))
      #expect(view.crop == CGRect(x: 160, y: 160, width: 960, height: 460))
    }
    try select()
    let board = Board.current
    let before = board.changeCount
    view.export()
    view.reset()
    try select()
    try await Task.sleep(for: .milliseconds(300))
    #expect(board.changeCount == before)
    #expect(view.controller === controller)
    view.state.tool = .arrow
    view.mouseDown(with: try event(.leftMouseDown, 250, 220))
    view.mouseDragged(with: try event(.leftMouseDragged, 520, 340))
    view.mouseUp(with: try event(.leftMouseUp, 520, 340))
    #expect(view.state.history.marks.count == 1)
    view.mouseDown(with: try event(.leftMouseDown, 340, 250, clicks: 2))
    for _ in 0..<100 where view.controller != nil { try await Task.sleep(for: .milliseconds(30)) }
    #expect(view.controller == nil)
    let data = try #require(board.data(forType: .png))
    let png = try #require(NSBitmapImageRep(data: data))
    #expect(png.pixelsWide == 960 && png.pixelsHigh == 460)
    let color = try #require(png.colorAt(x: 350, y: 246)?.usingColorSpace(.deviceRGB))
    #expect(color.redComponent > 0.7 && color.greenComponent < 0.5)
  }
}
