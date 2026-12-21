import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

@MainActor struct JointOfflineTests {
  @Test func statusMenuOrder() throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let delegate = AppDelegate()
    let menu = delegate.makeStatusMenu(button: nil)
    let pins = delegate.state.shots.pins
    pins.recovery.install(for: pins, in: menu, at: menu.numberOfItems - 2) { true }
    #expect(menu.items.map(\.title) == [
      Strings.launcher, Strings.clipboard, Strings.capture, delegate.state.awake.status,
      Strings.settings, Updates.checkTitle, Strings.pinRecover, "", Strings.quit,
    ])
    try #require(menu.items.count == 9)
    #expect(menu.items[3].submenu?.items.last?.title == AwakeRequest.end)
    #expect(menu.items[4].keyEquivalent == ",")
    #expect(menu.items[6].target === pins && pins.recovery.available)
    #expect(menu.items[7].isSeparatorItem && menu.items[8].keyEquivalent == "q")
    #expect(!delegate.state.awake.active)
  }

  @Test func cropAndMaskedVision() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let canvas = try ShotImage.bitmap(960, 720)
    canvas.setFillColor(gray: 1, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: 960, height: 720))
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 60, nil)
    for (text, y) in [("PUBLIC", 505), ("PRIVATE", 240), ("OUTSIDE", 20)] {
      canvas.textPosition = CGPoint(x: 130, y: y)
      CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
        attributes: [.font: font, .foregroundColor: NSColor.black])), canvas)
    }
    let image = try ShotImage(#require(canvas.makeImage()))
    let crop = CGRect(x: 84, y: 160, width: 798, height: 474)
    for handle in SelectionHandle.allCases {
      let start = handle.anchor(in: crop)
      #expect(SelectionHandle.hit(start, in: crop) == handle)
      let drag = SelectionResize(handle: handle, original: crop, press: start)
      let opposite = CGPoint(x: 2 * crop.midX - start.x, y: 2 * crop.midY - start.y)
      let moved = drag.rect(at: CGPoint(x: start.x + 18, y: start.y - 10), in: image.bounds)
      #expect(moved != crop && image.bounds.contains(moved))
      #expect(SelectionHandle.hit(opposite, in: moved) != nil)
      #expect(drag.rect(at: start, in: image.bounds) == crop)
    }
    let raw = try await ShotOCR.run(image: image, history: MarkHistory(), crop: crop) {
      try await ShotOCR.read(png: $0)
    }
    #expect(raw.text.contains("PUBLIC") && raw.text.contains("PRIVATE") && !raw.text.contains("OUTSIDE"))
    var history = MarkHistory()
    let mask = CGRect(x: 110, y: 200, width: 650, height: 140)
    history.redact([mask], within: crop)
    history.add(Mark(tool: .mosaic, points: [mask.origin, CGPoint(x: mask.maxX, y: mask.maxY)],
      ink: .black, width: 2))
    let filtered = try await ShotOCR.run(image: image, history: history, crop: crop) { data in
      let pixels = try Media.decode(data, maxSize: nil)
      #expect(pixels.width == 798 && pixels.height == 474)
      let check = ShotRedaction.Result(image: pixels,
        masks: [mask.offsetBy(dx: -crop.minX, dy: -crop.minY)])
      #expect(try await check.verifies(pixels))
      if let dir = ProcessInfo.processInfo.environment["FLIT_JOINT_PREVIEW"] {
        try data.write(to: URL(fileURLWithPath: dir).appending(path: "vision-input.png"))
      }
      return try await ShotOCR.read(png: data)
    }
    #expect(filtered.text == "PUBLIC")
  }

  // A recognized result is read-only and closes without a trace. The query under
  // it survives, a later capture or a finished editor drops it or its request.
  @Test(.privateBoard) func shotResultHandoff() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let app = AppState()
    let launcher = Launcher(state: app)
    let owner = app.shots
    defer { owner.finish(); launcher.hide() }
    let board = Board.current
    let initial = board.changeCount
    let frame = CGRect(x: 0, y: 0, width: 960, height: 720)
    let image = try ShotImage(#require(ShotImage.bitmap(800, 400).makeImage()))
    launcher.search.stringValue = "1920x1080"
    launcher.update()
    for _ in 0..<200 where launcher.results.current?.title != "16:9" {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(launcher.results.current?.title == "16:9")
    func escape() throws {
      owner.text.panel.sendEvent(try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: owner.text.panel.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)))
    }
    func waitForResult(_ text: String) async throws {
      for _ in 0..<200 where owner.text.text != text { try await Task.sleep(for: .milliseconds(10)) }
      try #require(owner.text.text == text)
    }

    owner.readShot = { _ in .init(text: "PUBLIC") }
    let capture = owner.prepare(image, frame: frame, editing: true)
    let view = try #require(capture.contentView as? SelectionView)
    #expect(!capture.isVisible && !capture.isKeyWindow && owner.capturing)
    #expect(!owner.text.visible)
    view.recognizeShot()
    try await waitForResult("PUBLIC")
    #expect(!owner.capturing && !capture.isVisible && !capture.isKeyWindow)
    #expect(launcher.search.stringValue == "1920x1080" && launcher.results.current?.title == "16:9")
    #expect(board.changeCount == initial && app.clipboard.entries.isEmpty)
    try escape()
    #expect(!owner.text.visible && board.changeCount == initial)
    #expect(launcher.sendTestKey(kVK_DownArrow))
    #expect(launcher.results.current?.title == "2073600")
    #expect(launcher.sendTestKey(kVK_UpArrow))
    #expect(launcher.results.current?.title == "16:9")
    #expect(board.changeCount == initial && app.catalog.ranking.smart.choices.isEmpty)

    // Cancel the old editor before its asynchronous OCR can complete.
    owner.readShot = { _ in
      try? await Task.sleep(for: .milliseconds(80))
      return .init(text: "OBSOLETE")
    }
    let stale = owner.prepare(image, frame: frame, editing: true)
    let staleView = try #require(stale.contentView as? SelectionView)
    staleView.recognizeShot()
    try #require(staleView.state.readingShot)
    try await Task.sleep(for: .milliseconds(15))
    owner.finish()
    try await Task.sleep(for: .milliseconds(120))
    #expect(!owner.text.visible && !staleView.state.readingShot && !stale.isVisible)
    #expect(launcher.results.current?.title == "16:9")

    launcher.results.history = true
    app.clipboard.entries = [Clip(id: "sample", date: .now, text: "fixture", kind: .text, bytes: 7)]
    launcher.search.stringValue = "fixture"
    launcher.update()
    for _ in 0..<200 where launcher.results.current?.id != "sample" {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(launcher.results.current?.id == "sample")
    owner.readShot = { _ in .init(text: "SAFE") }
    let history = owner.prepare(image, frame: frame, editing: true)
    (history.contentView as? SelectionView)?.recognizeShot()
    try await waitForResult("SAFE")
    try escape()
    #expect(!owner.text.visible && launcher.results.history && launcher.search.stringValue == "fixture")
    #expect(launcher.results.current?.id == "sample")
    #expect(!history.isVisible && board.changeCount == initial)

    // A new capture replaces a result that is still on screen.
    let last = owner.prepare(image, frame: frame, editing: true)
    (last.contentView as? SelectionView)?.recognizeShot()
    try await waitForResult("SAFE")
    owner.prepare(image, frame: frame, editing: true)
    #expect(!owner.text.visible && board.changeCount == initial)
  }
}
