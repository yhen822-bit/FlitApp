import Foundation
import Testing

@testable import Flit

/// A window as a frame is asked of it, in the ways applications have of taking one. Time passes
/// a turn at a time, as the asking waits.
@AXWorker final class SettlingPaneFake: SettlingPane {
  enum Taking {
    /// The frame is had as it is written.
    case atOnce
    /// The frame is had `turns` after it is written.
    case later(turns: Int)
    /// Of the size, the place and the size again that a frame is written as, each is had as
    /// AppKit has it against the frame from before any of them took, cut to the room of the
    /// usable area below or right of where the window stood; the last of each place and each
    /// size is what takes, `turns` after it is written.
    case composed(turns: Int, screen: CGRect)
    /// The place and the height are had at once; the width is the one kept.
    case keeps(width: CGFloat)
    /// Nothing takes.
    case notAtAll
    /// Each writing moves it a point on from where it stands, never where it is asked to go.
    case wanders
    /// The width grows by a point at every reading, and never comes to rest.
    case neverStill
  }

  var stands: CGRect?
  let taking: Taking
  var writes: [CGRect] = []
  /// Whether a writing is taken at all, as one to a window accessibility will not set is not.
  var writable = true
  /// How much time had passed when each writing came.
  private(set) var writtenAt: [Duration] = []
  private let start = ContinuousClock.now
  private(set) var elapsed: Duration = .zero
  private(set) var turns = 0
  private var due: [Int: CGRect] = [:]

  init(_ frame: CGRect, _ taking: Taking) {
    stands = frame
    self.taking = taking
  }

  var now: ContinuousClock.Instant { start + elapsed }

  func frame() -> CGRect? { stands }

  func write(_ rect: CGRect, resize: Bool) -> Bool {
    writes.append(rect)
    writtenAt.append(elapsed)
    guard writable else { return false }
    switch taking {
    case .atOnce:
      stands = rect
    case .keeps(let width):
      stands = CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)
    case .wanders:
      stands = stands.map { CGRect(x: $0.minX + 1, y: $0.minY, width: $0.width, height: $0.height) }
    case .later(let turns):
      due[self.turns + turns] = rect
    case .composed(let turns, let screen):
      guard let now = stands else { break }
      // The size against the top left the window has, cut to the room below and right of it.
      var size = CGRect(x: now.minX, y: now.minY, width: rect.width, height: rect.height)
      if size.maxY > screen.maxY { size.size.height = max(0, screen.maxY - now.minY) }
      if size.maxX > screen.maxX { size.size.width = max(0, screen.maxX - now.minX) }
      // The place against the size the window has.
      due[self.turns + turns] = CGRect(x: rect.minX, y: rect.minY, width: size.width, height: size.height)
    case .notAtAll, .neverStill:
      break
    }
    return true
  }

  /// A reading apart from the last one: the time asked for passes, and a frame due takes.
  func pass(_ duration: Duration) {
    elapsed += duration
    turns += 1
    if let frame = due[turns] { stands = frame }
    if case .neverStill = taking { stands?.size.width += 1 }
  }
}

/// Asks a fake window for a frame, with time passing only as the asking waits.
@AXWorker func asked(
  _ pane: SettlingPaneFake, _ rect: CGRect, resize: Bool = true, until done: @escaping (CGRect) -> Bool,
  pause: Duration = .zero, again: @escaping () -> Bool = { true }
) -> CGRect? {
  Asking.asking(
    pane, rect, resize: resize, until: done, pause: pause, again: again, now: { pane.now },
    pace: { pane.pass($0) })
}

/// Reads a fake window as the asking does, with time passing only as the reading waits.
@AXWorker func reading(
  _ pane: SettlingPaneFake, from: CGRect?, until done: @escaping (CGRect) -> Bool
) -> CGRect? {
  Asking.resting(pane, from: from, until: done, now: { pane.now }, pace: { pane.pass($0) })
}

@AXWorker func near(_ rect: CGRect) -> (CGRect) -> Bool { { $0.isNear(rect) } }

private let screen = CGRect(x: 0, y: 30, width: 1920, height: 989)
private let target = CGRect(x: 0, y: 30, width: 960, height: 989)
private let start = CGRect(x: 300, y: 196, width: 760, height: 512)

@Test @AXWorker func aWindowThatTakesAFrameAtOnceIsAskedOnce() {
  let pane = SettlingPaneFake(start, .atOnce)
  #expect(asked(pane, target, until: near(target)) == target)
  #expect(pane.writes == [target] && pane.turns == 0)
}

@Test @AXWorker func aWindowThatTakesAFrameLaterIsWaitedForAndAskedOnce() {
  // Read back at once, the frame from before the writing would be had as its refusing the frame.
  let pane = SettlingPaneFake(start, .later(turns: 4))
  #expect(asked(pane, target, until: near(target)) == target)
  #expect(pane.writes == [target] && pane.turns == 4)
  #expect(pane.elapsed >= Asking.between * 4 && pane.elapsed < Asking.still)
}

@Test @AXWorker func aReadingWaitsForAFrameThatHasNotChangedYet() {
  let pane = SettlingPaneFake(start, .later(turns: 3))
  _ = pane.write(target, resize: true)
  #expect(pane.stands == start)
  #expect(reading(pane, from: start, until: near(target)) == target)
  #expect(pane.turns == 3)
}

