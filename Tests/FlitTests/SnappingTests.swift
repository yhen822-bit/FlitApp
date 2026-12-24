import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Flit

private let wide = ScreenArea(
  displayID: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
  visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
private let beside = ScreenArea(
  displayID: 2, frame: CGRect(x: 1920, y: 0, width: 1280, height: 800),
  visible: CGRect(x: 1920, y: 23, width: 1280, height: 777))
private let over = ScreenArea(
  displayID: 3, frame: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
  visible: CGRect(x: 0, y: -1050, width: 1920, height: 1020))

private func target(_ x: CGFloat, _ y: CGFloat, _ screens: [ScreenArea] = [wide]) -> SnapTarget? {
  Snapping.target(at: CGPoint(x: x, y: y), screens: screens)
}

/// The windows the process has, by object. A test that must order no window keeps them from
/// before it starts and compares them with what the process has at its end: a parallel run has
/// the windows of other tests up all the while, and whether any is visible says nothing.
@MainActor private func windowsOfTheProcess() -> Set<ObjectIdentifier> {
  Set(NSApp.windows.map(ObjectIdentifier.init))
}

@Test func eachEdgeOfAScreenHasItsZoneAndItsMiddleNone() {
  // Left and right edges: half of the screen. The top: all of it. The corners: a quarter.
  #expect(target(5, 500) == SnapTarget(command: .left, screen: wide))
  #expect(target(1915, 500) == SnapTarget(command: .right, screen: wide))
  #expect(target(500, 5) == SnapTarget(command: .maximize, screen: wide))
  #expect(target(5, 5) == SnapTarget(command: .topLeft, screen: wide))
  #expect(target(1915, 5) == SnapTarget(command: .topRight, screen: wide))
  // The corner wins over the edge it is on, and the left edge goes down to the bottom: the
  // Dock is at the bottom, and the middle of that edge has no zone.
  #expect(target(19, 19) == SnapTarget(command: .topLeft, screen: wide))
  #expect(target(5, 1075) == SnapTarget(command: .left, screen: wide))
  #expect(target(500, 1075) == nil && target(500, 500) == nil)
  // Within twenty points of an edge, not at the twenty-first.
  #expect(target(19, 600) != nil && target(20.5, 600) == nil)
  #expect(target(500, 19.5) != nil && target(500, 49) == nil)
  #expect(target(1900.5, 600) != nil && target(1899, 600) == nil)
  // Off every screen there is nothing.
  #expect(target(-5, 500) == nil && target(500, 1085) == nil)
}

@Test func anEdgeWithAnotherScreenBesideItHasNoZone() {
  let screens = [wide, beside]
  // The right edge of the wide screen is the way to the other one: a window dragged there is
  // on its way across, and stays where it is let go. The far edges keep their zones.
  #expect(target(1915, 500, screens) == nil)
  #expect(target(5, 500, screens) == SnapTarget(command: .left, screen: wide))
  #expect(target(1925, 400, screens) == nil)
  #expect(target(3195, 400, screens) == SnapTarget(command: .right, screen: beside))
  #expect(target(2500, 5, screens) == SnapTarget(command: .maximize, screen: beside))
  // The top is still the top all along its length; only the corner above the shared edge goes.
  #expect(target(1915, 5, screens) == SnapTarget(command: .maximize, screen: wide))
  #expect(target(5, 5, screens) == SnapTarget(command: .topLeft, screen: wide))
  // A screen that covers only part of an edge takes the zone from that part alone.
  let low = ScreenArea(
    displayID: 2, frame: CGRect(x: 1920, y: 500, width: 1280, height: 580),
    visible: CGRect(x: 1920, y: 500, width: 1280, height: 580))
  #expect(target(1915, 300, [wide, low]) == SnapTarget(command: .right, screen: wide))
  #expect(target(1915, 700, [wide, low]) == nil)
}

@Test func aScreenAboveTakesTheTopZoneAway() {
  let screens = [wide, over]
  #expect(target(500, 5, screens) == nil)
  // The corner above the lower screen is gone with it; the left edge stays.
  #expect(target(5, 5, screens) == SnapTarget(command: .left, screen: wide))
  #expect(target(1915, 5, screens) == SnapTarget(command: .right, screen: wide))
  // The upper screen has its own zones, in its own coordinates.
  #expect(target(500, -1075, screens) == SnapTarget(command: .maximize, screen: over))
  #expect(target(5, -500, screens) == SnapTarget(command: .left, screen: over))
  // A screen above part of the top edge leaves the rest of it.
  let part = ScreenArea(
    displayID: 3, frame: CGRect(x: 0, y: -1080, width: 1000, height: 1080),
    visible: CGRect(x: 0, y: -1080, width: 1000, height: 1080))
  #expect(target(500, 5, [wide, part]) == nil)
  #expect(target(1500, 5, [wide, part]) == SnapTarget(command: .maximize, screen: wide))
}

@Test func theSnappedFrameIsTheFirstStepInsideTheMargins() {
  // Half of the usable width less the gap, each at its own edge, the gap between them.
  #expect(SnapTarget(command: .left, screen: wide).frame(edge: 8, gap: 12, widths: nil) == CGRect(x: 8, y: 38, width: 946, height: 973))
  #expect(
    SnapTarget(command: .right, screen: wide).frame(edge: 8, gap: 12, widths: nil)
      == CGRect(x: 966, y: 38, width: 946, height: 973))
  // The first step of a custom cycle, as the side command would take it.
  let widths = WindowWidths(["30", "40", "60"])
  #expect(
    SnapTarget(command: .left, screen: wide).frame(edge: 8, gap: 12, widths: widths)?.width == 567)
  // All of the usable area, and a quarter of it.
  #expect(SnapTarget(command: .maximize, screen: wide).frame(edge: 8, gap: 12, widths: nil) == CGRect(x: 8, y: 38, width: 1904, height: 973))
  #expect(SnapTarget(command: .topLeft, screen: wide).frame(edge: 8, gap: 12, widths: nil) == CGRect(x: 8, y: 38, width: 946, height: 480))
  // Without margins, as by default.
  #expect(SnapTarget(command: .right, screen: wide).frame(edge: 0, gap: 0, widths: nil) == CGRect(x: 960, y: 30, width: 960, height: 989))
}

