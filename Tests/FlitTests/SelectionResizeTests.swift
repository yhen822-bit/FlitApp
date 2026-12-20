import AppKit
import Testing

@testable import Flit

@MainActor
private struct ResizeFixture {
  let controller: ScreenshotController
  let panel: NSWindow
  let view: SelectionView

  init(scrolling: Bool = false, dark: Bool = false, editing: Bool = false) throws {
    _ = NSApplication.shared
    let left = NSScreen.screens.map { $0.frame.minX }.min() ?? 0
    let frame = CGRect(x: left - 1000, y: -120, width: 880, height: 560)
    let image = try Self.sample(dark)
    let pins = PinnedShots(areas: { [frame] })
    controller = ScreenshotController(pins: pins)
    panel = controller.prepare(image, frame: frame, windows: [
      CGRect(x: -12, y: 140, width: 752, height: 300)
    ], editing: editing)
    panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view = try #require(panel.contentView as? SelectionView)
    if scrolling { controller.setScrolling(true) }
    panel.orderFrontRegardless()
  }

  private static func sample(_ dark: Bool) throws -> ShotImage {
    let context = try ShotImage.bitmap(1760, 1120)
    context.scaleBy(x: 2, y: 2)
    context.setFillColor(gray: dark ? 0.12 : 0.96, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 880, height: 560))
    for row in 1...4 {
      let y = CGFloat(row * 74 + 64)
      let color = CGColor(red: 0.2, green: 0.43 + CGFloat(row) * 0.05, blue: 0.87, alpha: 1)
      context.setFillColor(color)
      context.fillEllipse(in: CGRect(x: 176, y: y, width: 38, height: 38))
      for (dy, width) in [(24, 124), (2, 342 + (row * 37) % 123)] {
        context.setFillColor(gray: dark ? 0.88 : 0.09, alpha: dy == 2 ? 0.18 : 0.64)
        let line = CGRect(x: 232, y: y + CGFloat(dy), width: CGFloat(width), height: 10)
        context.addPath(CGPath(roundedRect: line, cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.fillPath()
      }
    }
    return try ShotImage(#require(context.makeImage()))
  }

  func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) throws {
    let event = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
      context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
    panel.sendEvent(event)
  }

  func drag(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) throws {
    try mouse(.leftMouseDown, x, y)
    try mouse(.leftMouseDragged, endX, endY)
    try mouse(.leftMouseUp, endX, endY)
  }

  func key(_ code: UInt16, _ text: String) throws {
    panel.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: CGPoint(x: 220, y: 220),
      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
  }

  func toolbar() throws -> NSView {
    try #require(view.subviews.first { !($0 is ShotModeBar) })
  }

  func close() {
    controller.finish()
    for pin in controller.pins.panels { pin.close() }
  }
}

@Test @MainActor func resizeAllDirectionsWithPanelEvents() throws {
  // Start off-center on edges and outside corners. Irrelevant movement on
  // the other axis must not move the opposite edge or translate the crop.
  let cases: [(SelectionHandle, CGFloat, CGFloat, CGRect)] = [
    (.left, 171, 252, CGRect(x: 204, y: 140, width: 536, height: 300)),
    (.right, 743, 372, CGRect(x: 180, y: 140, width: 584, height: 300)),
    (.top, 265, 436, CGRect(x: 180, y: 140, width: 560, height: 316)),
    (.bottom, 625, 134, CGRect(x: 180, y: 156, width: 560, height: 284)),
    (.bottomLeft, 178, 136, CGRect(x: 204, y: 156, width: 536, height: 284)),
    (.bottomRight, 748, 140, CGRect(x: 180, y: 156, width: 584, height: 284)),
    (.topLeft, 182, 448, CGRect(x: 204, y: 140, width: 536, height: 316)),
    (.topRight, 737, 439, CGRect(x: 180, y: 140, width: 584, height: 316)),
  ]
  for scrolling in [false, true] {
    let scene = try ResizeFixture(scrolling: scrolling)
    defer { scene.close() }
    let view = scene.view
    for (handle, x, y, expected) in cases {
      view.reset()
      try scene.drag(740, 440, 180, 140)
      let initial = CGRect(x: 180, y: 140, width: 560, height: 300)
      try #require(view.selection == initial)
      let point = CGPoint(x: x, y: y)
      #expect(SelectionHandle.hit(point, in: initial) == handle)
      let cursor = ShotCursor.resize(handle)
      #expect(view.pointer(at: point) === cursor)
      try scene.mouse(.leftMouseDown, x, y, clicks: 2)
      try scene.mouse(.leftMouseDragged, x + 24, y + 16)
      #expect(view.selection == expected)
      #expect(view.crop == expected.applying(CGAffineTransform(scaleX: 2, y: 2)))
      let toolbar = try scene.toolbar()
      #expect(toolbar.frame == ShotLayout.toolbar(toolbar.frame.size, selection: expected, bounds: view.bounds))
      #expect(view.pointer(at: CGPoint(x: 350, y: 250)) === cursor)
      try scene.key(36, "\r")
      #expect(scene.controller.exports == 0 && scene.controller.scrollTask == nil)
      try scene.mouse(.leftMouseDragged, x, y)
      #expect(view.selection == initial)
      try scene.mouse(.leftMouseUp, x + 24, y + 16)
      #expect(view.selection == expected)
      #expect(view.state.history.marks.isEmpty)
      #expect(view.pointer(at: CGPoint(x: 350, y: 250)) === (scrolling ? NSCursor.arrow : .crosshair))
    }
  }
}

@Test @MainActor func resizeNarrowEdgesWindowAndCancel() throws {
  let scene = try ResizeFixture()
  defer { scene.close() }
  let view = scene.view
  try scene.key(49, " ")
  try scene.mouse(.leftMouseDown, 250, 250)
  try scene.mouse(.leftMouseUp, 250, 250)
  #expect(view.selection == CGRect(x: 0, y: 140, width: 740, height: 300))
  try scene.drag(746, 447, 879, 559)
  try scene.drag(3, 138, -300, -200)
  #expect(view.selection == view.bounds)
  let toolbar = try scene.toolbar()
  for handle in SelectionHandle.allCases {
    let point = handle.anchor(in: view.bounds.insetBy(dx: 4, dy: 4))
    #expect(!toolbar.frame.contains(point))
    #expect(view.pointer(at: point) === ShotCursor.resize(handle))
    #expect(view.hitTest(point) === view)
  }
  let button = CGPoint(x: toolbar.frame.midX, y: toolbar.frame.midY)
  #expect(view.hitTest(button) !== view && view.pointer(at: button) === NSCursor.arrow)
  try scene.mouse(.leftMouseDown, 877, 557)
  try scene.mouse(.leftMouseDragged, -40, -30)
  #expect(view.selection == CGRect(x: 0, y: 0, width: 2, height: 2))
  try scene.mouse(.leftMouseDragged, 77, 147)
  #expect(view.selection == CGRect(x: 0, y: 0, width: 80, height: 150))
  try scene.mouse(.leftMouseUp, 9, 147)
  #expect(view.selection == CGRect(x: 0, y: 0, width: 12, height: 150))
  #expect(view.pointer(at: CGPoint(x: 6, y: 75)) === NSCursor.crosshair)
  #expect(view.pointer(at: CGPoint(x: 6, y: 150)) === ShotCursor.resize(.top))
  try scene.drag(5, 80, 9, 122)
  #expect(view.state.history.marks.first?.tool == .rectangle)
  try scene.drag(12, 81, 270.5, 70)
  #expect(view.crop == CGRect(x: 0, y: 0, width: 541, height: 300))
  view.state.tool = .text
  view.state.text = "Flit"
  view.positionTools()
  try scene.drag(270.5, 90, 350.5, 70)
  #expect(view.state.text == "Flit" && view.state.history.marks.count == 1)
  #expect(view.pointer(at: CGPoint(x: 120, y: 80)) === NSCursor.iBeam)
  try scene.mouse(.leftMouseDown, 350.5, 70)
  try scene.key(53, "\u{1b}")
  #expect(!scene.controller.capturing && view.controller == nil)
  #expect(scene.controller.exports == 0)
}

@Test @MainActor func resizeEditorRemainsFixed() throws {
  let scene = try ResizeFixture(editing: true)
  defer { scene.close() }
  let view = scene.view
  for review in [false, true] {
    view.review = review
    let edge = view.imageFrame
    #expect(view.pointer(at: CGPoint(x: edge.minX, y: edge.midY)) === NSCursor.crosshair)
    try scene.drag(edge.minX + 1, edge.midY, edge.midX, edge.midY + 30)
    #expect(view.selection == edge && view.crop == view.image.bounds)
  }
  #expect(view.state.history.marks.count == 2)
}

extension ScreenshotBoardTests {
  @Test(.privateBoard) @MainActor func resizedCopySaveAndPinPixels() async throws {
    try #require(Preferences.testSuite != nil)
    let board = Board.current
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    for destination in [SelectionView.Destination.copy, .save(url), .pin] {
      let scene = try ResizeFixture()
      defer { scene.close() }
      let view = scene.view
      let count = board.changeCount
      try scene.drag(134, 120, 760, 450)
      try scene.drag(214, 198, 574, 365)
      view.state.tool = .cover
      try scene.drag(226, 222, 284, 261)
      view.state.tool = .pen
      try scene.drag(380, 320, 488, 310)
      view.state.undo()
      let original = view.state.history.marks
      try #require(original.map(\.tool) == [.rectangle, .cover])
      #expect(original.first?.points == [CGPoint(x: 428, y: 396), CGPoint(x: 1148, y: 730)])
      try scene.drag(134, 287, 612, 280)
      #expect(view.state.history.undone.count == 1)
      let cropped = try view.image.flattened(view.state.history.marks, selection: view.crop)
      let clean = try view.image.flattened([], selection: CGRect(x: 1224, y: 240, width: 296, height: 660))
      #expect(try ScrollFrame(cropped) == ScrollFrame(clean))
      try scene.drag(612, 120, 145.5, 108.5)
      view.state.redo()
      try scene.drag(760, 450, 712.5, 423.5)
      let crop = CGRect(x: 291, y: 217, width: 1134, height: 630)
      #expect(view.crop == crop && view.state.tool == .pen)
      #expect(view.state.history.marks.map(\.tool) == [.rectangle, .cover, .pen])
      let marks = original + [try #require(view.state.history.marks.last)]
      // Cut the independently flattened full image in CGImage's top-left coordinates.
      let full = try view.image.flattened(marks)
      let expected = try #require(full.cropping(to: CGRect(x: 291, y: 273, width: 1134, height: 630)))
      if case .copy = destination {
        try scene.mouse(.leftMouseDown, 401, 220, clicks: 2)
      } else {
        view.export(destination)
      }
      for _ in 0..<150 where scene.controller.capturing {
        try await Task.sleep(for: .milliseconds(20))
      }
      try #require(!scene.controller.capturing && scene.controller.exports == 0)
      let output: CGImage
      switch destination {
      case .recognize: Issue.record("Expected an image export"); return
      case .copy:
        let data = try #require(board.data(forType: .png))
        output = try #require(NSBitmapImageRep(data: data)?.cgImage)
      case .save:
        #expect(board.changeCount == count)
        output = try ShotImage.load(url).original
      case .pin:
        #expect(board.changeCount == count)
        let pin = try #require(scene.controller.pins.panels.first)
        #expect(pin.frame.size == CGSize(width: 567, height: 315))
        output = try #require((pin.contentView as? PinView)?.image)
      }
      #expect(output.width == 1134 && output.height == 630)
      let same = try ScrollFrame(output) == ScrollFrame(expected)
      #expect(same)
    }
  }
}

@Test @MainActor func resizeScrollValidityAndFinalTarget() throws {
  let scene = try ResizeFixture(scrolling: true)
  defer { scene.close() }
  let view = scene.view
  try scene.drag(130.5, 110.5, 192.5, 202.5)
  #expect(!view.state.scrollSizeValid)
  try scene.key(36, "\r")
  #expect(scene.controller.capturing && scene.controller.scrollTask == nil)
  try scene.drag(192, 202, 195.5, 207.5)
  #expect(view.selection == CGRect(x: 131, y: 111, width: 64, height: 96))
  #expect(view.state.scrollSizeValid)
  let window = ScrollTarget(id: 14, pid: 92, frame: CGRect(x: -910, y: 180, width: 300, height: 200))
  let pinned = ScrollTarget(id: 19, pid: getpid(), frame: CGRect(x: -790, y: 248, width: 80, height: 70))
  func area() throws -> CGRect {
    try ScrollTarget.local(view.selection, size: view.bounds.size).offsetBy(dx: -1000, dy: -120)
  }
  let initial = try area()
  #expect(initial == CGRect(x: -869, y: 233, width: 64, height: 96))
  try window.validate(initial, windows: [pinned, window], hit: 14)
  try scene.drag(195, 154, 320, 143)
  let expanded = try area()
  #expect(throws: ScrollFailure.target) {
    try window.validate(expanded, windows: [pinned, window], hit: 14)
  }
  try scene.drag(320, 154, 450, 143)
  let outside = try area()
  #expect(throws: ScrollFailure.target) { try window.validate(outside, windows: [window], hit: 14) }
  try scene.drag(450, 154, 193, 143)
  #expect(!view.state.scrollSizeValid)
  #expect(throws: ScrollFailure.target) { try area() }
  #expect(view.state.history.marks.isEmpty)
}

@Test @MainActor func resizeMaskHandlesAndPreviews() async throws {
  for dark in [false, true] {
    for scrolling in [false, true] {
      let scene = try ResizeFixture(scrolling: scrolling, dark: dark)
      defer { scene.close() }
      let view = scene.view
      func render() throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
      }
      func color(_ rep: NSBitmapImageRep, at p: CGPoint) throws -> NSColor {
        let x = Int(p.x * CGFloat(rep.pixelsWide) / view.bounds.width)
        let y = Int((view.bounds.height - p.y) * CGFloat(rep.pixelsHigh) / view.bounds.height)
        return try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
      }
      try scene.drag(192, 164, 664, 375)
      if !scrolling { try scene.drag(220, 276, 698, 333) }
      let probe = CGPoint(x: 160, y: 250)
      let dim = try color(render(), at: probe)
      try scene.drag(192, 164, 144, 118)
      try scene.mouse(.leftMouseDown, 664, 375)
      try scene.mouse(.leftMouseDragged, 736, 418)
      let live = try render()
      let lit = try color(live, at: probe)
      #expect(lit.redComponent > dim.redComponent)
      #expect(view.crop.size == CGSize(width: 1184, height: 600))
      let active = try color(live, at: CGPoint(x: 736, y: 418))
      #expect(active.blueComponent > active.redComponent)
      try scene.mouse(.leftMouseUp, 736, 418)
      try await Task.sleep(for: .milliseconds(90))
      let rep = try render()
      for handle in SelectionHandle.allCases {
        let p = handle.anchor(in: view.selection)
        let center = try color(rep, at: p)
        #expect(center.redComponent > 0.97 && center.greenComponent > 0.97 && center.blueComponent > 0.97)
        #expect(view.pointer(at: p) === ShotCursor.resize(handle))
      }
      let bar = try scene.toolbar()
      #expect(view.bounds.contains(bar.frame) && bar.frame.maxY <= view.selection.minY - 10)
      if let folder = ProcessInfo.processInfo.environment["FLIT_RESIZE_PREVIEW"] {
        let file = (scrolling ? "scroll-" : "region-") + (dark ? "dark" : "light") + ".png"
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: folder).appending(path: file))
      }
    }
  }
}

