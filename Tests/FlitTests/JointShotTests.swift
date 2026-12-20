import AppKit
import Testing
@testable import Flit

extension ScreenshotBoardTests {
  @Test(.privateBoard) @MainActor func jointShotMasks() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let frame = CGRect(x: -50000, y: 0, width: 880, height: 560)
    for long in [false, true] {
      let ctx = try ShotImage.bitmap(long ? 640 : 1760, long ? 4400 : 1120)
      ctx.setFillColor(gray: 1, alpha: 1)
      ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
      let image = try ShotImage(#require(ctx.makeImage()))
      for destination in [SelectionView.Destination.copy, .pin, .save(
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png"))] {
        let owner = ScreenshotController(pins: PinnedShots(areas: { [frame] }))
        defer {
          owner.finish()
          for panel in owner.pins.panels { panel.close() }
          if case .save(let path) = destination { try? FileManager.default.removeItem(at: path) }
        }
        let panel = owner.prepare(image, frame: frame, editing: long)
        panel.orderFrontRegardless()
        let view = try #require(panel.contentView as? SelectionView)
        view.review = long
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
          panel.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        if !long {
          try event(.leftMouseDown, 110, 120)
          try event(.leftMouseUp, 760, 460)
        }
        let crop = view.crop
        let source = try image.flattened([], selection: crop)
        var draft = ShotRedaction(source: source)
        draft.add(CGRect(x: 160, y: 102, width: 80, height: 58), scale: 1)
        draft.add(CGRect(x: 20, y: 12, width: 40, height: 24), scale: 0.5)
        let confirmation = try await draft.confirm()
        let result = try #require(confirmation)
        view.beginReview(recognize: false)
        let old = try #require(view.reviewID)
        let revision = view.state.history.revision
        view.export()
        #expect(owner.exports == 0)
        view.dismissReview()
        view.beginReview(recognize: false)
        let current = try #require(view.reviewID)
        view.finishReview(result, id: old, region: crop, revision: revision)
        #expect(view.reviewID == current && view.state.history.marks.isEmpty)
        view.finishReview(result, id: current, region: crop, revision: UUID())
        #expect(view.state.history.marks.isEmpty)
        view.beginReview(recognize: false)
        let id = try #require(view.reviewID)
        try await Task.sleep(for: .milliseconds(85))
        view.finishReview(result, id: id, region: crop, revision: revision)
        #expect(view.state.history.marks.count == 1)
        view.state.undo()
        #expect(view.state.history.marks.isEmpty)
        view.state.redo()
        if !long {
          try event(.leftMouseDown, 110, 120)
          try event(.leftMouseDragged, 118, 133)
          try event(.leftMouseUp, 118, 133)
          #expect(view.crop.origin != crop.origin)
        }
        view.state.history.add(Mark(tool: .mosaic, points: [.zero,
          CGPoint(x: image.bounds.width, y: image.bounds.height)], ink: .black, width: 2))
        let expected = result.masks.map {
          $0.offsetBy(dx: crop.minX - view.crop.minX, dy: crop.minY - view.crop.minY)
        }
        let next = try image.flattened(view.state.history.marks, selection: view.crop)
        let verifier = ShotRedaction.Result(image: next, masks: expected)
        #expect(try await verifier.verifies(next))
        view.pick(true)
        let p = CGPoint(x: view.imageFrame.minX + (crop.minX + 200) * view.imageFrame.width / image.bounds.width,
          y: view.imageFrame.minY + (crop.maxY - 130) * view.imageFrame.height / image.bounds.height)
        try event(.leftMouseDown, p.x, p.y)
        try event(.leftMouseUp, p.x, p.y)
        for _ in 0..<100 where view.state.sample == nil { try await Task.sleep(for: .milliseconds(5)) }
        let sample = try #require(view.state.sample)
        #expect(sample.hex == "#000000")
        #expect(ShotColor.sample(sample.tile, at: .zero)?.hex == "#000000")
        view.pick(false)
        view.export(destination)
        for _ in 0..<200 where owner.capturing { try await Task.sleep(for: .milliseconds(15)) }
        try #require(!owner.capturing)
        let output: CGImage
        switch destination {
        case .copy:
          let data = try #require(Board.current.data(forType: .png))
          output = try #require(NSBitmapImageRep(data: data)?.cgImage)
        case .save(let path): output = try ShotImage.load(path).original
        case .recognize: Issue.record("Expected an image export"); return
        case .pin: output = try #require((owner.pins.panels.first?.contentView as? PinView)?.image)
        }
        #expect(try await verifier.verifies(output))
      }
    }
  }

  @Test @MainActor func jointShotCompactReview() async throws {
    _ = NSApplication.shared
    let frame = CGRect(x: -50000, y: 0, width: 480, height: 320)
    let ctx = try ShotImage.bitmap(720, 450)
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 720, height: 450))
    let owner = ScreenshotController(pins: PinnedShots(areas: { [frame] }))
    defer { owner.finish() }
    let panel = owner.prepare(try ShotImage(#require(ctx.makeImage())), frame: frame, editing: true)
    panel.orderFrontRegardless()
    let view = try #require(panel.contentView as? SelectionView)
    view.review = true
    view.beginReview(recognize: false)
    try await Task.sleep(for: .milliseconds(180))
    #expect(owner.reviewing === view)
    let overlay = try #require(view.subviews.last)
    #expect(overlay.frame == view.bounds)
    if let folder = ProcessInfo.processInfo.environment["SHOT_REDACTION_PREVIEW"] {
      view.layoutSubtreeIfNeeded()
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      try #require(rep.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: folder).appendingPathComponent("compact.png"))
    }
    panel.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)))
    #expect(owner.reviewing == nil && owner.capturing && view.state.history.marks.isEmpty)
  }

  @Test @MainActor func jointShotPairChoice() throws {
    _ = NSApplication.shared
    let frame = CGRect(x: -50000, y: 0, width: 160, height: 120)
    let pins = PinnedShots(areas: { [frame] })
    defer { for panel in pins.panels { panel.close() } }
    var images: [CGImage] = []
    for i in 0...2 {
      let ctx = try ShotImage.bitmap(100 + i, 100)
      ctx.setFillColor(gray: CGFloat(i) / 2, alpha: 1)
      ctx.fill(frame.offsetBy(dx: 50000, dy: 0))
      let image = try #require(ctx.makeImage())
      images.append(image)
      pins.show(image, at: frame)
    }
    let panel = pins.panels[0]
    var pairs = 0
    pins.onCompare = { first, second in
      #expect(first === images[0] && second === images[1])
      pairs += 1
    }
    let menu = try #require(panel.controls()?.item(withTitle: Strings.compareShots)?.submenu)
    #expect(menu.numberOfItems == 2)
    menu.performActionForItem(at: 0)
    #expect(pairs == 1)
    pins.panels[1].close()
    menu.performActionForItem(at: 0)
    #expect(pairs == 1)
  }
}
