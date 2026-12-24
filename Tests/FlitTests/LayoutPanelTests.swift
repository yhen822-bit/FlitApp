import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing

@testable import Flit

private let wide = ScreenArea(
  displayID: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
  visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
private let side = ScreenArea(
  displayID: 2, frame: CGRect(x: 1920, y: 0, width: 1280, height: 800),
  visible: CGRect(x: 1920, y: 23, width: 1280, height: 777))

/// The windows the process has, by object. A test that must order no window keeps them from
/// before it starts and compares them with what the process has at its end: a parallel run has
/// the windows of other tests up all the while, and whether any is visible says nothing.
@MainActor private func windowsOfTheProcess() -> Set<ObjectIdentifier> {
  Set(NSApp.windows.map(ObjectIdentifier.init))
}

private func candidate(_ key: String, _ application: String, frame: CGRect, id: CGWindowID) -> LayoutCandidate<String> {
  LayoutCandidate(key: key, windowID: id, pid: 1, application: application, title: "", frame: frame)
}

private func opening(
  _ before: CGRect, candidates: [LayoutCandidate<String>], partner: String? = nil, known: WindowCommand? = nil
) -> LayoutChoice<String> {
  LayoutChoice(before: before, screen: wide, available: 1920, candidates: candidates, partner: partner, side: known)
}

@Test func ratiosOfferTheSharesAskedForAndTheirMirrors() {
  #expect(SplitRatio.all.map(\.share) == [70, 67, 60, 50, 40, 33, 30])
  for share in [30, 40, 50, 60, 70] { #expect(SplitRatio.all.contains(SplitRatio(share: share))) }
  // A share and its mirror share the width the same way, from the other side.
  #expect(SplitRatio(share: 40).rest == 60 && SplitRatio(share: 60).rest == 40)
  #expect(SplitRatio(share: 30).rest == 70 && SplitRatio(share: 70).rest == 30)
}

@Test func ratioWidthsAddUpToTheAvailableWidthAndTheSidesMeet() {
  // 40:60 and 30:70 on odd widths: the current window takes its share from the usable width,
  // the other side takes what is left of it, each at its own edge.
  for available in [CGFloat(7), 100, 1912, 1919, 1920, 2549] {
    for ratio in SplitRatio.all {
      let here = ratio.width(of: available)
      #expect(here >= 0 && here <= available)
      #expect((available - here) - available * CGFloat(ratio.rest) / 100 < 1)
      // On a screen that is exactly this wide, the two sides meet, whichever side the
      // current window goes to.
      let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: available, height: 989), visible: CGRect(x: 0, y: 0, width: available, height: 989))
      for place in [WindowCommand.left, .right] {
        let choice = LayoutChoice<String>(
          ratios: SplitRatio.all, ratio: ratio, side: place, candidates: [], other: nil, focus: .ratio)
        let frames = choice.frames(available: available, edge: 0, screen: screen)
        #expect(frames.current?.width == here && frames.other?.width == available - here)
        if place == .left {
          #expect(frames.current?.minX == 0 && frames.other?.maxX == available)
          #expect(frames.current?.maxX == frames.other?.minX)
        } else {
          #expect(frames.other?.minX == 0 && frames.current?.maxX == available)
          #expect(frames.other?.maxX == frames.current?.minX)
        }
      }
    }
  }
  #expect(SplitRatio(share: 40).width(of: 1920) == 768 && SplitRatio(share: 60).width(of: 1920) == 1152)
  #expect(SplitRatio(share: 30).width(of: 1920) == 576 && SplitRatio(share: 70).width(of: 1920) == 1344)
  // An edge margin and a gap: 40:60 with the current window on the right.
  let choice = LayoutChoice<String>(
    ratios: SplitRatio.all, ratio: SplitRatio(share: 40), side: .right, candidates: [], other: nil, focus: .ratio)
  let frames = choice.frames(available: 1920 - 16 - 12, edge: 8, screen: wide)
  #expect(frames.other == CGRect(x: 8, y: 38, width: 1136, height: 973))
  #expect(frames.current == CGRect(x: 1156, y: 38, width: 756, height: 973))
  #expect(frames.current!.minX - frames.other!.maxX == 12)
  // A width too narrow for a side has no frame to show.
  #expect(choice.frames(available: 2, edge: 0, screen: wide).current == nil)
}

@Test func nearestRatioIsTheOneClosestToAMeasuredShare() {
  #expect(SplitRatio.nearest(to: 45) == SplitRatio(share: 40) || SplitRatio.nearest(to: 45) == SplitRatio(share: 50))
  #expect(SplitRatio.nearest(to: 66.4) == SplitRatio(share: 67))
  #expect(SplitRatio.nearest(to: 33.9) == SplitRatio(share: 33))
  #expect(SplitRatio.nearest(to: 12) == SplitRatio(share: 30))
}