private func sample(_ frame: CGRect, _ x: CGFloat, _ y: CGFloat) -> DragProof.Sample {
  DragProof.Sample(frame: frame, pointer: CGPoint(x: x, y: y))
}

@Test func aWindowThatGoesWithThePointerIsBeingDragged() {
  var proof = DragProof()
  #expect(proof.check(sample(.zero, 10, 10)) == .wait && !proof.pending)
  let start = CGRect(x: 100, y: 100, width: 400, height: 300)
  proof.begin(sample(start, 200, 114))
  // Hardly moved: nothing is decided, and nothing is counted.
  #expect(proof.check(sample(start, 203, 115)) == .wait && proof.readings == 0)
  // The window went where the pointer went, keeping its size.
  #expect(proof.check(sample(start.offsetBy(dx: 60, dy: 30), 260, 144)) == .follows)
}

@Test func aWindowHeldAtAnEdgeOrALittleBehindStillFollows() {
  let start = CGRect(x: 0, y: 30, width: 800, height: 600)
  // Pushed above the top of the screen: the window stays on that axis and goes along on the other.
  #expect(
    DragProof.follows(from: start, to: start.offsetBy(dx: -120, dy: 0), by: CGVector(dx: -120, dy: 24)))
  // A step behind the pointer on a fast drag, and a slower companion on the minor axis.
  #expect(
    DragProof.follows(
      from: start, to: start.offsetBy(dx: 40, dy: 20), by: CGVector(dx: 60, dy: 30)))
  #expect(
    DragProof.follows(
      from: start, to: start.offsetBy(dx: -120, dy: 6), by: CGVector(dx: -96, dy: 24)))
}

