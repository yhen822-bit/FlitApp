import Foundation
import Testing

@testable import Flit

/// A window on a screen that keeps a minimum width, as an application's does, or a maximum.
@AXWorker final class SplitPaneFake: SplitPane {
  var frame: CGRect?
  let minimum: CGFloat?
  let maximum: CGFloat?
  var refuses = false
  var refusesBack = false
  var moves: [CGRect] = []

  init(_ frame: CGRect, minimum: CGFloat? = nil, maximum: CGFloat? = nil) {
    self.frame = frame
    self.minimum = minimum
    self.maximum = maximum
  }

  var current: CGRect? { frame }

  func place(_ side: WindowCommand, width: CGFloat, screen: ScreenArea, options: WindowOptions) -> CGRect? {
    if refuses { return nil }
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let kept = min(max(width, minimum ?? 0), maximum ?? .greatestFiniteMagnitude)
    guard let target = screen.anchored(
      side, size: CGSize(width: kept, height: region.height), edge: options.edge)
    else { return nil }
    moves.append(target)
    frame = target
    return target
  }

  func putBack(_ rect: CGRect) -> Bool {
    moves.append(rect)
    guard !refusesBack else { return false }
    frame = rect
    return true
  }
}

@AXWorker func wideScreen() -> ScreenArea {
  ScreenArea(displayID: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
}

@Test @AXWorker func splitYieldsToAForcedWidth() {
  // The right window asks for a third and keeps 700: it stays at its edge, and the left takes
  // the rest. Nothing overlaps.
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 1280, height: 989))
  let right = SplitPaneFake(CGRect(x: 520, y: 268, width: 760, height: 512), minimum: 700)
  let outcome = Splitter.step(
    side: .right, asked: 640, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: false)
  #expect(
    outcome
      == .applied(
        driving: CGRect(x: 1220, y: 30, width: 700, height: 989),
        partner: CGRect(x: 0, y: 30, width: 1220, height: 989)))
  #expect(left.moves.count == 1 && right.moves.count == 1)
  #expect(left.frame!.maxX == right.frame!.minX)
}

@Test @AXWorker func splitYieldsToAKnownPartnerMinimum() {
  // The left asks for two thirds while the right is known to keep 700: the left takes what is
  // left of that, and the right, already there, is not moved.
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 640, height: 989))
  let right = SplitPaneFake(CGRect(x: 1220, y: 30, width: 700, height: 989), minimum: 700)
  let outcome = Splitter.step(
    side: .left, asked: 1280, available: 1920, driving: left, partner: right, partnerMinimum: 700,
    screen: screen, options: .init(), link: false)
  #expect(
    outcome
      == .applied(driving: CGRect(x: 0, y: 30, width: 1220, height: 989), partner: nil))
  #expect(left.moves.count == 1 && right.moves.isEmpty)
  #expect(Splitter.width(asked: 1280, available: 1920, partnerMinimum: 700) == 1220)
  #expect(Splitter.width(asked: 1280, available: 1920, partnerMinimum: 640) == 1280)
  #expect(Splitter.width(asked: 960, available: 1920, partnerMinimum: nil) == 960)
}

@Test @AXWorker func splitLeavesThePartnerAloneWithoutAForcedWidth() {
  // A step that is met leaves the other window where it is: no minimum is in the way.
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 1280, height: 989))
  let right = SplitPaneFake(CGRect(x: 520, y: 268, width: 760, height: 512))
  let outcome = Splitter.step(
    side: .right, asked: 960, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: false)
  #expect(outcome == .applied(driving: CGRect(x: 960, y: 30, width: 960, height: 989), partner: nil))
  #expect(left.moves.isEmpty && left.frame == CGRect(x: 0, y: 30, width: 1280, height: 989))
}