@Test func aChoiceOpensWhereTheWindowIsAndWithTheWindowFlitKnows() {
  let a = candidate("a", "Safari", frame: CGRect(x: 200, y: 100, width: 800, height: 600), id: 11)
  let b = candidate("b", "Notes", frame: CGRect(x: 1100, y: 200, width: 700, height: 500), id: 12)
  // On the left of the screen, the window goes left, half and half, and nothing else moves.
  var choice = opening(CGRect(x: 100, y: 100, width: 800, height: 600), candidates: [a, b])
  #expect(choice.side == .left && choice.ratio == SplitRatio(share: 50) && choice.other == nil)
  #expect(choice.focus == .ratio)
  // On the right of the screen, it goes right.
  choice = opening(CGRect(x: 1000, y: 100, width: 800, height: 600), candidates: [a, b])
  #expect(choice.side == .right)
  // Where Flit left it stands over where it is.
  choice = opening(CGRect(x: 1000, y: 100, width: 800, height: 600), candidates: [a, b], known: .left)
  #expect(choice.side == .left)
  // The window Flit last put on the other side is chosen, and the share is the one it has.
  choice = opening(CGRect(x: 0, y: 30, width: 1280, height: 989), candidates: [a, b], partner: "b", known: .left)
  // Chosen, while the keys wait at the share: Return alone completes the pair.
  #expect(choice.other == "b" && choice.focus == .ratio && choice.ratio == SplitRatio(share: 67))
  // One other window is the obvious one; a partner no longer listed is not chosen.
  choice = opening(CGRect(x: 100, y: 100, width: 760, height: 512), candidates: [a], partner: "b")
  #expect(choice.other == "a")
  choice = opening(CGRect(x: 100, y: 100, width: 760, height: 512), candidates: [a, b], partner: "gone")
  #expect(choice.other == nil)
  // A window Flit put on the other side is gone: the one other window on the screen is not
  // chosen in its place. The user comes to it.
  choice = LayoutChoice(
    before: CGRect(x: 100, y: 100, width: 760, height: 512), screen: wide, available: 1920, candidates: [a],
    partner: nil, lost: true)
  #expect(choice.other == nil && choice.focus == .ratio)
  // Coming to its line, or to keep, chooses as anywhere.
  choice.press(.down)
  choice.press(.down)
  #expect(choice.press(.down) == .stay && choice.other == "a")
}

@Test func arrowsWalkTheEntriesAndChangeTheOneTheyAreOn() {
  let a = candidate("a", "Safari", frame: .zero, id: 11)
  let b = candidate("b", "Notes", frame: .zero, id: 12)
  var choice = opening(CGRect(x: 100, y: 100, width: 800, height: 600), candidates: [a, b])
  #expect(choice.entries == [.ratio, .side, .keep, .window("a"), .window("b")])
  // Left and right move along the shares as they are laid out, round; up and down pass from
  // entry to entry, round.
  #expect(choice.press(.right) == .stay && choice.ratio == SplitRatio(share: 40))
  #expect(choice.press(.right) == .stay && choice.ratio == SplitRatio(share: 33))
  #expect(choice.press(.right) == .stay && choice.ratio == SplitRatio(share: 30))
  #expect(choice.press(.right) == .stay && choice.ratio == SplitRatio(share: 70))
  #expect(choice.press(.left) == .stay && choice.ratio == SplitRatio(share: 30))
  #expect(choice.press(.left) == .stay && choice.ratio == SplitRatio(share: 33))
  #expect(choice.press(.left) == .stay && choice.ratio == SplitRatio(share: 40))
  #expect(choice.press(.up) == .stay && choice.focus == .window("b") && choice.other == "b")
  // Away from the list, the choice of the other side stands.
  #expect(choice.press(.down) == .stay && choice.focus == .ratio && choice.other == "b")
  // The side follows the arrow that points to it.
  #expect(choice.press(.down) == .stay && choice.focus == .side)
  #expect(choice.press(.left) == .stay && choice.side == .left)
  #expect(choice.press(.right) == .stay && choice.side == .right)
  // In the list, up and down and the value keys all move along it; being on a line is choosing it.
  #expect(choice.press(.down) == .stay && choice.focus == .keep && choice.other == nil)
  #expect(choice.press(.right) == .stay && choice.focus == .window("a") && choice.other == "a")
  #expect(choice.press(.down) == .stay && choice.focus == .window("b"))
  #expect(choice.press(.left) == .stay && choice.focus == .window("a"))
  // Return confirms what stands; Escape confirms nothing.
  #expect(choice.press(.confirm) == .confirm(LayoutChoice<String>.Selection(ratio: SplitRatio(share: 40), side: .right, other: "a")))
  #expect(choice.press(.cancel) == .cancel)
}