@Test func aWindowThatStaysOrChangesShapeIsNotBeingDragged() {
  let start = CGRect(x: 100, y: 100, width: 400, height: 300)
  // Text selected inside the window, a file dragged out of it: the window does not go.
  #expect(!DragProof.follows(from: start, to: start, by: CGVector(dx: 120, dy: 40)))
  // Resized, from any edge, even where the origin follows the pointer.
  #expect(!DragProof.follows(from: start, to: CGRect(x: 100, y: 100, width: 480, height: 360), by: CGVector(dx: 80, dy: 60)))
  #expect(!DragProof.follows(from: start, to: CGRect(x: 160, y: 100, width: 340, height: 300), by: CGVector(dx: 60, dy: 0)))
  // Going another way, or a small part of the way only: a quarter is not a third.
  #expect(!DragProof.follows(from: start, to: start.offsetBy(dx: 60, dy: 0), by: CGVector(dx: -60, dy: 0)))
  #expect(!DragProof.follows(from: start, to: start.offsetBy(dx: 15, dy: 7), by: CGVector(dx: 60, dy: 30)))
  // A third of the way is: a window dragged follows the pointer a moment behind.
  #expect(DragProof.follows(from: start, to: start.offsetBy(dx: 20, dy: 10), by: CGVector(dx: 60, dy: 30)))
  // One point of difference in size is rounding, not a resize.
  #expect(
    DragProof.follows(
      from: start, to: CGRect(x: 160, y: 130, width: 401, height: 299), by: CGVector(dx: 60, dy: 30)))
}

@Test func aWindowBehindThePointerIsStillBeingDragged() {
  var proof = DragProof()
  let start = CGRect(x: 100, y: 100, width: 400, height: 300)
  proof.begin(sample(start, 200, 200))
  // Read on a screen where the window is drawn a moment after the pointer: the pointer goes
  // on for two readings and the window has not moved yet. Nothing is held against it.
  #expect(proof.check(sample(start, 240, 200)) == .wait)
  #expect(proof.check(sample(start, 280, 200)) == .wait)
  // Then it has gone most of the way at once.
  #expect(proof.check(sample(start.offsetBy(dx: 70, dy: 0), 320, 200)) == .follows)
  // Measured from the first reading, not from the one before: a window that went with the
  // pointer and then stood still for one reading while the pointer went on is still dragged.
  var again = DragProof()
  again.begin(sample(start, 200, 200))
  #expect(again.check(sample(start.offsetBy(dx: 40, dy: 0), 240, 200)) == .follows)
  #expect(again.check(sample(start.offsetBy(dx: 40, dy: 0), 280, 200)) == .follows)
}

@Test func aWindowThatStaysIsNotGivenUpAtOnce() {
  var proof = DragProof()
  let start = CGRect(x: 100, y: 100, width: 400, height: 300)
  proof.begin(sample(start, 200, 200))
  // The pointer has gone a little, the window not at all: too early to say.
  #expect(proof.check(sample(start, 216, 200)) == .wait)
  #expect(proof.check(sample(start, 232, 200)) == .wait)
  #expect(proof.check(sample(start, 248, 200)) == .wait)
  #expect(proof.check(sample(start, 264, 200)) == .wait)
  #expect(proof.check(sample(start, 280, 200)) == .other)
  // A window that changes shape is given up at the first reading, wherever its corner goes.
  var resized = DragProof()
  resized.begin(sample(start, 200, 200))
  #expect(resized.check(sample(CGRect(x: 160, y: 100, width: 340, height: 300), 260, 200)) == .other)
}