@Test @AXWorker func splitPutsBothBackWhenCrowded() {
  // Two windows that each keep a thousand cannot share 1920: both are where they were.
  let screen = wideScreen()
  let start = CGRect(x: 520, y: 268, width: 760, height: 512)
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 1280, height: 989), minimum: 1000)
  let right = SplitPaneFake(start, minimum: 1000)
  let outcome = Splitter.step(
    side: .right, asked: 960, available: 1920, driving: right, partner: left, partnerMinimum: 1000,
    screen: screen, options: .init(), link: false)
  #expect(outcome == .crowded)
  #expect(right.frame == start && left.frame == CGRect(x: 0, y: 30, width: 1280, height: 989))
  #expect(right.moves.last == start && left.moves.last == CGRect(x: 0, y: 30, width: 1280, height: 989))
  // The same when the driving window keeps more than the screen leaves it.
  let narrow = SplitPaneFake(start, minimum: 1000)
  let wide = SplitPaneFake(CGRect(x: 0, y: 30, width: 960, height: 989), minimum: 960)
  let second = Splitter.step(
    side: .right, asked: 640, available: 1920, driving: narrow, partner: wide, partnerMinimum: 960,
    screen: screen, options: .init(), link: false)
  #expect(second == .crowded && narrow.frame == start)
}

@Test @AXWorker func splitPutsBothBackWhenAWindowCannotMove() {
  let screen = wideScreen()
  let start = CGRect(x: 520, y: 268, width: 760, height: 512)
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 1280, height: 989))
  let right = SplitPaneFake(start, minimum: 700)
  right.refuses = true
  let outcome = Splitter.step(
    side: .right, asked: 640, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: false)
  #expect(outcome == .failed && right.frame == start && left.moves.isEmpty)
  right.refuses = false
  left.refuses = true
  let second = Splitter.step(
    side: .right, asked: 640, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: false)
  #expect(second == .failed && right.frame == start && left.moves.isEmpty)
  #expect(right.moves.last == start)
}

@Test @AXWorker func splitKeepsGapAndEdge() {
  let screen = wideScreen()
  let options = WindowOptions(edge: 3, gap: 7)
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 1280, height: 989))
  let right = SplitPaneFake(CGRect(x: 520, y: 268, width: 760, height: 512), minimum: 700)
  let outcome = Splitter.step(
    side: .right, asked: 636, available: 1907, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: options, link: false)
  let moved = CGRect(x: 1917 - 700, y: 33, width: 700, height: 983)
  let gave = CGRect(x: 3, y: 33, width: 1907 - 700, height: 983)
  #expect(outcome == .applied(driving: moved, partner: gave))
  #expect(left.frame!.maxX + 7 == right.frame!.minX)
  #expect(right.frame!.maxX == 1917 && left.frame!.minX == 3)
}