@Test func clicksChooseWhatTheyName() {
  let a = candidate("a", "Safari", frame: .zero, id: 11)
  // One other window: chosen from the start.
  var choice = opening(CGRect(x: 100, y: 100, width: 800, height: 600), candidates: [a])
  #expect(choice.other == "a")
  choice.choose(.ratio, value: SplitRatio(share: 30))
  #expect(choice.ratio == SplitRatio(share: 30) && choice.focus == .ratio)
  // A share that is not offered is not taken.
  choice.choose(.ratio, value: SplitRatio(share: 45))
  #expect(choice.ratio == SplitRatio(share: 30))
  choice.choose(.side, side: .right)
  #expect(choice.side == .right && choice.focus == .side && choice.other == "a")
  choice.choose(.window("a"))
  #expect(choice.focus == .window("a") && choice.other == "a")
  choice.choose(.ratio, value: SplitRatio(share: 60))
  #expect(choice.focus == .ratio && choice.other == "a")
  choice.choose(.keep)
  #expect(choice.other == nil)
}

@Test func aLongListKeepsTheChosenLineInView() {
  // Five lines are shown. The chosen line stays near the middle, the arrows move the window.
  #expect(LayoutPanelMetrics.firstRow(focused: 0, count: 9, moved: 0) == 0)
  #expect(LayoutPanelMetrics.firstRow(focused: 4, count: 9, moved: 0) == 2)
  #expect(LayoutPanelMetrics.firstRow(focused: 8, count: 9, moved: 0) == 4)
  #expect(LayoutPanelMetrics.firstRow(focused: 8, count: 9, moved: -3) == 1)
  #expect(LayoutPanelMetrics.firstRow(focused: 0, count: 9, moved: 5) == 4)
  #expect(LayoutPanelMetrics.firstRow(focused: 2, count: 5, moved: 3) == 0)
}

private func facts(_ frame: CGRect, title: String = "", standard: Bool = true, minimized: Bool = false, fullScreen: Bool = false, adjustable: Bool = true) -> WindowFacts {
  WindowFacts(frame: frame, title: title, standard: standard, minimized: minimized, fullScreen: fullScreen, adjustable: adjustable)
}

@Test func onlyOrdinaryWindowsThatAreKnownOnThatScreenAreOffered() {
  var known: [pid_t: [String: WindowFacts]] = [
    10: ["a1": facts(CGRect(x: 100, y: 80, width: 800, height: 600), title: "One"),
         "a2": facts(CGRect(x: 1000, y: 300, width: 700, height: 500), title: "One"),
         "a3": facts(CGRect(x: 300, y: 200, width: 600, height: 400), title: "Hidden", minimized: true),
         "a4": facts(CGRect(x: 0, y: 30, width: 1920, height: 989), title: "Show", fullScreen: true),
         "a5": facts(CGRect(x: 500, y: 500, width: 300, height: 200), title: "Sheet", standard: false),
         "a6": facts(CGRect(x: 600, y: 120, width: 400, height: 300), title: "Fixed", adjustable: false)],
    20: ["b1": facts(CGRect(x: 150, y: 100, width: 500, height: 400), title: "Two"),
         "b2": facts(CGRect(x: 150, y: 100, width: 500, height: 400), title: "Two")],
    30: ["c1": facts(CGRect(x: 2200, y: 60, width: 1000, height: 600), title: "Other screen")],
  ]
  func entry(_ id: UInt32, _ pid: pid_t, _ bounds: CGRect, layer: Int = 0, owner: String = "App") -> OnScreenWindow {
    OnScreenWindow(id: id, pid: pid, owner: owner, bounds: bounds, layer: layer)
  }
  // The window server's list, front first: the target itself, a menu bar extra, a tiny proxy,
  // one of Flit, one of the window server, then the windows of two applications, and one on
  // another screen.
  let onScreen: [OnScreenWindow] = [
    entry(1, 10, CGRect(x: 200, y: 400, width: 900, height: 600)),
    entry(2, 10, CGRect(x: 0, y: 0, width: 1920, height: 30), layer: 25),
    entry(3, 10, CGRect(x: 10, y: 60, width: 40, height: 20)),
    entry(4, 99, CGRect(x: 700, y: 90, width: 400, height: 300), owner: "Flit"),
    entry(5, 0, CGRect(x: 0, y: 0, width: 1920, height: 1080)),
    entry(6, 20, CGRect(x: 150, y: 100, width: 500, height: 400)),
    entry(7, 10, CGRect(x: 1000, y: 300, width: 700, height: 500)),
    entry(8, 10, CGRect(x: 300, y: 200, width: 600, height: 400)),
    entry(9, 10, CGRect(x: 0, y: 30, width: 1920, height: 989)),
    entry(10, 10, CGRect(x: 500, y: 500, width: 300, height: 200)),
    entry(11, 10, CGRect(x: 600, y: 120, width: 400, height: 300)),
    entry(12, 10, CGRect(x: 100, y: 80, width: 800, height: 600)),
    entry(13, 30, CGRect(x: 2200, y: 60, width: 1000, height: 600)),
  ]
  known[99] = ["flit": facts(CGRect(x: 700, y: 90, width: 400, height: 300))]
  let windows: (pid_t) -> [String: WindowFacts] = { known[$0] ?? [:] }
  // The target is the first of the list; it is never offered to itself.
  let listed = LayoutCandidates.qualify(
    onScreen: onScreen, screens: [wide, side], screen: 0, own: 99, only: nil, excluded: [], windows: windows)
  // In the order seen, front first.
  #expect(listed.map(\.onScreen.id) == [7, 12])
  #expect(listed.map(\.key) == ["a2", "a1"] && listed.map(\.facts.title) == ["One", "One"])
  // Two windows of one application at the same place cannot be told apart: neither is offered.
  #expect(!listed.contains { $0.onScreen.id == 6 })
  // Limited to one application, as a check session is.
  let limited = LayoutCandidates.qualify(
    onScreen: onScreen, screens: [wide, side], screen: 0, own: 99, only: 10, excluded: [], windows: windows)
  #expect(limited.map(\.key) == ["a2", "a1"])
  let none = LayoutCandidates.qualify(
    onScreen: onScreen, screens: [wide, side], screen: 0, own: 99, only: 20, excluded: [], windows: windows)
  #expect(none.isEmpty)
  // The other screen's window is offered there.
  let there = LayoutCandidates.qualify(
    onScreen: onScreen, screens: [wide, side], screen: 1, own: 99, only: nil, excluded: [], windows: windows)
  #expect(there.map(\.key) == ["c1"])
  // A window is left out once its application cannot say which one it is.
  known[10]?.removeValue(forKey: "a1")
  let unreadable = LayoutCandidates.qualify(
    onScreen: onScreen, screens: [wide, side], screen: 0, own: 99, only: nil, excluded: [], windows: windows)
  #expect(unreadable.map(\.key) == ["a2"])
}