@Test func aDragIsGivenUpAfterAFewReadingsThatDoNotFollow() {
  var proof = DragProof()
  let start = CGRect(x: 100, y: 100, width: 400, height: 300)
  proof.begin(sample(start, 200, 200))
  var verdicts: [DragProof.Verdict] = []
  // Each reading starts from where the pointer was at the last: the pointer keeps going, the
  // window not.
  for step in 1...DragProof.mostReadings {
    verdicts.append(proof.check(sample(start, CGFloat(200 + step * 40), 200)))
  }
  #expect(verdicts.dropLast().allSatisfy { $0 == .wait } && verdicts.last == .other)
  #expect(proof.readings == DragProof.mostReadings)
  // Ended, it starts over when a window is read again.
  proof.end()
  #expect(!proof.pending && proof.readings == 0 && proof.check(sample(start, 300, 300)) == .wait)
}

@Test func onlyTheProcessesAHarnessNamesMayBeSnappedInAnInspectionSession() {
  // The installed Flit snaps the windows of every application; an inspection session only
  // those a harness names, each by its number and by when it started, and none when it names none.
  #expect(DragSnapping.permitted(environment: [:], inspection: nil) == nil)
  #expect(
    DragSnapping.permitted(
      environment: ["FLIT_INSPECTION_SNAP_PIDS": "4101:500000001, 4102:500000002 ,4103:x"], inspection: "id")
      == [ProcessIdentity(pid: 4101, started: 500_000_001), ProcessIdentity(pid: 4102, started: 500_000_002)])
  #expect(DragSnapping.permitted(environment: [:], inspection: "id")?.isEmpty == true)
  // A number alone names no process: another may have it since the run started its own.
  #expect(DragSnapping.permitted(environment: ["FLIT_INSPECTION_SNAP_PIDS": "4101, 4102"], inspection: "id")?.isEmpty == true)
  #expect(ProcessIdentity("4101") == nil && ProcessIdentity("4101:5:6") == nil)
  // Outside a session every process may be snapped. In one, a process is had by what the
  // kernel notes for its start: this test reads no process but its own.
  let mine = ProcessInfo.processInfo.processIdentifier
  let started = ProcessIdentity.of(mine)?.started
  #expect(started != nil && ProcessIdentity.started(2_000_000) == nil)
  #expect(DragSnapping.permitted(mine, among: nil))
  #expect(!DragSnapping.permitted(mine, among: []))
  #expect(!DragSnapping.permitted(mine, among: [ProcessIdentity(pid: mine, started: (started ?? 0) + 1)]))
  if let started {
    #expect(DragSnapping.permitted(mine, among: [ProcessIdentity(pid: mine, started: started)]))
  }
}

@Test @MainActor func thePreviewIsAPictureThatSizesItselfAndShowsNoWindow() {
  _ = NSApplication.shared
  let before = windowsOfTheProcess()
  let host = NSHostingView(rootView: SnapPreviewShape(text: Strings.snapRelease(WindowCommand.left.title)))
  #expect(host.fittingSize == CGSize(width: 10, height: 10))
  // The view is in no window, and none was ordered: the process has the windows it had.
  #expect(host.window == nil && windowsOfTheProcess() == before)
  // What it says is the command the window would take, and the switch has a name and a hint.
  #expect(Strings.snapRelease(WindowCommand.topLeft.title) == "松开鼠标：左上四分之一")
  #expect(!Strings.snapDragging.isEmpty && Strings.snapDraggingHint.contains("默认关闭"))
  #expect(DragSnapping.key == "snapDragging")
}

@Test @MainActor func nothingIsWatchedWhileTheSettingIsOff() {
  // The switch is off in the suite of these tests, so the refresh that follows it installs
  // nothing: no monitor exists while the setting is off.
  let defaults = Preferences.current
  let before = defaults.object(forKey: DragSnapping.key)
  defer { before.map { defaults.set($0, forKey: DragSnapping.key) } ?? defaults.removeObject(forKey: DragSnapping.key) }
  defaults.removeObject(forKey: DragSnapping.key)
  let observer = DragSnapping(options: { .init() }, notify: { _ in })
  #expect(!observer.watching)
  observer.refresh()
  #expect(!observer.watching)
}
