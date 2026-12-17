import AppKit
import Testing
@testable import Flit

private func stripe(_ offset: Int, height: Int = 120, period: Int = 251) throws -> CGImage {
  let ctx = try ShotImage.bitmap(83, height)
  for row in 0..<height {
    ctx.setFillColor(CGColor(red: CGFloat((offset + row) % period) / 255, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: height - row - 1, width: 83, height: 1))
  }
  return try #require(ctx.makeImage())
}

@Test func scrollOverlapAndLimits() throws {
  let first = try ScrollFrame(stripe(0))
  var stitch = ScrollStitch(first)
  #expect(try !stitch.append(first))
  #expect(throws: ScrollFailure.stationary) { try stitch.result() }
  #expect(try stitch.append(ScrollFrame(stripe(44))))
  #expect(try stitch.append(ScrollFrame(stripe(45))))
  #expect(try ScrollFrame(stitch.result().original) == ScrollFrame(stripe(0, height: 165)))
  #expect(throws: ScrollFailure.alignment) { try stitch.append(ScrollFrame(stripe(145))) }
  #expect(throws: ScrollFailure.dimensions) { try stitch.append(ScrollFrame(stripe(50, height: 124))) }
  var periodic = try ScrollStitch(ScrollFrame(stripe(0, period: 12)))
  #expect(throws: ScrollFailure.ambiguous) { try periodic.append(ScrollFrame(stripe(17, period: 12))) }
  var limited = ScrollStitch(first, pixelLimit: 121 * 83)
  #expect(throws: ScrollFailure.limit) { try limited.append(ScrollFrame(stripe(2))) }
  #expect(limited.height == 120)
}

@Test func scrollBoundsAndOcclusion() throws {
  let size = CGSize(width: 800, height: 600)
  let local = try ScrollTarget.local(CGRect(x: 8.5, y: 23.7, width: 100, height: 150), size: size)
  #expect(local == CGRect(x: 9, y: 427, width: 99, height: 149))
  #expect(throws: ScrollFailure.target) { try ScrollTarget.local(local.offsetBy(dx: -50, dy: 0), size: size) }
  let area = local.offsetBy(dx: -800, dy: -300)
  let window = ScrollTarget(id: 8, pid: 12, frame: CGRect(origin: CGPoint(x: -800, y: -300), size: size))
  let blocking = ScrollTarget(id: 7, pid: 16, frame: area.offsetBy(dx: 10, dy: 0))
  #expect(try ScrollTarget.resolve(area, in: [window, blocking]) == window)
  for blocker in [
    ScrollTarget(id: 10, pid: getpid(), frame: window.frame),
    ScrollTarget(id: 11, pid: getpid(), frame: area.offsetBy(dx: area.width - 1, dy: 0), layer: 3),
    ScrollTarget(id: 12, pid: 42, frame: window.frame, layer: 3),
  ] {
    #expect(throws: ScrollFailure.target) { try ScrollTarget.resolve(area, in: [blocker, window]) }
    #expect(throws: ScrollFailure.target) {
      try window.validate(area, windows: [blocker, window], hit: Int(window.id))
    }
  }
  #expect(throws: ScrollFailure.target) { try ScrollTarget.resolve(area, in: [blocking, window]) }
}

@Test @MainActor func scrollEndStopAndCancel() async throws {
  var steps = 0
  let image = try await ScrollLoop.run(snapshot: { try stripe(min(steps, 2) * 32) },
    scroll: { steps += 1; return true }, delay: .zero)
  #expect(steps == 5)
  #expect(try ScrollFrame(image.original) == ScrollFrame(stripe(0, height: 184)))
  steps = 0
  let stopped = try await ScrollLoop.run(snapshot: { try stripe(steps * 21) },
    scroll: { if steps == 1 { return false }; steps += 1; return true }, delay: .zero)
  #expect(stopped.original.height == 141)
  let task = Task {
    try await ScrollLoop.run(snapshot: { try stripe(0) },
      scroll: { steps += 1; return true }, delay: .zero)
  }
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(steps == 1)
}

@Test @MainActor func scrollModeIsPerSession() throws {
  _ = NSApplication.shared
  let controller = ScreenshotController()
  defer { controller.finish() }
  let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
  let image = try ShotImage(stripe(0))
  let panel = controller.prepare(image, frame: frame)
  let view = try #require(panel.contentView as? SelectionView)
  #expect(!view.scrolling)
  let modes = try #require(view.subviews.compactMap { $0 as? ShotModeBar }.first)
  let button = try #require(modes.subviews.compactMap { $0 as? NSButton }.last)
  button.performClick(nil)
  #expect(view.scrolling)
  controller.finish()
  let next = controller.prepare(image, frame: frame)
  #expect((next.contentView as? SelectionView)?.scrolling == false)
}