@Test func sideLayoutsFindTheLatestUnchangedWindowOnTheOtherSide() {
  let wide = ScreenArea(displayID: 1, frame: .zero, visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
  let other = ScreenArea(displayID: 2, frame: .zero, visible: CGRect(x: -1280, y: 0, width: 1280, height: 800))
  var frames: [String: CGRect] = ["a": CGRect(x: 0, y: 30, width: 960, height: 989), "b": CGRect(x: 960, y: 30, width: 960, height: 989), "c": CGRect(x: 0, y: 30, width: 640, height: 989)]
  var shown: Set<String> = ["a", "b", "c"]
  var sides = SideLayouts<String>()
  let current: (String) -> CGRect? = { frames[$0] }
  let onScreen: (String) -> Bool = { shown.contains($0) }
  sides.record("a", SideLayout(side: .left, screen: wide, frame: frames["a"]!, asked: 960, minimum: nil))
  sides.record("b", SideLayout(side: .right, screen: wide, frame: frames["b"]!, asked: 960, minimum: nil))
  #expect(sides.partner(on: wide, of: .right, otherThan: nil, current: current, onScreen: onScreen)?.key == "a")
  #expect(sides.partner(on: wide, of: .left, otherThan: nil, current: current, onScreen: onScreen)?.key == "b")
  // The latest window on the other side is the partner; an earlier one is left alone.
  sides.record("c", SideLayout(side: .left, screen: wide, frame: frames["c"]!, asked: 640, minimum: nil))
  #expect(sides.partner(on: wide, of: .right, otherThan: nil, current: current, onScreen: onScreen)?.key == "c")
  #expect(sides.partner(on: wide, of: .left, otherThan: nil, current: current, onScreen: onScreen)?.key == "b")
  // A window changed by hand is let go, and the one before it is not taken instead.
  frames["c"] = frames["c"]!.offsetBy(dx: 40, dy: 0)
  #expect(sides.partner(on: wide, of: .right, otherThan: nil, current: current, onScreen: onScreen)?.key == "a")
  #expect(sides.layout("c") == nil)
  // Another screen is not this pair; neither is a window that is not on screen now.
  sides.record(
    "d", SideLayout(side: .left, screen: other, frame: CGRect(x: -1280, y: 0, width: 640, height: 800), asked: 640, minimum: nil))
  frames["d"] = CGRect(x: -1280, y: 0, width: 640, height: 800)
  shown.insert("d")
  #expect(sides.partner(on: wide, of: .right, otherThan: nil, current: current, onScreen: onScreen)?.key == "a")
  #expect(sides.partner(on: other, of: .right, otherThan: nil, current: current, onScreen: onScreen)?.key == "d")
  shown.remove("a")
  #expect(sides.partner(on: wide, of: .right, otherThan: nil, current: current, onScreen: onScreen) == nil)
  #expect(sides.layout("a") != nil)
  // What cannot be read is not confirmed, and nothing older is guessed in its place.
  shown.insert("a")
  sides.record(
    "e", SideLayout(side: .left, screen: wide, frame: CGRect(x: 0, y: 30, width: 1280, height: 989), asked: 1280, minimum: nil))
  let unreadable: (String) -> CGRect? = { $0 == "e" ? nil : frames[$0] }
  #expect(sides.partner(on: wide, of: .right, otherThan: nil, current: unreadable, onScreen: onScreen) == nil)
  #expect(sides.layout("e") != nil)
  sides.remove("e")
  #expect(sides.partner(on: wide, of: .right, otherThan: nil, current: current, onScreen: onScreen)?.key == "a")
}

@Test func aWindowIsNeverItsOwnPartner() {
  // A window Flit put on the right, asked for the left side: the one on the right is itself.
  let wide = ScreenArea(displayID: 1, frame: .zero, visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
  var frames: [String: CGRect] = ["a": CGRect(x: 960, y: 30, width: 960, height: 989)]
  var sides = SideLayouts<String>()
  let current: (String) -> CGRect? = { frames[$0] }
  let onScreen: (String) -> Bool = { _ in true }
  sides.record("a", SideLayout(side: .right, screen: wide, frame: frames["a"]!, asked: 960, minimum: nil))
  #expect(sides.partner(on: wide, of: .left, otherThan: "a", current: current, onScreen: onScreen) == nil)
  #expect(sides.layout("a") != nil)
  // With another window on the right, each of the two is the partner of the other.
  frames["b"] = CGRect(x: 960, y: 268, width: 760, height: 512)
  sides.record("b", SideLayout(side: .right, screen: wide, frame: frames["b"]!, asked: 960, minimum: nil))
  #expect(sides.partner(on: wide, of: .left, otherThan: "a", current: current, onScreen: onScreen)?.key == "b")
  #expect(sides.partner(on: wide, of: .left, otherThan: "b", current: current, onScreen: onScreen)?.key == "a")
}

@Test @AXWorker func aStepFindsItsLayoutOnlyWhereTheWindowTakesItsSide() {
  // A pair, each with half. Asked for the right half again, the right window in place stays;
  // one that kept its width but was moved off its edge by hand, or is no longer the full
  // height, is not that layout, and the step places it.
  let screen = wideScreen()
  let left = CGRect(x: 0, y: 30, width: 960, height: 989)
  let there = CGRect(x: 960, y: 30, width: 960, height: 989)
  func step(_ frame: CGRect, _ other: CGRect? = left, available: CGFloat = 1920, link: Bool = true, edge: CGFloat = 0)
    -> Bool
  {
    Splitter.stepInPlace(
      frame, side: .right, width: available / 2, screen: screen, edge: edge, other: other, available: available, link: link)
  }
  #expect(step(there))
  #expect(!step(CGRect(x: 300, y: 30, width: 960, height: 989)))
  #expect(!step(CGRect(x: 960, y: 30, width: 960, height: 900)))
  #expect(!step(CGRect(x: 960, y: 60, width: 960, height: 989)))
  // Linked, the other window must have the rest; not linked, its width is not looked at.
  let wider = CGRect(x: 0, y: 30, width: 1280, height: 989)
  #expect(!step(there, wider))
  #expect(step(there, wider, link: false))
  // With an edge margin, the usable area is inside it.
  #expect(
    step(
      CGRect(x: 960, y: 38, width: 952, height: 973), CGRect(x: 8, y: 38, width: 952, height: 973),
      available: 1904, edge: 8))
  #expect(!step(CGRect(x: 960, y: 38, width: 952, height: 973), nil, available: 1904, edge: 8))
}

@Test @AXWorker func linkedPairSharesTheWidth() {
  // Linked, a step met on one window gives the other the rest of the width.
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 1280, height: 989))
  let right = SplitPaneFake(CGRect(x: 520, y: 268, width: 760, height: 512))
  let outcome = Splitter.step(
    side: .right, asked: 960, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: true)
  #expect(
    outcome
      == .applied(
        driving: CGRect(x: 960, y: 30, width: 960, height: 989),
        partner: CGRect(x: 0, y: 30, width: 960, height: 989)))
  #expect(left.moves.count == 1 && right.moves.count == 1)
  // The other window already has the rest: it is not moved.
  let again = Splitter.step(
    side: .right, asked: 960, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: true)
  #expect(again == .applied(driving: CGRect(x: 960, y: 30, width: 960, height: 989), partner: nil))
  #expect(left.moves.count == 1)
}

