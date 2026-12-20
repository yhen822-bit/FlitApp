import SwiftUI
import Testing
@testable import Flit

private actor DelayedOCR {
  private var wait: CheckedContinuation<Void, Never>?
  var waiting: Bool { wait != nil }
  private(set) var cancelled = false

  func read() async -> SelectionServicesLocal.OCRResult {
    await withCheckedContinuation { wait = $0 }
    cancelled = Task.isCancelled
    return .init(text: "OLD RESULT")
  }

  func release() { wait?.resume(); wait = nil }
}

extension ScreenshotBoardTests {
  @MainActor @Test func shotOCRComposite() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let board = Board.current
    let count = board.changeCount
    for long in [false, true] {
      let height = long ? 4400 : 720
      let canvas = try ShotImage.bitmap(960, height)
      canvas.setFillColor(gray: 1, alpha: 1)
      canvas.fill(CGRect(x: 0, y: 0, width: 960, height: height))
      let font = CTFontCreateWithName("Helvetica-Bold" as CFString, long ? 104 : 60, nil)
      func line(_ text: String, _ y: Int) {
        canvas.textPosition = CGPoint(x: 130, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
          attributes: [.font: font, .foregroundColor: NSColor.black])), canvas)
      }
      line("PUBLIC", height - 215)
      line("PRIVATE", 240)
      if !long { line("OUTSIDE", 20) }
      let image = try ShotImage(#require(canvas.makeImage()))
      let frame = CGRect(x: -50000, y: 0, width: 480, height: 360)
      let suite = "Flit.Test." + UUID().uuidString
      let storage = Preferences(try #require(UserDefaults(suiteName: suite)))
      defer { storage.defaults.removePersistentDomain(forName: suite) }
      var opened = [URL]()
      let host = SelectionHost(storage: storage, web: SelectionServicesWeb { opened.append($0); return true })
      let app = AppState()
      host.attach(app)
      host.preferences.networkEnabled = true
      let owner = app.shots
      defer { owner.finish(); host.cancel() }
      host.ocr("OLD RESULT", anchor: frame)
      for _ in 0..<100 where !host.visible { try await Task.sleep(for: .milliseconds(10)) }
      try #require(host.visible)
      let panel = owner.prepare(image, frame: frame, editing: long)
      panel.appearance = NSAppearance(named: long ? .darkAqua : .aqua)
      panel.orderFrontRegardless()
      let view = try #require(panel.contentView as? SelectionView)
      view.review = long
      #expect(!host.visible && host.toolbar.state == nil)
      #expect(!host.route("selection.key.53"))
      #expect(host.route(SelectionPreferences.shortcutName) && !host.visible)
      func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws {
        panel.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
      }
      if !long {
        try mouse(.leftMouseDown, CGPoint(x: 42, y: 80))
        try mouse(.leftMouseUp, CGPoint(x: 441, y: 317))
      }
      let region = view.crop
      let raw = try await ShotOCR.run(image: image, history: MarkHistory(), crop: region,
        reader: owner.readShot)
      let text = raw.text.uppercased()
      #expect(text.contains("PUBLIC") && text.contains("PRIVATE") && !text.contains("OUTSIDE"))
      let delayed = DelayedOCR()
      owner.readShot = { _ in await delayed.read() }
      view.recognizeShot()
      for _ in 0..<200 {
        if await delayed.waiting { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(await delayed.waiting)
      view.beginReview(recognize: false)
      let id = try #require(view.reviewID)
      var draft = ShotRedaction(source: try image.flattened([], selection: region))
      let mask = CGRect(x: 100 - region.minX, y: 200 - region.minY, width: 670, height: 165)
      draft.add(draft.preview(mask, scale: 1), scale: 1)
      let confirmed = try await draft.confirm()
      view.finishReview(confirmed, id: id, region: region, revision: view.state.history.revision)
      await delayed.release()
      for _ in 0..<100 {
        if await delayed.cancelled { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(await delayed.cancelled)
      #expect(!host.visible && !view.state.readingShot && owner.capturing)
      owner.readShot = { data in
        let decoded = try Media.decode(data, maxSize: nil)
        let check = ShotRedaction.Result(image: decoded, masks: [mask])
        #expect(try await check.verifies(decoded))
        return try await SelectionServicesLocal.recognize(png: data)
      }
      try await Task.sleep(for: .milliseconds(160))
      view.layoutSubtreeIfNeeded()
      func find(_ node: NSView) -> ShotHintAnchor? {
        if let anchor = node as? ShotHintAnchor, anchor.label == Strings.readShot { return anchor }
        for child in node.subviews { if let anchor = find(child) { return anchor } }
        return nil
      }
      let button = try #require(find(view))
      let rect = view.convert(button.bounds, from: button)
      #expect(view.bounds.contains(rect))
      let point = CGPoint(x: rect.midX, y: rect.midY)
      try mouse(.mouseMoved, point)
      #expect(view.hint?.label == Strings.readShot)
      if let path = ProcessInfo.processInfo.environment["FLIT_OCR_PREVIEW"] {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(long ? "dark.png" : "light.png"))
      }
      try mouse(.leftMouseDown, point)
      try await Task.sleep(for: .milliseconds(25))
      try mouse(.leftMouseUp, point)
      for _ in 0..<500 where owner.capturing { try await Task.sleep(for: .milliseconds(10)) }
      for _ in 0..<200 where !host.visible { try await Task.sleep(for: .milliseconds(10)) }
      let state = try #require(host.toolbar.state)
      #expect(state.result == .value("PUBLIC", canReplace: false))
      #expect(!state.controls.contains(.replace))
      #expect(!state.actions.contains { $0.id.hasPrefix("link.") ||
        [SelectionTools.Action.openURL.id, SelectionTools.Action.lookupIP.id,
         SelectionTools.Action.revealPath.id].contains($0.id) })
      #expect(host.toolbar.request == nil && opened.isEmpty)
      if let path = ProcessInfo.processInfo.environment["FLIT_OCR_PREVIEW"] {
        let bar = SelectionUIBar(state: state) { _ in }
          .padding(18).background(long ? Color(white: 0.16) : Color(white: 0.93))
          .environment(\.colorScheme, long ? .dark : .light)
        let ui = NSHostingView(rootView: bar)
        ui.frame = CGRect(x: 0, y: 0, width: state.size.width + 36, height: state.size.height + 36)
        ui.layoutSubtreeIfNeeded()
        let rep = try #require(ui.bitmapImageRepForCachingDisplay(in: ui.bounds))
        ui.cacheDisplay(in: ui.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:]))
          .write(to: URL(fileURLWithPath: path).appendingPathComponent(long ? "bar-dark.png" : "bar-light.png"))
      }
      #expect(host.route("selection.key.53"))
      #expect(!host.visible && host.toolbar.state == nil)
      #expect(!owner.capturing && owner.pins.panels.isEmpty)
      #expect(board.changeCount == count)
    }
  }

  @MainActor @Test func shotOCRInvalidation() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let board = Board.current
    let count = board.changeCount
    let image = try ShotImage(#require(ShotImage.bitmap(800, 450).makeImage()))
    let area = CGRect(x: -50000, y: 0, width: 800, height: 450)
    let owner = ScreenshotController(pins: PinnedShots(areas: { [area] }))
    defer { owner.finish() }
    let host = SelectionHost()
    owner.selectionHost = host
    defer { host.cancel() }
    let panel = owner.prepare(image, frame: area)
    panel.orderFrontRegardless()
    let view = try #require(panel.contentView as? SelectionView)
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
      panel.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    }
    try mouse(.leftMouseDown, 50, 100)
    try mouse(.leftMouseUp, 720, 400)
    for action in 0...5 {
      let delayed = DelayedOCR()
      owner.readShot = { _ in await delayed.read() }
      view.recognizeShot()
      for _ in 0..<100 {
        if await delayed.waiting { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(await delayed.waiting)
      switch action {
      case 0:
        try mouse(.leftMouseDown, 140, 220)
        try mouse(.leftMouseDragged, 300, 250)
        try mouse(.leftMouseUp, 300, 250)
      case 1:
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
          modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: panel.windowNumber, context: nil, characters: "z",
          charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
        #expect(view.handle(key))
        #expect(view.state.history.marks.isEmpty)
      case 2:
        try mouse(.leftMouseDown, 50, 100)
        try mouse(.leftMouseUp, 80, 135)
      case 3:
        view.reset()
        try mouse(.leftMouseDown, 50, 100)
        try mouse(.leftMouseUp, 720, 400)
      case 4: view.recognizeShot()
      default: owner.finish()
      }
      await delayed.release()
      for _ in 0..<100 {
        if await delayed.cancelled { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(await delayed.cancelled)
      #expect(!host.visible && !view.state.readingShot && board.changeCount == count)
    }
  }
}

@Test func shotOCRReadingOrder() {
  typealias Piece = ShotOCR.Fragment
  #expect(ShotOCR.joined([]).isEmpty)
  let pieces = [
    Piece(x: 0.6, y: 125, height: 20, text: "two"),
    Piece(x: 0.1, y: 103, height: 20, text: "row"),
    Piece(x: 0.6, y: 100, height: 20, text: "one"),
    Piece(x: 0.1, y: 127, height: 20, text: "row"),
  ]
  #expect(ShotOCR.joined(pieces) == "row one\nrow two")
}

@Test func shotOCRLongMaskedSeam() async throws {
  let height = 11_520
  let canvas = try ShotImage.bitmap(1000, height)
  canvas.setFillColor(gray: 1, alpha: 1)
  canvas.fill(CGRect(x: 0, y: 0, width: 1000, height: height))
  let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 48, nil)
  for (text, baseline) in [("ALPHA", 80), ("BRAVO", 2064), ("SECRET", 4112), ("OMEGA", 11460)] {
    canvas.textPosition = CGPoint(x: 130, y: height - baseline)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
      attributes: [.font: font, .foregroundColor: NSColor.black])), canvas)
  }
  let image = try ShotImage(#require(canvas.makeImage()))
  var history = MarkHistory()
  history.redact([CGRect(x: 0, y: height - 4192, width: 1000, height: 192)], within: image.bounds)
  let result = try await ShotOCR.run(image: image, history: history, crop: image.bounds) {
    try await SelectionServicesLocal.recognize(png: $0, reader: ShotOCR.recognize)
  }
  #expect(result.text.uppercased().split(separator: "\n") == ["ALPHA", "BRAVO", "OMEGA"])
}