@Test func theChosenWindowIsMovedOnlyWhileItIsStillThatWindow() {
  let frame = CGRect(x: 1000, y: 300, width: 700, height: 500)
  // Listed while the process had been up since the kernel's second 700.
  let chosen = LayoutCandidate<LayoutWindow>(
    key: LayoutWindow(pid: 10, id: 7, started: 700), windowID: 7, pid: 10, application: "App", title: "Two",
    frame: frame)
  let entry = OnScreenWindow(id: 7, pid: 10, owner: "App", bounds: frame, layer: 0)
  func resolve(
    _ onScreen: [OnScreenWindow], _ known: [String: WindowFacts], claimed: String? = "w", now: UInt64? = 700
  ) -> String? {
    LayoutCandidates.resolve(
      chosen, onScreen: onScreen, windows: { _ in known }, started: { _ in now }, claimed: claimed)
  }
  #expect(resolve([entry], ["w": facts(frame)]) == "w")
  // Gone from the screen: closed, or on another desktop.
  #expect(resolve([], ["w": facts(frame)]) == nil)
  // Another application's window has taken its number, and it would answer for it.
  #expect(
    resolve([OnScreenWindow(id: 7, pid: 11, owner: "Other", bounds: frame, layer: 0)], ["x": facts(frame)]) == nil)
  // Moved since: still the same window, where it is now.
  let moved = CGRect(x: 400, y: 500, width: 640, height: 480)
  #expect(
    resolve([OnScreenWindow(id: 7, pid: 10, owner: "App", bounds: moved, layer: 0)], ["w": facts(moved)]) == "w")
  // Its application no longer reports a window there, or reports two, or one that cannot move.
  #expect(resolve([entry], [:]) == nil)
  #expect(resolve([entry], ["w": facts(frame), "x": facts(frame)]) == nil)
  #expect(resolve([entry], ["w": facts(frame, adjustable: false)]) == nil)
  #expect(resolve([entry], ["w": facts(frame, minimized: true)]) == nil)
  // Another window of the application has the number and stands there: not the window that was
  // chosen, and nothing tells it by when no window was claimed for the place.
  #expect(resolve([entry], ["w": facts(frame)], claimed: nil) == nil)
  #expect(resolve([entry], ["x": facts(frame)]) == nil)
  // Another process has the number of the one the window was listed in, or none can be read.
  #expect(resolve([entry], ["w": facts(frame)], now: 701) == nil)
  #expect(resolve([entry], ["w": facts(frame)], now: nil) == nil)
  // A start that was not read is not held against the window.
  let unread = LayoutCandidate<LayoutWindow>(
    key: LayoutWindow(pid: 10, id: 7), windowID: 7, pid: 10, application: "App", title: "Two", frame: frame)
  #expect(
    LayoutCandidates.resolve(
      unread, onScreen: [entry], windows: { _ in ["w": facts(frame)] }, started: { _ in nil }, claimed: "w")
      == "w")
}