@Test @AXWorker func linkedPairGivesWayWhenThePartnerKeepsMore() {
  // The left is not known to keep a width: the right takes its two thirds first, the left
  // keeps 900 when asked for a third, and the right gives way once.
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 960, height: 989), minimum: 900)
  let right = SplitPaneFake(CGRect(x: 960, y: 30, width: 960, height: 989))
  let outcome = Splitter.step(
    side: .right, asked: 1280, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: true)
  #expect(
    outcome
      == .applied(
        driving: CGRect(x: 900, y: 30, width: 1020, height: 989),
        partner: CGRect(x: 0, y: 30, width: 900, height: 989)))
  #expect(left.moves.count == 1 && right.moves.count == 2)
  #expect(left.frame!.maxX == right.frame!.minX)
  // Two that each keep a thousand cannot share the screen: both are where they were.
  let wide = SplitPaneFake(CGRect(x: 0, y: 30, width: 1280, height: 989), minimum: 1000)
  let other = SplitPaneFake(CGRect(x: 520, y: 268, width: 760, height: 512), minimum: 1000)
  let crowded = Splitter.step(
    side: .right, asked: 960, available: 1920, driving: other, partner: wide, partnerMinimum: 1000,
    screen: screen, options: .init(), link: true)
  #expect(crowded == .crowded)
  #expect(other.frame == CGRect(x: 520, y: 268, width: 760, height: 512))
  #expect(wide.frame == CGRect(x: 0, y: 30, width: 1280, height: 989))
}

