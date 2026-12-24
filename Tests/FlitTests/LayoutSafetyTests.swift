import CoreGraphics
import Foundation
import Testing

@testable import Flit

// Windows of several applications on a screen, as the product is told of them by the window
// server and by accessibility, and no window shown: every decision is the product's own, and
// every frame written to a window is counted. The windows are a document, two pages of a
// browser in one process, and a window of that browser's application in another process, and
// none of them is real.

private let screen = ScreenArea(
  displayID: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
  visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
private let text = "com.apple.TextEdit", chrome = "com.google.Chrome"
private let half = CGRect(x: 0, y: 30, width: 960, height: 989), across = CGRect(x: 960, y: 30, width: 960, height: 989)

/// A window of the simulations: where it is, the element its application answers for it, and
/// every frame that was written to it.
@AXWorker final class SimWindow: LayoutPane, SplitPane {
  let pid: pid_t
  let number: CGWindowID
  let owner: String
  /// What its application answers for it. A window that has the number since answers with another.
  var element: Int
  var frame: CGRect
  var alive = true
  /// Whether accessibility can move and resize it.
  var adjustable = true
  /// A window whose application will not go where it is asked.
  var refuses = false
  /// How many readings of its frame are left before it closes; nil while it stays.
  var closesAfterReadings: Int?
  /// Every frame written to it, as each was asked for.
  var writes: [CGRect] = []

  init(pid: pid_t, number: CGWindowID, owner: String, element: Int, frame: CGRect) {
    self.pid = pid
    self.number = number
    self.owner = owner
    self.element = element
    self.frame = frame
  }

  var current: CGRect? {
    if let left = closesAfterReadings {
      closesAfterReadings = left - 1
      if left <= 1 { alive = false }
    }
    return alive ? frame : nil
  }

  func layOut(_ frame: CGRect) -> Bool {
    guard alive, !refuses else { return false }
    writes.append(frame)
    self.frame = frame
    return true
  }

  func putBack(_ frame: CGRect) -> Bool {
    guard alive else { return false }
    writes.append(frame)
    self.frame = frame
    return true
  }

  func place(_ side: WindowCommand, width: CGFloat, screen: ScreenArea, options: WindowOptions) -> CGRect? {
    guard alive, !refuses, side.isSide,
      let asked = screen.anchored(side, size: CGSize(width: width, height: screen.visible.height), edge: options.edge)
    else { return nil }
    writes.append(asked)
    frame = asked
    return asked
  }
}

/// The screen of the simulations: which processes run and when each started, the windows on
/// it, and what a panel listed each of them as.
@AXWorker final class SimScreen {
  var processes: [pid_t: UInt64] = [:]
  var bundles: [pid_t: String] = [:]
  var windows: [SimWindow] = []
  /// What a panel listed each window as, as the product keeps it.
  var claims: [LayoutWindow: Int] = [:]
  private var nextElement = 1

  func start(_ pid: pid_t, bundle: String, at started: UInt64) {
    processes[pid] = started
    bundles[pid] = bundle
  }

  /// The process ends: its windows go with it.
  func end(_ pid: pid_t) {
    processes[pid] = nil
    bundles[pid] = nil
    for window in windows where window.pid == pid { window.alive = false }
  }

  func open(_ pid: pid_t, owner: String, _ frame: CGRect, number: CGWindowID? = nil) -> SimWindow {
    let window = SimWindow(
      pid: pid, number: number ?? UInt32(100 + windows.count), owner: owner, element: nextElement, frame: frame)
    nextElement += 1
    windows.append(window)
    return window
  }

  func close(_ window: SimWindow) { window.alive = false }

  func started(_ pid: pid_t) -> UInt64? { processes[pid] }
  func key(_ window: SimWindow) -> LayoutWindow {
    LayoutWindow(pid: window.pid, id: window.number, started: processes[window.pid])
  }
  func onScreen() -> [OnScreenWindow] {
    windows.filter(\.alive).map { OnScreenWindow(id: $0.number, pid: $0.pid, owner: $0.owner, bounds: $0.frame, layer: 0) }
  }
  func facts(of pid: pid_t) -> [Int: WindowFacts] {
    Dictionary(uniqueKeysWithValues: windows.filter { $0.pid == pid && $0.alive }.map {
      ($0.element, WindowFacts(frame: $0.frame, title: "", standard: true, minimized: false, fullScreen: false, adjustable: $0.adjustable))
    })
  }

  /// What a page lists, by the steps the product lists by: the windows the screen has and
  /// accessibility knows, each claimed as its application answers for it now, and kept to the
  /// processes named where any are.
  func listed(permitted: Set<ProcessIdentity>?) -> [PresetCandidate] {
    let matches = LayoutCandidates.qualify(
      onScreen: onScreen(), screens: [screen], screen: 0, own: 999, only: nil, excluded: [], windows: { facts(of: $0) })
    let offered = LayoutCandidates.offered(matches, permitted: permitted, started: { started($0) }) { claims[$0] = $1 }
    return offered.map { PresetCandidate(window: $0.window, bundle: bundles[$0.window.pid]) }
  }

  /// Which of the windows a layout was given are still those windows, as the product is told
  /// when a panel opens.
  func confirmed(_ given: [LayoutWindow]) -> Set<LayoutWindow> {
    LayoutCandidates.confirmed(
      given, claimed: claims, onScreen: onScreen(), started: { started($0) }, windows: { facts(of: $0) })
  }

  /// The window a layout asks for, found again as the product finds it before anything moves.
  func found(_ key: LayoutWindow) -> SimWindow? {
    guard
      let element = PresetApplier.key(
        key, onScreen: onScreen(), facts: { facts(of: $0) }, started: { started($0) }, claimed: claims,
        taken: { _ in false })
    else { return nil }
    return windows.first { $0.pid == key.pid && $0.alive && $0.element == element }
  }

  /// Carries a layout out as the product does: every window found again as the one its place
  /// was given to, then all moved as one change.
  func apply(_ preset: LayoutPreset, to windows: [LayoutWindow]) -> PresetApplier.Outcome {
    guard let moves = PresetApplier.moves(preset, windows: windows, screen: screen, find: found) else { return .changed }
    return PresetApplier.place(moves)
  }

  /// How many frames were written to each window, in the order they were opened.
  func writes() -> [Int] { windows.map(\.writes.count) }
  func numbers() -> [CGWindowID] { windows.map(\.number) }
  var everyWrite: Int { windows.map(\.writes.count).reduce(0, +) }
  func frames() -> [LayoutWindow: CGRect] { Dictionary(uniqueKeysWithValues: windows.map { (key($0), $0.frame) }) }
  func keys() -> [LayoutWindow] { windows.map(key) }
  func number(_ window: SimWindow) -> CGWindowID { window.number }

  /// The desk the scenarios start from. `a` is the document, `b` and `c` two pages of a browser
  /// in one process, and `person` a window of the same application in another process, one no
  /// command of Flit is ever run on.
  static func desk() -> (SimScreen, SimWindow, SimWindow, SimWindow, SimWindow) {
    let sim = SimScreen()
    sim.start(10, bundle: text, at: 1_000)
    sim.start(20, bundle: chrome, at: 2_000)
    sim.start(21, bundle: chrome, at: 3_000)
    let a = sim.open(10, owner: "文本编辑", half)
    let b = sim.open(20, owner: "Google Chrome", across)
    let c = sim.open(20, owner: "Google Chrome", CGRect(x: 180, y: 270, width: 760, height: 480))
    let person = sim.open(21, owner: "Google Chrome", CGRect(x: 300, y: 150, width: 1000, height: 700))
    return (sim, a, b, c, person)
  }

  /// The layout saved from the desk: the document on the left, a page on the right.
  static func desk(_ a: SimWindow, _ b: SimWindow, id: UUID = UUID()) -> LayoutPreset {
    LayoutPreset(id: id, name: "Desk", screen: screen, slots: [
      LayoutSlot(application: text, frame: a.frame, in: screen.visible),
      LayoutSlot(application: chrome, frame: b.frame, in: screen.visible),
    ])
  }

  /// The processes of the run, as its harness names them to a session.
  static let run: Set<ProcessIdentity> = [ProcessIdentity(pid: 10, started: 1_000), ProcessIdentity(pid: 20, started: 2_000)]
}

/// What the run gave each place of a layout, as after the page that saved it: the screen was
/// listed first, and every window on it claimed as its application answered for it.
@AXWorker private func given(_ sim: SimScreen, _ preset: LayoutPreset, _ windows: [SimWindow]) -> [UUID: [Int: LayoutWindow]] {
  _ = sim.listed(permitted: nil)
  return [preset.id: Dictionary(uniqueKeysWithValues: windows.enumerated().map { ($0.offset, sim.key($0.element)) })]
}

/// A layout of three windows on the desk: the document, a page, and a third place apart.
@AXWorker private func three(_ sim: SimScreen, _ a: SimWindow, _ b: SimWindow) -> LayoutPreset {
  LayoutPreset(id: UUID(), name: "三扇", screen: screen, slots: [
    LayoutSlot(application: text, frame: a.frame, in: screen.visible),
    LayoutSlot(application: chrome, frame: b.frame, in: screen.visible),
    LayoutSlot(application: chrome, frame: CGRect(x: 1200, y: 400, width: 640, height: 480), in: screen.visible),
  ])
}

@Test @AXWorker func aPageGoneIsNotReplacedByTheOnlyWindowOfItsApplicationLeft() {
  let (sim, a, b, c, person) = SimScreen.desk()
  let desk = SimScreen.desk(a, b)
  let had = given(sim, desk, [a, b])
  // Both pages of the run are closed, and its browser ends with them. One window of that
  // application is left on the screen: the person's.
  sim.close(b)
  sim.close(c)
  sim.end(20)
  // As the installed Flit lists the screen: every window is offered.
  var pick = PresetPick(presets: [desk], candidates: sim.listed(permitted: nil), memories: had)
  #expect(pick.press(.confirm) == .stay && pick.placing == 0)
  // The document is had for its place again. The other place is open: the person's window is
  // offered to be named there, and is not had for it, alone as it is.
  #expect(pick.resolution == [.taken(sim.key(a)), .ambiguous([sim.key(person)])])
  #expect(!pick.settled && pick.open == 1 && pick.rows == [.slot(0), .slot(1), .candidate(1, sim.key(person))])
  // Return moves nothing, and says why.
  #expect(pick.press(.confirm) == .stay && pick.problem == Strings.presetUnsettled(1))
  #expect(pick.assignment == [sim.key(a)])
  #expect(sim.apply(desk, to: pick.assignment) == .changed)
  #expect(sim.everyWrite == 0)
  let before = sim.writes()
  // Only the user coming to that line names it. Then the layout is placed on the document and
  // on that window, and on nothing else.
  pick.arrive(at: .candidate(1, sim.key(person)))
  guard case .apply(let placed, let windows) = pick.press(.confirm) else {
    Issue.record("expected the layout to be applied once the user named a window")
    return
  }
  #expect(placed == desk && windows == [sim.key(a), sim.key(person)])
  #expect(sim.apply(placed, to: windows) == .applied)
  #expect(sim.writes() == [1, 0, 0, 1])
  print("SAFETY only-window-left (two processes of one application): before the user names one, writes to document, pages, the person's window \(before); after the user names the person's window for the open place, \(sim.writes())")

  // As an inspection session lists it: the windows of the processes the harness named, and
  // none other. The person's window is neither offered nor had.
  let (session, d, e, f, theirs) = SimScreen.desk()
  let saved = SimScreen.desk(d, e)
  session.close(e)
  session.close(f)
  session.end(20)
  var limited = PresetPick(presets: [saved], candidates: session.listed(permitted: SimScreen.run), memories: given(session, saved, [d, e]))
  #expect(limited.press(.confirm) == .stay)
  #expect(limited.resolution == [.taken(session.key(d)), .missing([])])
  #expect(!session.listed(permitted: SimScreen.run).contains { $0.id == session.key(theirs) })
  #expect(limited.press(.confirm) == .stay && session.everyWrite == 0)
  print("SAFETY only-window-left (inspection session named the run's processes): writes \(session.writes())")
}

@Test @AXWorker func aPageGoneIsNotReplacedByAnotherOfItsProcess() {
  let (sim, a, b, c, person) = SimScreen.desk()
  let desk = SimScreen.desk(a, b)
  let had = given(sim, desk, [a, b])
  // One page is closed; the other page of the same process is left, and the person's window.
  sim.close(b)
  var pick = PresetPick(presets: [desk], candidates: sim.listed(permitted: nil), memories: had)
  #expect(pick.press(.confirm) == .stay)
  #expect(pick.resolution == [.taken(sim.key(a)), .ambiguous([sim.key(c), sim.key(person)])])
  #expect(pick.press(.confirm) == .stay && !pick.settled)
  #expect(sim.apply(desk, to: pick.assignment) == .changed && sim.everyWrite == 0)
  print("SAFETY same-process windows: one page closed, one left: writes \(sim.writes())")

  // Both pages where they were: the layout is had for both places, and Return places it.
  let (whole, d, e, _, _) = SimScreen.desk()
  let both = SimScreen.desk(d, e)
  var kept = PresetPick(presets: [both], candidates: whole.listed(permitted: nil), memories: given(whole, both, [d, e]))
  #expect(kept.press(.confirm) == .stay && kept.settled)
  guard case .apply(_, let windows) = kept.press(.confirm) else {
    Issue.record("expected the layout to be applied with both of its windows where they were")
    return
  }
  #expect(windows == [whole.key(d), whole.key(e)] && whole.apply(both, to: windows) == .applied)
  #expect(whole.writes() == [1, 1, 0, 0])
  print("SAFETY same-process windows: both pages where they were: writes \(whole.writes())")
}

@Test @AXWorker func afterARestartNoPlaceIsHadForAWindowThatStandsThereStill() {
  let (sim, a, b, c, person) = SimScreen.desk()
  let desk = SimScreen.desk(a, b)
  let had = given(sim, desk, [a, b])
  // Flit starts again: what it knew of the windows the layout was given is gone with the run
  // before, the windows standing where they did.
  var pick = PresetPick(presets: [desk], candidates: sim.listed(permitted: nil))
  #expect(pick.press(.confirm) == .stay)
  #expect(pick.resolution == [.ambiguous([sim.key(a)]), .ambiguous([sim.key(b), sim.key(c), sim.key(person)])])
  #expect(pick.press(.confirm) == .stay && !pick.settled && sim.everyWrite == 0)
  print("SAFETY restart of Flit: writes \(sim.writes())")

  // The browser starts again under another number, and its pages come back under the numbers
  // they had: no place is had for them, the document's alone.
  sim.end(20)
  sim.start(22, bundle: chrome, at: 5_000)
  let again = sim.open(22, owner: "Google Chrome", across, number: b.number)
  let third = sim.open(22, owner: "Google Chrome", c.frame, number: c.number)
  var restarted = PresetPick(presets: [desk], candidates: sim.listed(permitted: nil), memories: had)
  #expect(restarted.press(.confirm) == .stay)
  // The windows are offered in the order of the screen: the person's was opened before the pages came back.
  #expect(restarted.resolution == [.taken(sim.key(a)), .ambiguous([sim.key(person), sim.key(again), sim.key(third)])])
  #expect(restarted.press(.confirm) == .stay && !restarted.settled && sim.everyWrite == 0)
  // A window of the new process is had only by being named; and then it is that window.
  restarted.arrive(at: .candidate(1, sim.key(again)))
  guard case .apply(_, let windows) = restarted.press(.confirm) else {
    Issue.record("expected the layout to be applied once a window of the new process was named")
    return
  }
  #expect(windows == [sim.key(a), sim.key(again)] && sim.apply(desk, to: windows) == .applied)
  #expect(sim.writes() == [1, 0, 0, 0, 1, 0])
  print("SAFETY restart of the browser: before the user names one, writes 0; after, \(sim.writes())")
}

@Test @AXWorker func aNumberTakenByAnotherSinceIsNotTheWindowItWas() {
  let (sim, a, b, _, person) = SimScreen.desk()
  let desk = SimScreen.desk(a, b)
  let had = given(sim, desk, [a, b])
  // The browser of the run ends, and another process of the same application has its number
  // since, with a window under the number the page had.
  sim.end(20)
  sim.start(20, bundle: chrome, at: 9_000)
  let stranger = sim.open(20, owner: "Google Chrome", across, number: b.number)
  // By the harness's naming the process of the run was number 20, started at 2,000: the other
  // is not it, and its window is not offered to a session.
  #expect(!sim.listed(permitted: SimScreen.run).contains { $0.id == sim.key(stranger) })
  #expect(sim.confirmed(Array(had[desk.id]!.values)) == [sim.key(a)])
  var pick = PresetPick(presets: [desk], candidates: sim.listed(permitted: nil), memories: had)
  #expect(pick.press(.confirm) == .stay)
  #expect(pick.resolution == [.taken(sim.key(a)), .ambiguous([sim.key(person), sim.key(stranger)])])
  #expect(pick.press(.confirm) == .stay && sim.everyWrite == 0)
  print("SAFETY identity reused (another process has the number, a window the number of the page): writes \(sim.writes())")

  // A window of the same process takes the number of the page that was closed: the same
  // number in the same process, and another window.
  let (same, d, e, _, _) = SimScreen.desk()
  let two = SimScreen.desk(d, e)
  let kept = given(same, two, [d, e])
  same.close(e)
  let born = same.open(20, owner: "Google Chrome", across, number: e.number)
  // The listing no longer knows, for that place, the window it claimed: the place is open, and
  // the window born under the number is offered to be named.
  #expect(same.confirmed(Array(kept[two.id]!.values)) == [same.key(d)])
  // Had the place stood by the number alone, nothing would be moved all the same: the window
  // is not the one the place was given to.
  #expect(same.key(born) == same.key(e))
  #expect(same.apply(two, to: [same.key(d), same.key(born)]) == .changed && same.everyWrite == 0)
  print("SAFETY identity reused (another window of the process has the number): writes \(same.writes())")
}

@Test @AXWorker func aWindowGoneOnceTheLayoutWasConfirmedMovesNoneOfTheOthers() {
  let (sim, a, b, c, _) = SimScreen.desk()
  let layout = three(sim, a, b)
  var pick = PresetPick(presets: [layout], candidates: sim.listed(permitted: nil), memories: given(sim, layout, [a, b, c]))
  #expect(pick.press(.confirm) == .stay && pick.settled)
  guard case .apply(let confirmed, let windows) = pick.press(.confirm) else {
    Issue.record("expected the layout of three to be applied")
    return
  }
  // The page is closed before anything is asked of any window: nothing moves, the others included.
  sim.close(b)
  #expect(sim.apply(confirmed, to: windows) == .changed && sim.everyWrite == 0)
  let gone = sim.writes()
  // It closes between the reading before the moves and its own: the document, gone ahead, is
  // put back where it was; the third window is not touched.
  b.alive = true
  b.closesAfterReadings = 2
  #expect(sim.apply(confirmed, to: windows) == .failed)
  #expect(sim.writes() == [2, 0, 0, 0] && a.frame == half)
  let between = sim.writes()
  // It will not go where the layout has it: the same, all back where they were. The window
  // that would not go is asked for its own frame once more, as every window that went is.
  b.alive = true
  b.closesAfterReadings = nil
  b.refuses = true
  #expect(sim.apply(confirmed, to: windows) == .failed)
  #expect(sim.writes() == [4, 1, 0, 0] && a.frame == half && b.frame == across)
  // Whole, the three go, and the person's window stays.
  b.refuses = false
  #expect(sim.apply(confirmed, to: windows) == .applied)
  #expect(sim.writes() == [5, 2, 1, 0])
  print("SAFETY gone after confirming (three windows): closed before the preflight \(gone); closed between the preflight and its move \(between); whole \(sim.writes())")
}

@Test @AXWorker func aLayoutOfTwoOrThreeWindowsMovesAsOneOrNotAtAll() {
  let (sim, a, b, c, person) = SimScreen.desk()
  let two = SimScreen.desk(a, b)
  let layout = three(sim, a, b)
  // Each window of each layout gone in turn, the others where they were: Return moves nothing.
  for preset in [two, layout] {
    let windows = preset.slots.count == 2 ? [a, b] : [a, b, c]
    let had = given(sim, preset, windows)
    for gone in windows {
      for window in windows { window.alive = true }
      sim.close(gone)
      var pick = PresetPick(presets: [preset], candidates: sim.listed(permitted: nil), memories: had)
      #expect(pick.press(.confirm) == .stay && pick.placing == 0)
      #expect(!pick.settled && pick.open == 1 && pick.resolution.first { $0.placed == nil } != nil)
      #expect(pick.press(.confirm) == .stay && pick.problem == Strings.presetUnsettled(1))
      #expect(sim.apply(preset, to: pick.assignment) == .changed)
    }
  }
  // Two of three gone: the same.
  sim.close(b)
  sim.close(c)
  var less = PresetPick(presets: [layout], candidates: sim.listed(permitted: nil), memories: given(sim, layout, [a, b, c]))
  #expect(less.press(.confirm) == .stay && less.open == 2 && less.press(.confirm) == .stay)
  #expect(sim.apply(layout, to: less.assignment) == .changed && sim.everyWrite == 0)
  let partly = sim.writes()
  for window in [b, c, person] { window.alive = true }
  // The page shows what it listed when it opened. A window closed behind it is still had
  // there, and Return asks for the layout; the windows are found again before anything moves.
  var behind = PresetPick(presets: [layout], candidates: sim.listed(permitted: nil), memories: given(sim, layout, [a, b, c]))
  #expect(behind.press(.confirm) == .stay && behind.settled)
  sim.close(c)
  #expect(behind.settled)
  guard case .apply(_, let stale) = behind.press(.confirm) else {
    Issue.record("expected Return to ask for the layout while the page still had a window that was closed behind it")
    return
  }
  #expect(stale == [sim.key(a), sim.key(b), sim.key(c)] && sim.apply(layout, to: stale) == .changed && sim.everyWrite == 0)

  // The user opens the page again and names the person's window for the open place, and
  // confirms; that window is gone before anything is asked. The whole group stays where it
  // was: a preflight that fails writes to no window at all, those that would have moved included.
  var named = PresetPick(presets: [layout], candidates: sim.listed(permitted: nil), memories: given(sim, layout, [a, b, c]))
  #expect(named.press(.confirm) == .stay && named.open == 1)
  named.arrive(at: .candidate(2, sim.key(person)))
  #expect(named.settled)
  guard case .apply(_, let windows) = named.press(.confirm) else {
    Issue.record("expected the layout to be applied with the person's window named")
    return
  }
  #expect(windows == [sim.key(a), sim.key(b), sim.key(person)])
  sim.close(person)
  #expect(sim.apply(layout, to: windows) == .changed && sim.everyWrite == 0)
  print("SAFETY two- and three-window layouts, one and two windows gone: writes \(partly); a window named and gone before the preflight: writes \(sim.writes())")
}

@Test @AXWorker func aPairWhosePartnerIsGoneDoesNotTakeTheWindowLeftOfItsApplication() {
  let (sim, a, b, c, person) = SimScreen.desk()
  // Flit put the document on the left and a page on the right: a pair.
  var sides = SideLayouts<Int>()
  let left = SideLayout(side: .left, screen: screen, frame: half, asked: 960, minimum: nil)
  let right = SideLayout(side: .right, screen: screen, frame: across, asked: 960, minimum: nil)
  sides.record(a.element, left)
  sides.record(b.element, right)
  func frame(_ element: Int) -> CGRect? { sim.windows.first { $0.element == element && $0.alive }?.frame }
  func asking(_ sides: inout SideLayouts<Int>) -> SideLayouts<Int>.Counterpart {
    sides.counterpart(on: screen, of: .left, otherThan: a.element, current: frame, onScreen: { _ in true })
  }
  #expect(asking(&sides) == .found(b.element, right))
  // The page is closed. The side it took has lost its window: the other page of the same
  // process and the person's window stand where they do, and neither is had in its place.
  sim.close(b)
  #expect(asking(&sides) == .lost && sides.partner(on: screen, of: .left, otherThan: a.element, current: frame, onScreen: { _ in true }) == nil)
  // Gone for long enough that Flit has dropped the window itself: the side is lost still.
  sides.vanish(b.element)
  #expect(asking(&sides) == .lost)
  // Changed by hand instead: the pair was ended by the user, and the side is as one nothing was ever put on.
  var ended = SideLayouts<Int>()
  ended.record(a.element, left)
  ended.record(b.element, right)
  b.alive = true
  b.frame = b.frame.offsetBy(dx: 40, dy: 0)
  #expect(asking(&ended) == .none && ended.layout(b.element) == nil)
  b.frame = across

  // The panel, with the person's window the only other window on the screen: nothing is chosen
  // for the other side while a window Flit put there is gone; it is chosen where none was.
  let theirs = LayoutCandidate<LayoutWindow>(
    key: sim.key(person), windowID: person.number, pid: person.pid, application: "Google Chrome", title: "",
    frame: person.frame)
  let lost = LayoutChoice(
    before: a.frame, screen: screen, available: 1920, candidates: [theirs], partner: nil, side: .left, lost: true)
  #expect(lost.other == nil && lost.focus == .ratio)
  let open = LayoutChoice(
    before: a.frame, screen: screen, available: 1920, candidates: [theirs], partner: nil, side: .left)
  #expect(open.other == sim.key(person))
  // Confirmed with nothing chosen for the other side, the step moves the document alone.
  sim.close(c)
  if case .applied(_, let shared) = Splitter.step(
    side: .left, asked: 576, available: 1920, driving: a, partner: nil, partnerMinimum: nil, screen: screen,
    options: .init(), link: false)
  {
    #expect(shared == nil)
  } else {
    Issue.record("expected the document to be placed alone")
  }
  #expect(sim.writes() == [1, 0, 0, 0])
  print("SAFETY pair whose partner is gone: the person's window chosen for the other side \(open.other != nil) with no window of Flit's lost, \(lost.other != nil) with one lost; writes \(sim.writes())")
}

@Test @AXWorker func anInspectionSessionListsTheWindowsOfTheRunAlone() {
  let (sim, a, b, c, person) = SimScreen.desk()
  // The installed Flit lists every window; a session lists those of the processes its harness
  // named, by number and by start, and none when it named none.
  #expect(sim.listed(permitted: SimScreen.run).map(\.id) == [a, b, c].map(sim.key))
  #expect(sim.listed(permitted: []).isEmpty)
  // Every window a session lists is claimed as its application answers for it now, and no
  // other: of the person's window nothing is kept. The installed Flit lists and claims all.
  #expect(Set(sim.claims.values) == Set([a.element, b.element, c.element]))
  #expect(sim.listed(permitted: nil).map(\.id) == sim.keys())
  #expect(Set(sim.claims.values) == Set([a, b, c, person].map(\.element)))
  // Both pages closed: for a side, as for a place, the person's window is not offered, whatever
  // is left of that application.
  sim.close(b)
  sim.close(c)
  sim.end(20)
  #expect(sim.listed(permitted: SimScreen.run).map(\.id) == [sim.key(a)])
  #expect(sim.listed(permitted: nil).map(\.id) == [sim.key(a), sim.key(person)])
  print("SAFETY inspection session: listed \(sim.listed(permitted: SimScreen.run).count) window of the run, the person's window \(sim.listed(permitted: SimScreen.run).contains { $0.id == sim.key(person) })")
}

@Test @MainActor func thePanelKeepsThePlaceOfAGoneWindowOpenUntilTheUserNamesOne() async throws {
  let (sim, _, b, c, _) = await SimScreen.desk()
  let keys = await sim.keys()
  let frames = await sim.frames()
  let numbers = await sim.numbers()
  // The layout is saved from the page, with the document and a page of the run chosen.
  let saving = LayoutPanelModel.saving(screen: screen, screens: [screen], presets: [])
  saving.offer(await sim.listed(permitted: SimScreen.run), current: frames[keys[0]] ?? .zero)
  saving.toggle(keys[1])
  saving.toName()
  saving.typeName("Desk")
  guard case .done(.saved(let desk, let saved)) = saving.press(.confirm) else {
    Issue.record("expected the layout to be saved")
    return
  }
  #expect(saved == [keys[0], keys[1]])
  LayoutPresetMemory.remember(desk, saved)
  defer { LayoutPresetMemory.forget(desk) }
  // Both pages are closed and the browser that showed them ends.
  await sim.close(b)
  await sim.close(c)
  await sim.end(20)
  // The page of saved layouts opens. Its listing claims what it lists, and tells which of the
  // windows the layout was given are still those windows: the document alone.
  let placing = LayoutPanelModel.placing(
    screen: screen, screens: [screen], presets: [desk], memories: LayoutPresetMemory.all)
  let had = Array((LayoutPresetMemory.all[desk.id] ?? [:]).values)
  let confirmed = await sim.confirmed(had)
  #expect(confirmed == [keys[0]])
  placing.offer(await sim.listed(permitted: nil), current: frames[keys[0]] ?? .zero, confirmed: confirmed)
  #expect(placing.press(.confirm) == .stay && placing.goesBack)
  #expect(placing.status.text == Strings.presetUnsettled(1) && !placing.canConfirm)
  #expect(placing.press(.confirm) == .stay && placing.page == .presets)
  #expect(await sim.everyWrite == 0)
  // The line of a place that is had names its window by its number; an open one names none.
  let pick = try #require(placing.pick)
  #expect(PresetPick.line(of: 0, had: pick.resolution[0].placed) == "layout.slot.1.\(numbers[0])")
  #expect(PresetPick.line(of: 1, had: pick.resolution[1].placed) == "layout.slot.2")
  #expect(pick.resolution[1].placed == nil && pick.resolution[1].candidates == [keys[3]])
  // The user comes to the line of the person's window: it is named for the place, and only
  // then is the layout placed — on the document and on that window.
  placing.arrive(at: .candidate(1, keys[3]))
  #expect(placing.canConfirm)
  guard case .done(.place(let placed, let windows)) = placing.press(.confirm) else {
    Issue.record("expected the layout to be applied once the user named a window")
    return
  }
  #expect(placed == desk && windows == [keys[0], keys[3]])
  #expect(await sim.apply(placed, to: windows) == .applied)
  print("SAFETY the panel after both pages are closed: before the user names a window, writes 0; after, \(await sim.writes())")
}