@Test func panelKeysAreTheArrowsReturnAndEscapeAndNothingElse() {
  _ = NSApplication.shared
  func press(_ code: Int, _ flags: CGEventFlags = []) -> LayoutChoice<LayoutWindow>.Press? {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true) else { return nil }
    event.flags = flags
    return LayoutChoice<LayoutWindow>.press(of: NSEvent(cgEvent: event)!)
  }
  #expect(press(kVK_UpArrow) == .up)
  #expect(press(kVK_DownArrow) == .down)
  #expect(press(kVK_LeftArrow) == .left)
  #expect(press(kVK_RightArrow) == .right)
  #expect(press(kVK_Return) == .confirm && press(kVK_ANSI_KeypadEnter) == .confirm)
  #expect(press(kVK_Escape) == .cancel)
  #expect(press(kVK_Tab) == .down && press(kVK_Tab, .maskShift) == .up)
  // Any other key, and these with a command, option or control key, are not the panel's.
  #expect(press(kVK_ANSI_A) == nil && press(kVK_Space) == nil && press(kVK_Delete) == nil)
  #expect(press(kVK_LeftArrow, .maskCommand) == nil)
  #expect(press(kVK_Return, .maskCommand) == nil)
  #expect(press(kVK_Escape, .maskAlternate) == nil)
  #expect(press(kVK_DownArrow, .maskControl) == nil)
}

@Test @MainActor func thePanelStaysInsideTheUsableScreen() {
  let visible = CGRect(x: 0, y: 30, width: 1920, height: 989)
  let size = CGSize(width: 560, height: 568)
  let origin = LayoutPanelController.origin(size: size, in: visible)
  #expect(visible.contains(CGRect(origin: origin, size: size)))
  // A panel as tall as the screen sits at its top; one that cannot fit is cut at the bottom edge.
  #expect(LayoutPanelController.origin(size: CGSize(width: 560, height: 989), in: visible).y == 30)
  #expect(
    LayoutPanelController.origin(size: CGSize(width: 560, height: 1200), in: visible).y
      == visible.maxY - 1200)
}

@Test @MainActor func theLayoutCommandIsListedAndFoundByItsName() {
  let row = WindowCommand.splitLayout.row
  #expect(row.title == Strings.layoutTitle && row.subtitle == "Split Layout")
  #expect(WindowCommand.allCases.contains(.splitLayout) && WindowCommand.splitLayout.isLayout)
  #expect(!WindowCommand.splitLayout.cycles && !WindowCommand.splitLayout.isSide)
  for query in ["布局", "分屏", "split", "layout", "sl"] {
    let found = Fuzzy.search(WindowCommand.supported.map(\.row), query: query)
    #expect(found.contains { $0.id == "window.splitLayout" }, "\(query)")
  }
  #expect(Fuzzy.search(WindowCommand.supported.map(\.row), query: "swap").first?.id == "window.swapSides")
}

@Test @MainActor func thePanelDrawsOffScreenForInventedWindows() {
  _ = NSApplication.shared
  let before = windowsOfTheProcess()
  let samples = LayoutPanelRenderer.samples
  #expect(samples.map(\.name) == ["opening", "chosen", "mirror", "paired", "alone", "saving", "presets", "places", "none"])
  #expect(samples[0].model.listing && samples[0].model.choice.candidates.isEmpty)
  #expect(samples[1].model.choice.ratio == SplitRatio(share: 40) && samples[1].model.choice.side == .right)
  #expect(samples[1].model.choice.other == LayoutPanelRenderer.invented[0].key && samples[1].model.choice.focus == .ratio)
  #expect(samples[2].model.choice.other == LayoutPanelRenderer.invented[1].key)
  #expect(samples[2].model.choice.ratio == SplitRatio(share: 30))
  #expect(samples[3].model.choice.other == LayoutPanelRenderer.invented[3].key)
  #expect(samples[3].model.named == ["Safari"])
  // The view sizes itself without a window; nothing is ordered anywhere.
  for sample in samples {
    let host = LayoutPanelHost(
      rootView: LayoutPanelContent(model: sample.model, press: { _ in }))
    #expect(host.fittingSize.width == LayoutPanelMetrics.width)
    #expect(host.fittingSize.height > 300 && host.fittingSize.height < 900)
    #expect(host.window == nil)
  }
  // Nothing was ordered: the process has the windows it had, and no more.
  #expect(windowsOfTheProcess() == before)
}

@Test @AXWorker func aPanelShareYieldsToTheMinimumOfTheChosenWindow() {
  // 40:60 with a window for the other side that keeps 1300: the current window takes what is
  // left, at its side, and the two meet.
  let screen = wideScreen()
  let current = SplitPaneFake(CGRect(x: 140, y: 188, width: 760, height: 512))
  let other = SplitPaneFake(CGRect(x: 1000, y: 300, width: 700, height: 500), minimum: 1300)
  var choice = LayoutChoice<String>(ratios: SplitRatio.all, ratio: SplitRatio(share: 40), side: .left, candidates: [], other: nil, focus: .ratio)
  choice.side = .right
  let outcome = Splitter.step(
    side: .right, asked: choice.ratio.width(of: 1920), available: 1920, driving: current, partner: other,
    partnerMinimum: 1300, screen: screen, options: .init(), link: true)
  #expect(
    outcome
      == .applied(
        driving: CGRect(x: 1300, y: 30, width: 620, height: 989),
        partner: CGRect(x: 0, y: 30, width: 1300, height: 989)))
  #expect(current.frame!.minX == other.frame!.maxX)
  // Alone, the current window simply takes its share on its side.
  let alone = SplitPaneFake(CGRect(x: 140, y: 188, width: 760, height: 512))
  #expect(
    Splitter.step(
      side: .left, asked: SplitRatio(share: 30).width(of: 1920), available: 1920, driving: alone, partner: nil,
      partnerMinimum: nil, screen: screen, options: .init(), link: false)
      == .applied(driving: CGRect(x: 0, y: 30, width: 576, height: 989), partner: nil))
}