@Test @AXWorker func swapExchangesSidesAndKeepsWidths() {
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 1220, height: 989), minimum: 700)
  let right = SplitPaneFake(CGRect(x: 1220, y: 30, width: 700, height: 989), minimum: 700)
  let outcome = Splitter.swap(driving: left, partner: right, side: .left, screen: screen, options: .init())
  #expect(
    outcome
      == .applied(
        driving: CGRect(x: 700, y: 30, width: 1220, height: 989),
        partner: CGRect(x: 0, y: 30, width: 700, height: 989)))
  #expect(left.frame!.maxX == 1920 && right.frame!.minX == 0 && right.frame!.maxX == left.frame!.minX)
  // A window that cannot be moved leaves both where they were.
  right.refuses = true
  let start = CGRect(x: 700, y: 30, width: 1220, height: 989)
  let failed = Splitter.swap(driving: left, partner: right, side: .right, screen: screen, options: .init())
  #expect(failed == .failed && left.frame == start && right.frame == CGRect(x: 0, y: 30, width: 700, height: 989))
}

@Test @AXWorker func pairRestorePutsBothBackOrNeither() {
  let a = CGRect(x: 140, y: 188, width: 760, height: 512)
  let b = CGRect(x: 520, y: 268, width: 760, height: 512)
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 960, height: 989))
  let right = SplitPaneFake(CGRect(x: 960, y: 30, width: 960, height: 989))
  let laid = CGRect(x: 0, y: 30, width: 960, height: 989)
  let other = CGRect(x: 960, y: 30, width: 960, height: 989)
  #expect(Splitter.putBack(left, to: a, right, to: b))
  #expect(left.frame == a && right.frame == b)
  // The other window cannot go back: neither moves.
  left.frame = laid
  right.frame = other
  right.refusesBack = true
  #expect(!Splitter.putBack(left, to: a, right, to: b))
  #expect(left.frame == laid && right.frame == other)
  // This one cannot: the other, already back, is put where it was again.
  right.refusesBack = false
  left.refusesBack = true
  #expect(!Splitter.putBack(left, to: a, right, to: b))
  #expect(left.frame == laid && right.frame == other)
  #expect(right.moves.count == 4)
  left.refusesBack = false
  #expect(Splitter.putBack(left, to: b, nil, to: nil) && left.frame == b)
}

@Test func swapIsACommandOfItsOwn() {
  #expect(WindowCommand.swapSides.id == "window.swapSides")
  #expect(WindowCommand.swapSides.title == "左右互换" && !WindowCommand.swapSides.cycles)
  #expect(WindowCommand.swapSides.row.subtitle == "Swap Sides")
  #expect(WindowCommand.allCases[WindowCommand.allCases.firstIndex(of: .restore)! + 1] == .swapSides)
  #expect(WindowCommand.left.across == .right && WindowCommand.right.across == .left)
  #expect(WindowCommand.left.isSide && !WindowCommand.maximize.isSide)
  let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1920, height: 989), visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
  #expect(screen.target(.swapSides, original: .zero) == nil)
  #expect(Fuzzy.search(WindowCommand.supported.map(\.row), query: "swap").first?.id == "window.swapSides")
  #expect(Fuzzy.search(WindowCommand.supported.map(\.row), query: "互换").first?.id == "window.swapSides")
  var sides = SideLayouts<Int>()
  let frame = CGRect(x: 0, y: 30, width: 960, height: 989)
  var now: [Int: CGRect] = [1: frame]
  var shown: Set<Int> = [1]
  let current: (Int) -> CGRect? = { now[$0] }
  let onScreen: (Int) -> Bool = { shown.contains($0) }
  sides.record(1, SideLayout(side: .left, screen: screen, frame: frame, asked: 960, minimum: nil))
  #expect(sides.confirmed(1, current: current, onScreen: onScreen)?.side == .left)
  // Not on screen now: not confirmed, and kept for when it is.
  shown = []
  #expect(sides.confirmed(1, current: current, onScreen: onScreen) == nil && sides.layout(1) != nil)
  // Changed by hand: let go.
  shown = [1]
  now[1] = frame.insetBy(dx: 10, dy: 0)
  #expect(sides.confirmed(1, current: current, onScreen: onScreen) == nil && sides.layout(1) == nil)
}