@Test func resizeToolbarAndBadgeAvoidHandles() {
  let bounds = CGRect(x: 0, y: 0, width: 880, height: 560)
  let badgeSize = CGSize(width: 184, height: 23)
  let shapes = [
    bounds, bounds.insetBy(dx: 90, dy: 50),
    CGRect(x: 0, y: 0, width: 12, height: 560),
    CGRect(x: 868, y: 548, width: 12, height: 12),
    CGRect(x: 3, y: 2, width: 120, height: 18),
    CGRect(x: 120, y: 552, width: 600, height: 8),
  ]
  for selection in shapes {
    for size in [CGSize(width: 588, height: 84), CGSize(width: 288, height: 48)] {
      let bar = ShotLayout.toolbar(size, selection: selection, bounds: bounds)
      let badge = ShotLayout.badge(badgeSize, selection: selection, bounds: bounds, toolbar: bar)
      #expect(bounds.contains(bar) && bounds.contains(badge))
      #expect(!bar.intersects(badge))
      for handle in SelectionHandle.allCases {
        let point = handle.anchor(in: selection)
        #expect(SelectionHandle.hit(point, in: selection) == handle)
        #expect(!bar.insetBy(dx: -5, dy: -5).contains(point))
        #expect(!badge.insetBy(dx: -5, dy: -5).contains(point))
      }
    }
  }
}