@Test @MainActor func thePanelIsAsTallWhileItReadsTheListAsWithAFullOne() {
  _ = NSApplication.shared
  let before = windowsOfTheProcess()
  func height(_ model: LayoutPanelModel) -> CGFloat {
    LayoutPanelHost(rootView: LayoutPanelContent(model: model, press: { _ in }))
      .fittingSize.height
  }
  // The panel is sized once, as it opens with no window listed yet: the list that arrives
  // after, one window or more than fit, has to stay inside it.
  var heights: [CGFloat] = []
  for sample in LayoutPanelRenderer.samples { heights.append(height(sample.model)) }
  let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
  let usable = CGRect(x: 0, y: 30, width: 1920, height: 989)
  let screen = ScreenArea(frame: frame, visible: usable)
  for count in [1, 2, 3, 4, 5, 8] {
    var windows: [LayoutCandidate<LayoutWindow>] = []
    for index in 0..<count {
      let number = UInt32(index + 1)
      let place = CGRect(x: CGFloat(100 * index), y: 100, width: 600, height: 400)
      windows.append(
        LayoutCandidate<LayoutWindow>(
          key: LayoutWindow(pid: 10, id: number), windowID: number, pid: 10,
          application: "App", title: "", frame: place))
    }
    let last = windows.last!.key
    let entries: [LayoutChoice<LayoutWindow>.Entry] = [.ratio, .side, .keep, .window(last)]
    for focus in entries {
      let choice = LayoutChoice<LayoutWindow>(
        ratios: SplitRatio.all, ratio: SplitRatio(share: 50), side: .left, candidates: windows,
        other: last, focus: focus)
      heights.append(height(LayoutPanelModel.sample(choice, current: "App")))
    }
  }
  // One size on every page, the one measured on a real desktop.
  #expect(Set(heights).count == 1 && heights.first == 560)
  #expect(
    NSHostingView(rootView: SplitControls(choice: LayoutPanelRenderer.samples[0].model.choice, choose: { _, _, _ in }))
      .fittingSize.height == LayoutPanelMetrics.controls)
  #expect(
    LayoutPanelMetrics.listHeight
      == LayoutPanelMetrics.row * CGFloat(LayoutPanelMetrics.listRows)
      + LayoutPanelMetrics.listSpacing * CGFloat(LayoutPanelMetrics.listRows - 1))
  // Nothing was ordered: the process has the windows it had, and no more.
  #expect(windowsOfTheProcess() == before)
}

@Test @MainActor func theHostAnswersOnlyTheKeysOfThePanel() {
  _ = NSApplication.shared
  var taken: [LayoutPanelKey] = []
  let host = LayoutPanelHost(
    rootView: LayoutPanelContent(model: LayoutPanelRenderer.samples[0].model, press: { _ in }))
  host.onKey = { taken.append($0) }
  func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) {
    host.keyDown(
      with: NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!)
  }
  key(kVK_DownArrow)
  key(kVK_RightArrow)
  // A letter, and the up arrow, return and left arrow with a modifier key held, are not the
  // panel's. The delete key is passed on, for the pages that save and place a layout; on the
  // page of the split it does nothing.
  key(kVK_ANSI_A)
  key(kVK_Delete)
  key(kVK_LeftArrow, .command)
  key(kVK_UpArrow, .command)
  key(kVK_Return, .option)
  #expect(taken == [.down, .right, .delete])
  #expect(LayoutPanelRenderer.samples[0].model.press(.delete) == .stay && LayoutPanelRenderer.samples[0].model.press(.space) == .stay)
  host.onCancel = { taken.append(.cancel) }
  host.cancelOperation(nil)
  #expect(taken.last == .cancel && host.window == nil)
}