@Test @AXWorker func aSmallScreenKeepsWhatFitsAndPutsBackWhatDoesNot() {
  // A laptop set to more space: 1280 by 800 points, a menu bar above and a Dock below, with an
  // edge margin of ten and a window gap of eight. The two sides share 1252.
  let screen = ScreenArea(
    displayID: 4, frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
    visible: CGRect(x: 0, y: 25, width: 1280, height: 745))
  let options = WindowOptions(edge: 10, gap: 8)
  let available: CGFloat = 1252
  let start = CGRect(x: 300, y: 200, width: 640, height: 400)
  // Two windows that each keep 700 cannot share it: both are where they were, and nothing else
  // was asked of them.
  let wide = SplitPaneFake(start, minimum: 700)
  let other = SplitPaneFake(CGRect(x: 300, y: 620, width: 640, height: 400), minimum: 700)
  let first = Splitter.step(
    side: .right, asked: 626, available: available, driving: wide, partner: other, partnerMinimum: 700,
    screen: screen, options: options, link: false)
  #expect(first == .crowded)
  #expect(wide.frame == start && wide.moves.last == start)
  #expect(other.frame == CGRect(x: 300, y: 620, width: 640, height: 400) && other.moves.count == 2)
  // One that keeps 700 with one that keeps 400: the first keeps its width at its edge and the
  // second takes all that is left, the gap between them, both inside the edge margin.
  let keeps = SplitPaneFake(start, minimum: 700)
  let yields = SplitPaneFake(CGRect(x: 300, y: 620, width: 640, height: 400), minimum: 400)
  let second = Splitter.step(
    side: .right, asked: 626, available: available, driving: keeps, partner: yields, partnerMinimum: 400,
    screen: screen, options: options, link: false)
  #expect(second == .applied(
    driving: CGRect(x: 570, y: 35, width: 700, height: 725), partner: CGRect(x: 10, y: 35, width: 552, height: 725)))
  #expect(keeps.frame == CGRect(x: 570, y: 35, width: 700, height: 725)
    && yields.frame == CGRect(x: 10, y: 35, width: 552, height: 725))
  #expect(yields.frame!.maxX + options.gap == keeps.frame!.minX && keeps.frame!.maxX == 1270)
  // Linked, the same two at the widest step: the share asked of the driving window is cut to
  // what leaves the other its least width, 852 and 400, the gap between them.
  let driver = SplitPaneFake(start, minimum: 700)
  let rest = SplitPaneFake(CGRect(x: 300, y: 620, width: 640, height: 400), minimum: 400)
  let third = Splitter.step(
    side: .left, asked: 876, available: available, driving: driver, partner: rest, partnerMinimum: 400,
    screen: screen, options: options, link: true)
  #expect(third == .applied(
    driving: CGRect(x: 10, y: 35, width: 852, height: 725), partner: CGRect(x: 870, y: 35, width: 400, height: 725)))
  #expect(driver.frame == CGRect(x: 10, y: 35, width: 852, height: 725)
    && rest.frame == CGRect(x: 870, y: 35, width: 400, height: 725))
  #expect(driver.frame!.maxX + options.gap == rest.frame!.minX && rest.frame!.maxX == 1270)
  // Alone, a window that keeps 900 of the 1252 goes to its side at its own width.
  let alone = SplitPaneFake(start, minimum: 900)
  #expect(Splitter.step(
    side: .left, asked: 417, available: available, driving: alone, partner: nil, partnerMinimum: nil,
    screen: screen, options: options, link: false)
    == .applied(driving: CGRect(x: 10, y: 35, width: 900, height: 725), partner: nil))
  #expect(screen.visible.contains(alone.frame!))
  // One that keeps more than the screen has room for is not moved at all.
  let tooWide = SplitPaneFake(start, minimum: 1300)
  #expect(Splitter.step(
    side: .left, asked: 417, available: available, driving: tooWide, partner: nil, partnerMinimum: nil,
    screen: screen, options: options, link: false)
    == .failed)
  #expect(tooWide.frame == start && tooWide.moves.isEmpty)
  // A window as wide as a tall screen is, carried here, is scaled to the screen; one that then
  // keeps 700 stands inside the screen, and one that keeps 1300 is not carried.
  let tall = wideScreen()
  let big = CGRect(x: 240, y: 110, width: 1440, height: 800)
  let carried = tall.move(big, to: screen)
  #expect(screen.visible.contains(carried))
  #expect(abs(carried.width - 1440 * 1280 / 1920) <= 1 && abs(carried.height - 800 * 1280 / 1920) <= 1)
  #expect(screen.carrying(big, from: tall, kept: CGSize(width: 700, height: 500)).map { screen.visible.contains($0) } == true)
  #expect(screen.carrying(big, from: tall, kept: CGSize(width: 1300, height: 500)) == nil)
}