@Test @AXWorker func aReadingIsHadAtOnceWhereTheWindowAlreadyIs() {
  let pane = SettlingPaneFake(target, .atOnce)
  #expect(reading(pane, from: target, until: near(target)) == target)
  #expect(pane.turns == 0)
}

@Test @AXWorker func aReadingOfAWindowThatStandsStillElsewhereEndsWithTheTimeItIsGiven() {
  let pane = SettlingPaneFake(start, .notAtAll)
  #expect(reading(pane, from: start, until: near(target)) == start)
  #expect(pane.elapsed >= Asking.still && pane.elapsed < Asking.settling)
}

@Test @AXWorker func aWindowReadChangedByTheFirstReadingIsHadAtOnce() {
  // One that takes a frame as it is written is not waited for, though it stands short of the
  // frame asked for: it keeps a width, and is had where it stands.
  let pane = SettlingPaneFake(start, .keeps(width: 1000))
  #expect(asked(pane, target, until: near(target)) == CGRect(x: 0, y: 30, width: 1000, height: 989))
  // The asking again follows at once, and waits only for the window to stand still.
  #expect(pane.writtenAt == [.zero, .zero] && pane.elapsed == Asking.still)
}

@Test @AXWorker func aWindowHadAgainstItsOldFrameIsAskedAgainOnceAtRest() {
  // The size is cut to the room below the top the window had from before: asked again from
  // where it then stands, the frame is had whole.
  let pane = SettlingPaneFake(start, .composed(turns: 3, screen: screen))
  #expect(asked(pane, target, until: near(target)) == target)
  #expect(pane.writes == [target, target])
}

@Test @AXWorker func aWindowThatKeepsAWidthIsAskedAgainAndHadAsItStands() {
  let pane = SettlingPaneFake(start, .keeps(width: 1000))
  let wide = CGRect(x: 0, y: 30, width: 1280, height: 989)
  let kept = CGRect(x: 0, y: 30, width: 1000, height: 989)
  #expect(asked(pane, wide, until: near(wide)) == kept)
  // The second asking changes nothing: there is no third.
  #expect(pane.writes == [wide, wide] && pane.writtenAt == [.zero, .zero] && pane.turns == 10)
}

@Test @AXWorker func aWindowThatWillNotBeMovedIsAskedOnceAndHadAsItWas() {
  let pane = SettlingPaneFake(start, .notAtAll)
  #expect(asked(pane, target, until: near(target)) == start)
  #expect(pane.writes == [target])
  // It is given the time to show that it stands still before it is had as refusing.
  #expect(pane.elapsed >= Asking.still && pane.elapsed <= Asking.settling)
}

@Test @AXWorker func aWindowWhoseWritingIsNotTakenIsHadAsUnwritten() {
  let pane = SettlingPaneFake(start, .atOnce)
  pane.writable = false
  #expect(asked(pane, target, until: near(target)) == nil)
  #expect(pane.stands == start)
}

@Test @AXWorker func aWindowThatNeverComesToRestIsHadAsItIsWhenNoTimeIsLeft() {
  let pane = SettlingPaneFake(start, .neverStill)
  let rest = asked(pane, target, until: near(target))
  #expect(rest == pane.stands && rest != start)
  // Still moving when no time is left, it is not asked again.
  #expect(pane.writes.count == 1)
  #expect(pane.elapsed >= Asking.settling && pane.elapsed <= Asking.settling + Asking.between)
}

@Test @AXWorker func askingAgainEndsWhenAgainIsNotHad() {
  let pane = SettlingPaneFake(start, .composed(turns: 1, screen: screen))
  let rest = asked(pane, target, until: near(target), again: { false })
  #expect(rest != target && pane.writes.count == 1)
}

@Test @AXWorker func aPauseLiesBeforeAnAskingAgainAndNotBeforeTheFirst() {
  let atOnce = SettlingPaneFake(start, .atOnce)
  _ = asked(atOnce, target, until: near(target), pause: .milliseconds(80))
  #expect(atOnce.elapsed == .zero)
  let composed = SettlingPaneFake(start, .composed(turns: 1, screen: screen))
  #expect(asked(composed, target, until: near(target), pause: .milliseconds(80)) == target)
  #expect(composed.elapsed >= .milliseconds(80) && composed.writes.count == 2)
}

@Test @AXWorker func askingAgainIsBoundedByChangesAndByTime() {
  // A window that changes at every asking and never as asked: asked four times at the most.
  let wandering = SettlingPaneFake(start, .wanders)
  _ = asked(wandering, target, until: near(target))
  #expect(wandering.writes.count == 4 && wandering.stands?.minX == start.minX + 4)
  // And less, where the pauses before asking again have used up the time there is.
  let slow = SettlingPaneFake(start, .wanders)
  _ = asked(slow, target, until: near(target), pause: .milliseconds(350))
  #expect(slow.writes.count == 3 && slow.elapsed >= Asking.limit)
}

@Test @AXWorker func aFrameIsHadWhereAFrameHasItWithinTheToleranceAsked() {
  let askedFor = CGRect(x: 960, y: 30, width: 960, height: 989)
  let onGrid = CGRect(x: 957, y: 30, width: 957, height: 986)
  #expect(onGrid.isNear(askedFor, by: Asking.onGrid))
  #expect(!onGrid.isNear(askedFor))
  #expect(!CGRect(x: 950, y: 30, width: 959, height: 987).isNear(askedFor, by: Asking.onGrid))
}