extension ScreenshotBoardTests {
  @Test(.privateBoard) @MainActor func shotPixelEditor() async throws {
    try #require(Preferences.testSuite != nil)
    for editing in [false, true] {
      let scene = try ResizeFixture(dark: editing, editing: editing)
      defer { scene.close() }
      let view = scene.view
      view.review = editing
      if !editing { try scene.drag(86, 134, 788, 480) }
      func preview(_ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["FLIT_COLOR_PREVIEW"] else { return }
        try await Task.sleep(for: .milliseconds(100))
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + (editing ? "-dark" : "-light") + ".png"))
      }
      let state = view.state
      state.tool = .number
      for i in 1...3 {
        state.width = CGFloat(2 + i)
        let x = CGFloat(editing ? 294 : 140), y = CGFloat(112 + i * 74)
        try scene.mouse(.leftMouseDown, x, y, clicks: i)
        try scene.mouse(.leftMouseUp, x, y, clicks: i)
        #expect(state.history.marks.last?.number == i)
      }
      state.undo()
      #expect(state.history.marks.count == 2)
      state.redo()
      #expect(state.history.marks.last?.number == 3)
      try await preview("steps")
      let before = Board.current.changeCount
      let boxes = [CGRect(x: 600, y: 500, width: 100, height: 40)]
      view.applyRedactions(boxes, for: .zero)
      #expect(state.history.marks.count == 3)
      view.applyRedactions(boxes, for: view.crop)
      #expect(state.history.marks.last?.tool == .cover)
      state.undo()
      view.pick(true)
      let p = CGPoint(x: view.imageFrame.minX + view.imageFrame.width * 213 / 880,
        y: view.imageFrame.minY + view.imageFrame.height * 231 / 560)
      try scene.mouse(.leftMouseDown, p.x, p.y, clicks: 2)
      try scene.mouse(.leftMouseUp, p.x, p.y, clicks: 2)
      try scene.key(36, "\r")
      for _ in 0..<100 where state.sample == nil { try await Task.sleep(for: .milliseconds(5)) }
      let picked = try #require(state.sample)
      #expect(picked.hex == ShotColor.sample(view.image.original, at: CGPoint(x: 426, y: 462))?.hex)
      #expect(state.locked && scene.controller.exports == 0 && before == Board.current.changeCount)
      try await preview("picker")
      view.copyColor()
      #expect(Board.current.string(forType: .string) == picked.hex)
      try scene.key(124, "")
      for _ in 0..<100 where state.sample == nil { try await Task.sleep(for: .milliseconds(5)) }
      let next = try #require(state.sample)
      #expect(next.hex == ShotColor.sample(view.image.original, at: CGPoint(x: 427, y: 462))?.hex)
      state.rgb = true
      view.copyColor()
      #expect(Board.current.string(forType: .string) == next.rgb)
      try scene.key(53, "")
      #expect(!state.picking && view.controller != nil)
      view.reset()
      #expect(state.history.marks.isEmpty)
      state.history.add(Mark(tool: .number, points: [.zero], ink: .black, width: 2))
      #expect(state.history.marks.first?.number == 1)
    }
  }
}