@Test @AXWorker func aStepFindsItsLayoutWhereAGridKeepsTheWindow() {
  // A window its application keeps on a grid stands a point or two off the share at its edge:
  // that is the layout, and the step is not spent on moving it by that much. Three points off,
  // as by hand, it is placed again.
  let screen = wideScreen()
  let half = CGRect(x: 0, y: 30, width: 960, height: 989)
  func step(_ frame: CGRect, _ other: CGRect?) -> Bool {
    Splitter.stepInPlace(
      frame, side: .right, width: 960, screen: screen, edge: 0, other: other, available: 1920, link: true)
  }
  #expect(step(CGRect(x: 961, y: 30, width: 959, height: 987), half))
  #expect(step(CGRect(x: 960, y: 30, width: 960, height: 989), CGRect(x: 0, y: 30, width: 961, height: 989)))
  #expect(!step(CGRect(x: 963, y: 30, width: 957, height: 989), half))
  #expect(!step(CGRect(x: 960, y: 30, width: 960, height: 989), CGRect(x: 0, y: 30, width: 956, height: 989)))
}

@Test @AXWorker func aStepLeavesAPartnerOnAGridWhereItStands() {
  // The right window takes its half; the left, a point off the rest on its grid, is not moved.
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 961, height: 989))
  let right = SplitPaneFake(CGRect(x: 520, y: 268, width: 760, height: 512))
  let outcome = Splitter.step(
    side: .right, asked: 960, available: 1920, driving: right, partner: left, partnerMinimum: nil,
    screen: screen, options: .init(), link: true)
  #expect(outcome == .applied(driving: CGRect(x: 960, y: 30, width: 960, height: 989), partner: nil))
  #expect(left.moves.isEmpty)
}

@Test @AXWorker func aPartnerThatCannotGrowToItsShareKeepsWhatItCan() {
  // The left asks for a third; the right cannot be wider than a thousand: it stands at its edge
  // with that, and the step is had, the left where it asked to be.
  let screen = wideScreen()
  let left = SplitPaneFake(CGRect(x: 0, y: 30, width: 960, height: 989))
  let right = SplitPaneFake(CGRect(x: 960, y: 30, width: 960, height: 989), maximum: 1000)
  let outcome = Splitter.step(
    side: .left, asked: 640, available: 1920, driving: left, partner: right, partnerMinimum: nil,
    screen: screen, options: .init(), link: true)
  #expect(
    outcome
      == .applied(
        driving: CGRect(x: 0, y: 30, width: 640, height: 989),
        partner: CGRect(x: 920, y: 30, width: 1000, height: 989)))
  #expect(left.frame == CGRect(x: 0, y: 30, width: 640, height: 989))
}