@Test @AXWorker func aWindowFoundStandingWhereItsSideWouldPutItIsOfThePair() {
  let screen = wideScreen()
  // The current window goes left at half. The window chosen for the other side stands where
  // an earlier run of Flit left it: it is not moved, and is known as in place.
  let current = SplitPaneFake(CGRect(x: 140, y: 188, width: 760, height: 512))
  let standing = CGRect(x: 960, y: 30, width: 960, height: 989)
  let chosen = SplitPaneFake(standing)
  #expect(
    Splitter.step(
      side: .left, asked: 960, available: 1920, driving: current, partner: chosen, partnerMinimum: nil,
      screen: screen, options: .init(), link: true)
      == .applied(driving: CGRect(x: 0, y: 30, width: 960, height: 989), partner: nil))
  #expect(chosen.moves.isEmpty)
  #expect(Splitter.inPlace(chosen.frame!, on: .right, width: 1920 - current.frame!.width, screen: screen, edge: 0))
  // Two points off, as a window kept on a grid of its application stands, is still that place,
  // as it is for a layout confirmed unchanged. Three points off, a width three points other,
  // another edge margin, another side, or no side at all are not.
  #expect(
    Splitter.inPlace(CGRect(x: 962, y: 30, width: 960, height: 989), on: .right, width: 960, screen: screen, edge: 0))
  #expect(
    !Splitter.inPlace(CGRect(x: 963, y: 30, width: 960, height: 989), on: .right, width: 960, screen: screen, edge: 0))
  #expect(Splitter.inPlace(standing, on: .right, width: 958, screen: screen, edge: 0))
  #expect(!Splitter.inPlace(standing, on: .right, width: 957, screen: screen, edge: 0))
  #expect(!Splitter.inPlace(standing, on: .right, width: 960, screen: screen, edge: 8))
  #expect(!Splitter.inPlace(standing, on: .left, width: 960, screen: screen, edge: 0))
  #expect(!Splitter.inPlace(standing, on: .maximize, width: 960, screen: screen, edge: 0))
  // With an edge margin, the window stands inside it.
  #expect(Splitter.inPlace(CGRect(x: 960, y: 38, width: 952, height: 973), on: .right, width: 952, screen: screen, edge: 8))
}

private let bundles = ["com.apple.Safari", "com.apple.TextEdit", "com.apple.Safari", "com.apple.Notes"]
private var offered: [PresetCandidate] {
  zip(LayoutPanelRenderer.invented, bundles).map { window, bundle in
    PresetCandidate(window: window, bundle: bundle)
  }
}

@Test @MainActor func theLayoutCommandsAreListedAndFoundByTheirNames() {
  // Saving a layout and placing one are commands of the launcher and of the settings, after
  // the split; all three open a panel, and the older commands are as they were.
  #expect(Array(WindowCommand.allCases.prefix(10).suffix(3)) == [.splitLayout, .saveLayout, .layoutPresets])
  #expect(Array(WindowCommand.allCases.prefix(8).suffix(2)) == [.swapSides, .splitLayout])
  #expect(WindowCommand.saveLayout.title == "保存布局…" && WindowCommand.saveLayout.row.subtitle == "Save Layout")
  #expect(WindowCommand.layoutPresets.title == "布局预设" && WindowCommand.layoutPresets.row.subtitle == "Layout Presets")
  #expect(WindowCommand.saveLayout.isLayout && WindowCommand.layoutPresets.isLayout && WindowCommand.splitLayout.isLayout)
  #expect(!WindowCommand.saveLayout.cycles && !WindowCommand.saveLayout.isSide && !WindowCommand.layoutPresets.isSide)
  for query in ["保存布局", "布局预设", "预设", "save", "layout", "presets"] {
    let found = Fuzzy.search(WindowCommand.supported.map(\.row), query: query)
    #expect(found.contains { $0.id == "window.saveLayout" || $0.id == "window.layoutPresets" }, "\(query)")
  }
  // They lay no window anywhere by themselves, as they ask first.
  #expect(WindowCommand.saveLayout.id == "window.saveLayout" && WindowCommand.layoutPresets.id == "window.layoutPresets")
}

@Test @MainActor func theSavePageTakesTheKeysAndSavesOnlyWhatStands() {
  let screen = LayoutPanelRenderer.samples[0].model.screen
  let model = LayoutPanelModel.saving(screen: screen, screens: [screen], presets: LayoutPanelRenderer.layouts)
  #expect(model.page == .save && model.title == Strings.saveLayoutTitle && !model.canConfirm)
  // The windows arrive: the one the command is run on is chosen from the start.
  model.offer(offered, current: LayoutPanelRenderer.invented[1].frame)
  #expect(model.draft?.chosen == [LayoutPanelRenderer.invented[1].key] && model.status.text == Strings.presetChosen(1))
  // Space on the first line marks it; the name is read from the field, not only from the keys.
  #expect(model.press(.space) == .stay && model.draft?.chosen.count == 2)
  #expect(model.press(.confirm) == .stay && model.status.warning && model.draft?.focus == .name)
  var typed: String? = nil
  model.readName = { typed }
  typed = "  "
  #expect(model.press(.confirm) == .stay && model.draft?.problem == Strings.presetNameNeeded)
  typed = "写作"
  #expect(model.press(.confirm) == .stay && model.draft?.problem == Strings.presetNameTaken)
  typed = " 阅读 "
  guard case .done(.saved(let preset, let windows)) = model.press(.confirm) else {
    Issue.record("expected the layout to be saved")
    return
  }
  #expect(preset.name == "阅读" && preset.slots.map(\.application) == ["com.apple.TextEdit", "com.apple.Safari"])
  // The layout is saved with the windows that were chosen, a place each, in the order of its places.
  #expect(windows == [LayoutPanelRenderer.invented[1].key, LayoutPanelRenderer.invented[0].key])
  // A name typed without the keys reaching the model is the one that is saved.
  let again = LayoutPanelModel.saving(screen: screen, screens: [screen], presets: [])
  again.offer(offered, current: LayoutPanelRenderer.invented[1].frame)
  again.toggle(LayoutPanelRenderer.invented[0].key)
  again.readName = { "键入的" }
  guard case .done(.saved(let second, _)) = again.press(.confirm) else {
    Issue.record("expected the typed name to be saved")
    return
  }
  #expect(second.name == "键入的" && second.slots.count == 2)
  // Esc leaves without saving.
  #expect(again.press(.cancel) == .cancel)
}

