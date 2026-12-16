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