@Test @MainActor func scrollUnstableAndStationaryFailClosed() async throws {
  var captures = 0
  var events = 0
  do {
    _ = try await ScrollLoop.run(snapshot: {
      captures += 1
      return try stripe(captures)
    }, scroll: { events += 1; return true }, delay: .zero)
    Issue.record("An unstable initial frame must fail")
  } catch ScrollFailure.unstable {}
  #expect(events == 0)
  do {
    _ = try await ScrollLoop.run(snapshot: { try stripe(0) },
      scroll: { events += 1; return true }, delay: .zero)
    Issue.record("A stationary view must not produce a long shot")
  } catch ScrollFailure.stationary {}
  #expect(events == 3)
}

@Test func scrollPinnedWindowRequiresMatchingHit() throws {
  let frame = CGRect(x: -1024, y: -400, width: 1024, height: 800)
  let area = frame.insetBy(dx: 60, dy: 40)
  let target = ScrollTarget(id: 4, pid: 1, frame: frame)
  try target.validate(area, windows: [target], hit: 4)
  for blocked in [0, 8] {
    #expect(throws: ScrollFailure.target) {
      try target.validate(area, windows: [target], hit: blocked)
    }
  }
  for changed in [ScrollTarget(id: 4, pid: 2, frame: frame),
                  ScrollTarget(id: 4, pid: 1, frame: frame.offsetBy(dx: 1, dy: 0))] {
    #expect(throws: ScrollFailure.target) {
      try target.validate(area, windows: [changed], hit: 4)
    }
  }
}

@MainActor
private final class StripeSource: ScrollSource {
  enum Scenario: CaseIterable { case bottom, stop, cancel, failure }
  let scenario: Scenario
  weak var controller: ScreenshotController?
  var steps = 0
  var captures = 0
  var errors = [String]()
  var selection: CGRect?

  init(_ scenario: Scenario) { self.scenario = scenario }

  func scroll() throws { steps += 1 }

  func snapshot() async throws -> CGImage {
    captures += 1
    if steps == 2 && captures == 7 {
      switch scenario {
      case .bottom: break
      case .stop: controller?.stopScrolling()
      case .failure: throw ScrollFailure.target
      case .cancel:
        controller?.finish()
        // Simulate a late system callback after the next session has started.
        let image = try ShotImage(stripe(0))
        controller?.prepare(image, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
      }
    }
    return try stripe(min(steps * 42, 109))
  }
}

@Test @MainActor func scrollControllerFromSelectionToPNG() async throws {
  _ = NSApplication.shared
  let screen = try #require(NSScreen.screens.first)
  for scenario in StripeSource.Scenario.allCases {
    let source = StripeSource(scenario)
    let controller = ScreenshotController(makeSource: { _, selection, _ in
      source.selection = selection
      return source
    }, reportFailure: { source.errors.append($0) })
    defer { controller.finish() }
    source.controller = controller
    let panel = controller.prepare(try ShotImage(stripe(0)), frame: screen.frame)
    let view = try #require(panel.contentView as? SelectionView)
    controller.setScrolling(true)
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
        clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 150, y: 200)))
    let final = CGPoint(x: 233, y: 320)
    if scenario == .bottom {
      let initial = CGPoint(x: 318, y: 365)
      view.mouseUp(with: try mouse(.leftMouseUp, initial))
      view.mouseDown(with: try mouse(.leftMouseDown, initial))
      view.mouseDragged(with: try mouse(.leftMouseDragged, final))
      view.startScroll()
      #expect(controller.scrollTask == nil)
    }
    view.mouseUp(with: try mouse(.leftMouseUp, final))
    view.startScroll()
    #expect(ScreenshotController.activeScrollControls == CGWindowID(panel.windowNumber))
    // Late events from the old selection cannot alter a running capture.
    view.mouseDown(with: try mouse(.leftMouseDown, final))
    view.mouseDragged(with: try mouse(.leftMouseDragged, .zero))
    view.mouseUp(with: try mouse(.leftMouseUp, .zero))
    #expect(view.selection == CGRect(x: 150, y: 200, width: 83, height: 120))
    let job = try #require(controller.scrollTask)
    await job.value
    #expect(source.selection == CGRect(x: 150, y: 200, width: 83, height: 120))
    #expect(controller.scrollTask == nil)
    #expect(controller.pins.capturing == (scenario != .failure))
    #expect(view.controller == nil)
    #expect(!panel.isVisible)
    #expect(source.steps == (scenario == .bottom ? 6 : 2))
    #expect(source.errors == (scenario == .failure ? [Strings.scrollTarget] : []))
    switch scenario {
    case .failure, .cancel:
      #expect(controller.scrollPreview == nil)
      #expect(controller.capturing == (scenario == .cancel))
      #expect(source.captures == 7)
    case .stop, .bottom:
      let height = scenario == .bottom ? 229 : 204
      let preview = try #require(controller.scrollPreview)
      #expect(preview.review && preview.editing)
      #expect(preview.crop == CGRect(x: 0, y: 0, width: 83, height: height))
      let png = try preview.image.png([], selection: preview.crop)
      let bitmap = try #require(NSBitmapImageRep(data: png)?.cgImage)
      #expect(try ScrollFrame(bitmap) == ScrollFrame(stripe(0, height: height)))
    }
  }
}