@Test @MainActor func thePresetsPagePlacesAJobOnlyOnceEveryPlaceIsSettled() {
  let screen = LayoutPanelRenderer.samples[0].model.screen
  let model = LayoutPanelModel.placing(screen: screen, screens: [screen], presets: LayoutPanelRenderer.layouts)
  #expect(model.page == .presets && model.title == Strings.layoutPresetsTitle)
  model.offer(offered, current: LayoutPanelRenderer.invented[1].frame)
  // Return opens the layout the keys are on. Nothing was given for either place: both are
  // open, the first to the two pages of that browser, and nothing is placed while they are.
  // Down comes to the first page, which names it; Down again comes to the second, which names
  // that one instead, the latest choice standing; Down twice more come to the document under
  // the other place, which names it; Return places the layout.
  #expect(model.press(.confirm) == .stay && model.goesBack && !model.canConfirm)
  #expect(model.status.text == Strings.presetUnsettled(2))
  #expect(model.press(.down) == .stay && model.status.text == Strings.presetUnsettled(1))
  #expect(model.press(.down) == .stay && model.press(.down) == .stay && model.press(.down) == .stay)
  #expect(model.status.text == Strings.presetReady && model.canConfirm)
  #expect(model.press(.confirm) == .done(.place(LayoutPanelRenderer.layouts[0], [LayoutPanelRenderer.invented[2].key, LayoutPanelRenderer.invented[1].key])))
  // Down to the third, two pages of one browser: each place takes the page named for it.
  #expect(model.press(.cancel) == .stay && model.pick?.stage == .list)
  #expect(model.press(.down) == .stay && model.press(.down) == .stay && model.press(.confirm) == .stay)
  #expect(model.goesBack && model.confirmTitle == Strings.layoutApply && !model.canConfirm)
  #expect(model.press(.confirm) == .stay && model.status.text == Strings.presetUnsettled(2))
  #expect(model.press(.down) == .stay && model.press(.down) == .stay && model.press(.down) == .stay)
  #expect(model.status.text == Strings.presetUnsettled(1))
  #expect(model.press(.down) == .stay && model.status.text == Strings.presetReady && model.canConfirm)
  guard case .done(.place(let preset, let windows)) = model.press(.confirm) else {
    Issue.record("expected the layout to be placed")
    return
  }
  #expect(preset.name == "双页" && windows.count == 2 && windows.first != windows.last)
  // The windows given before, as when the layout was saved in this run of Flit: both places are
  // had as the layout opens, and Return places it at once.
  let given = LayoutPanelModel.placing(
    screen: screen, screens: [screen], presets: LayoutPanelRenderer.layouts,
    memories: [LayoutPanelRenderer.layouts[0].id: [0: LayoutPanelRenderer.invented[0].key, 1: LayoutPanelRenderer.invented[1].key]])
  given.offer(offered, current: LayoutPanelRenderer.invented[1].frame)
  #expect(given.press(.confirm) == .stay && given.status.text == Strings.presetReady && given.canConfirm)
  #expect(given.press(.confirm) == .done(.place(LayoutPanelRenderer.layouts[0], [LayoutPanelRenderer.invented[0].key, LayoutPanelRenderer.invented[1].key])))
  // Esc goes back to the list, there it leaves; a layout is deleted only once asked.
  let again = LayoutPanelModel.placing(screen: screen, screens: [screen], presets: LayoutPanelRenderer.layouts)
  #expect(again.press(.delete) == .stay && again.confirmTitle == Strings.delete)
  #expect(again.press(.confirm) == .deleted(LayoutPanelRenderer.layouts[0]) && again.pick?.presets.count == 2)
  #expect(again.press(.cancel) == .cancel)
}

@Test @MainActor func theNewPagesAreOneSizeWithTheSplitAndShowNoWindow() {
  _ = NSApplication.shared
  let before = windowsOfTheProcess()
  for sample in LayoutPanelRenderer.samples where ["saving", "presets", "places", "none"].contains(sample.name) {
    let host = LayoutPanelHost(rootView: LayoutPanelContent(model: sample.model, press: { _ in }))
    #expect(host.fittingSize == CGSize(width: 560, height: 560), Comment(rawValue: sample.name))
    #expect(host.window == nil)
  }
  // Nothing was ordered: the process has the windows it had, and no more.
  #expect(windowsOfTheProcess() == before)
}
