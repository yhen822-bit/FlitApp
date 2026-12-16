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
  #expect(throws: ScrollFailure.alignment) { try stitch.append(ScrollFrame(stripe(50, height: 124))) }
  var periodic = try ScrollStitch(ScrollFrame(stripe(0, period: 12)))
  #expect(throws: ScrollFailure.alignment) { try periodic.append(ScrollFrame(stripe(17, period: 12))) }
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
  let modes = try #require(view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
  modes.selectedSegment = 1
  modes.sendAction(modes.action, to: modes.target)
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
  } catch ScrollFailure.alignment {}
  #expect(events == 0)
  do {
    _ = try await ScrollLoop.run(snapshot: { try stripe(0) },
      scroll: { events += 1; return true }, delay: .zero)
    Issue.record("A stationary view must not produce a long shot")
  } catch ScrollFailure.stationary {}
  #expect(events == 3)
}
