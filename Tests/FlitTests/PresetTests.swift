import Foundation
import Testing

@testable import Flit

private let screen = ScreenArea(
  displayID: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
  visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
private let text = "com.apple.TextEdit", chrome = "com.google.Chrome"

private func candidate(
  _ id: UInt32, _ pid: pid_t, _ application: String, bundle: String?, _ frame: CGRect,
  title: String = "", started: UInt64? = nil
) -> PresetCandidate {
  PresetCandidate(
    window: LayoutCandidate(
      key: LayoutWindow(pid: pid, id: id, started: started), windowID: id, pid: pid, application: application,
      title: title, frame: frame),
    bundle: bundle)
}

private func preset(_ name: String, _ applications: [String]) -> LayoutPreset {
  var origin: CGFloat = 0
  let slots = applications.map { application -> LayoutSlot in
    defer { origin += 400 }
    return LayoutSlot(
      application: application, frame: CGRect(x: origin, y: 200, width: 380, height: 500),
      in: screen.visible)
  }
  return LayoutPreset(name: name, screen: screen, slots: slots)
}

private let document = CGRect(x: 140, y: 188, width: 760, height: 512)
private let page = CGRect(x: 1040, y: 120, width: 760, height: 600)
private let t1 = candidate(1, 10, "文本编辑", bundle: text, document, title: "合成文稿.txt")
private let c1 = candidate(2, 20, "Google Chrome", bundle: chrome, page, title: "合成页面")
private let c2 = candidate(3, 20, "Google Chrome", bundle: chrome, CGRect(x: 160, y: 90, width: 900, height: 700), title: "合成页面")
private let loose = candidate(4, 30, "Unnamed", bundle: nil, document)

@Test func aSlotKeepsItsPlaceAsAShareOfTheUsableArea() {
  // In the area it was taken from, a place gives back the very frame.
  for frame in [document, page, CGRect(x: 0, y: 30, width: 960, height: 989), CGRect(x: 8, y: 38, width: 1904, height: 973),
                CGRect(x: -200, y: 1019, width: 300, height: 40)] {
    #expect(LayoutSlot(application: text, frame: frame, in: screen.visible).frame(in: screen.visible) == frame)
  }
  // In the usable area of another screen it keeps its share.
  let laptop = CGRect(x: 0, y: 23, width: 1280, height: 777)
  let half = LayoutSlot(application: text, frame: CGRect(x: 0, y: 30, width: 960, height: 989), in: screen.visible)
  #expect(half.frame(in: laptop) == CGRect(x: 0, y: 23, width: 640, height: 777))
  #expect(abs(Double(half.frame(in: laptop).width) / Double(laptop.width) - half.width) < 1e-9)
}

@Test func aPresetKeepsTheApplicationsAndThePlacesAndNothingOfTheWindows() throws {
  let saved = preset("写作", [text, chrome])
  let data = try JSONEncoder().encode([saved])
  let object = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
  #expect(Set(object[0].keys) == ["id", "name", "screen", "visible", "slots"])
  let slots = try #require(object[0]["slots"] as? [[String: Any]])
  #expect(slots.map { Set($0.keys) } == [Set(["application", "x", "y", "width", "height"]), Set(["application", "x", "y", "width", "height"])])
  #expect(slots.map { $0["application"] as? String } == [text, chrome])
  let text = String(decoding: data, as: UTF8.self)
  // The name of an application as it is shown, a title, and a path are nowhere in it.
  #expect(!text.contains("合成") && !text.contains("Google Chrome") && !text.contains("文本编辑") && !text.contains("/Users"))
  #expect(try JSONDecoder().decode([LayoutPreset].self, from: data) == [saved])
  // What is not a layout of two or three windows is not read as one.
  for broken in [preset("一", [text]), preset("四", [text, chrome, text, chrome]),
                 LayoutPreset(name: "  ", screen: screen, slots: preset("a", [text, chrome]).slots)] {
    let encoded = try JSONEncoder().encode([broken])
    #expect(throws: (any Error).self) { try JSONDecoder().decode([LayoutPreset].self, from: encoded) }
  }
  var unfit = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preset("a", [text, chrome]))) as! [String: Any]
  unfit["slots"] = [["application": text, "x": 0.5, "y": 0.2, "width": 0, "height": 0.5]]
  #expect(throws: (any Error).self) {
    try JSONDecoder().decode(LayoutPreset.self, from: JSONSerialization.data(withJSONObject: unfit))
  }
  // A name is trimmed on the way in.
  #expect(preset("  写作 \n", [text, chrome]).name == "写作")
}

@Test func aNameIsTrimmedShortAndNotOneAlreadyUsed() {
  let saved = preset("写作", [text, chrome])
  #expect(LayoutPreset.problem(with: " 阅读 ", among: [saved]) == nil)
  #expect(LayoutPreset.problem(with: "  ", among: [saved]) == Strings.presetNameNeeded)
  #expect(LayoutPreset.problem(with: "写作", among: [saved]) == Strings.presetNameTaken)
  #expect(LayoutPreset.problem(with: String(repeating: "字", count: LayoutPreset.nameLimit + 1), among: []) == Strings.presetNameLong(LayoutPreset.nameLimit))
  #expect(LayoutPreset.problem(with: String(repeating: "字", count: LayoutPreset.nameLimit), among: []) == nil)
}

@Test func theScreenOfAPresetIsFoundAgainOrTheOneCoveringIt() {
  let saved = preset("写作", [text, chrome])
  let laptop = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), visible: CGRect(x: 0, y: 23, width: 1280, height: 777))
  // The same screen, with its identifier this time, comes first.
  var same = screen
  same.displayID = 99
  #expect(LayoutPreset.screen(for: saved, among: [laptop, same])?.displayID == 99)
  // Without it, the screen that covers most of where it was; and none, when none does.
  #expect(LayoutPreset.screen(for: saved, among: [laptop]) == laptop)
  let away = ScreenArea(frame: CGRect(x: -3000, y: 0, width: 1280, height: 800), visible: CGRect(x: -3000, y: 23, width: 1280, height: 777))
  #expect(LayoutPreset.screen(for: saved, among: [away]) == nil)
  #expect(LayoutPreset.screen(for: saved, among: []) == nil)
}

@Test func aPlaceIsHadOnlyForAWindowTheUserGaveIt() {
  // Nothing was given for any place: the one window of an application on the screen is
  // offered to its place, and is not had for it.
  #expect(
    PresetResolution.resolve(preset("写作", [chrome, text]), among: [t1, c1], named: [:])
      == [.ambiguous([c1.id]), .ambiguous([t1.id])])
  // Given before, a place each: each is had for its place.
  #expect(
    PresetResolution.resolve(
      preset("写作", [chrome, text]), among: [t1, c1], named: [:], remembered: [0: c1.id, 1: t1.id])
      == [.taken(c1.id), .taken(t1.id)])
  // Two windows of one application and none given: both places show both.
  #expect(
    PresetResolution.resolve(preset("双页", [chrome, chrome]), among: [c1, c2], named: [:])
      == [.ambiguous([c1.id, c2.id]), .ambiguous([c1.id, c2.id])])
  // With three on the screen for two places, still nothing is had.
  let c3 = candidate(9, 20, "Google Chrome", bundle: chrome, page)
  #expect(
    PresetResolution.resolve(preset("双页", [chrome, text]), among: [c1, c2, c3, t1], named: [:])
      == [.ambiguous([c1.id, c2.id, c3.id]), .ambiguous([t1.id])])
  // A window without an identifier is never matched to an application.
  #expect(
    PresetResolution.resolve(preset("写作", [text]), among: [t1, loose], named: [:], remembered: [0: t1.id])
      == [.taken(t1.id)])
  // One window of an application, given for the first of its places: the other places are
  // open, and offer nothing of that application.
  #expect(
    PresetResolution.resolve(preset("双页", [chrome, chrome]), among: [c1], named: [:], remembered: [0: c1.id])
      == [.taken(c1.id), .missing([])])
  #expect(
    PresetResolution.resolve(
      preset("三页", [chrome, chrome, chrome]), among: [c1], named: [:], remembered: [0: c1.id])
      == [.taken(c1.id), .missing([]), .missing([])])
  // A window had for its own place is not offered to a place of another application that has
  // none; one the user named for another place is, and it changes places rather than being
  // used twice.
  let note = candidate(5, 40, "备忘录", bundle: "com.apple.Notes", page)
  #expect(
    PresetResolution.resolve(preset("写作", [text, chrome]), among: [t1, note], named: [:], remembered: [0: t1.id])
      == [.taken(t1.id), .missing([note.id])])
  #expect(
    PresetResolution.resolve(preset("双页", [chrome, chrome]), among: [t1, note], named: [0: t1.id])
      == [.chosen(t1.id), .missing([note.id, t1.id])])
  #expect(
    PresetResolution.resolve(
      preset("双页", [chrome, chrome]), among: [t1, note], named: [0: t1.id, 1: t1.id])
      == [.chosen(t1.id), .missing([note.id, t1.id])])
}

@Test func anInspectionSessionOffersOnlyTheWindowsOfTheProcessesItWasGiven() {
  // Outside an inspection session every window listed is offered. In one, a place is never
  // offered a window of a process its harness did not name, whatever application it is.
  let page = candidate(2, 20, "Google Chrome", bundle: chrome, page, started: 2_000)
  let mine = candidate(1, 10, "文本编辑", bundle: text, document, title: "合成文稿.txt", started: 1_000)
  #expect(LayoutCandidates.named([mine.window, page.window], by: nil) == [mine.window, page.window])
  #expect(
    LayoutCandidates.named([mine.window, page.window], by: [ProcessIdentity(pid: 10, started: 1_000)]) == [mine.window])
  #expect(LayoutCandidates.named([mine.window, page.window], by: []).isEmpty)
  // A process is named by its number and by when it started: another that has the number since
  // is not named, and a window whose start was not read is of no process named.
  #expect(LayoutCandidates.named([page.window], by: [ProcessIdentity(pid: 20, started: 1_999)]).isEmpty)
  #expect(LayoutCandidates.named([c1.window], by: [ProcessIdentity(pid: 20, started: 0)]).isEmpty)
  var pick = PresetPick(presets: [preset("写作", [text, chrome])], candidates: [t1, c1])
  pick.candidates = [t1.window, c1.window].filter { $0.pid == 10 }.map {
    PresetCandidate(window: $0, bundle: $0.pid == 10 ? text : chrome)
  }
  #expect(pick.press(.confirm) == .stay && pick.resolution == [.ambiguous([t1.id]), .missing([t1.id])] && !pick.settled)
}

@Test func aWindowGoneIsNotReplacedByAnotherOfItsApplication() {
  let both = preset("双页", [chrome, chrome])
  // Two windows of one process, given for the two places before.
  #expect(
    PresetResolution.resolve(both, among: [c1, c2], named: [:], remembered: [0: c1.id, 1: c2.id])
      == [.taken(c1.id), .taken(c2.id)])
  // The second is closed and one other window of the same process is left: its place is open.
  // That window is shown to be named, and is not had, alone as it is.
  let c3 = candidate(9, 20, "Google Chrome", bundle: chrome, page)
  #expect(
    PresetResolution.resolve(both, among: [c1, c3], named: [:], remembered: [0: c1.id, 1: c2.id])
      == [.taken(c1.id), .ambiguous([c3.id])])
  // One window of another process of the same application, as another profile is: the same.
  let other = candidate(11, 21, "Google Chrome", bundle: chrome, page)
  #expect(
    PresetResolution.resolve(both, among: [c1, other], named: [:], remembered: [0: c1.id, 1: c2.id])
      == [.taken(c1.id), .ambiguous([other.id])])
  // The same number of a window under another process is not the window that was given: the
  // place is open, and that window is offered to be named as any other of the application.
  let twin = candidate(3, 22, "Google Chrome", bundle: chrome, page)
  #expect(
    PresetResolution.resolve(both, among: [c1, twin], named: [:], remembered: [0: c1.id, 1: c2.id])
      == [.taken(c1.id), .ambiguous([twin.id])])
  // A window named for a place and gone leaves it open: the one given before does not step
  // back in.
  #expect(
    PresetResolution.resolve(both, among: [c1, c3], named: [1: c2.id], remembered: [0: c1.id, 1: c3.id])
      == [.taken(c1.id), .ambiguous([c3.id])])
  // A layout known again only by what was saved, as after a restart of Flit: no window is had
  // for a place, whatever is the one window of its application on the screen.
  #expect(
    PresetResolution.resolve(preset("写作", [text]), among: [t1], named: [:])
      == [.ambiguous([t1.id])])
}

@Test func aNamedWindowGoesToItsPlaceAndTheOneLeftWaitsToBeNamed() {
  let both = preset("双页", [chrome, chrome])
  // Naming one of two for the first place leaves the other open for the second: it is not
  // had for it without the user.
  #expect(
    PresetResolution.resolve(both, among: [c1, c2], named: [0: c2.id])
      == [.chosen(c2.id), .ambiguous([c1.id])])
  // Three on the screen: the second place has the other two to choose from.
  let c3 = candidate(9, 20, "Google Chrome", bundle: chrome, page)
  #expect(
    PresetResolution.resolve(both, among: [c1, c2, c3], named: [0: c2.id])
      == [.chosen(c2.id), .ambiguous([c1.id, c3.id])])
  // A window named where the application has none goes there, as any other would.
  #expect(
    PresetResolution.resolve(preset("写作", [text, chrome]), among: [t1, c1, c2], named: [1: c2.id])
      == [.ambiguous([t1.id]), .chosen(c2.id)])
  // Named for a place it is no longer on the screen for: the place is open again.
  let gone = LayoutWindow(pid: 20, id: 77)
  #expect(
    PresetResolution.resolve(both, among: [c1, c2], named: [0: gone])
      == [.ambiguous([c1.id, c2.id]), .ambiguous([c1.id, c2.id])])
  // Named now where another was given before: the one named now stands, and the place the
  // other was given is open if that one is taken from it.
  #expect(
    PresetResolution.resolve(both, among: [c1, c2], named: [0: c1.id], remembered: [0: c2.id, 1: c1.id])
      == [.chosen(c1.id), .ambiguous([c2.id])])
}

@Test func aNamedWindowIsNeverUsedForTwoPlaces() {
  // The same window named for both places goes to the first; the second is open.
  #expect(
    PresetResolution.resolve(preset("双页", [chrome, chrome]), among: [c1, c2], named: [0: c1.id, 1: c1.id])
      == [.chosen(c1.id), .ambiguous([c2.id])])
  #expect(
    PresetResolution.resolve(preset("双页", [chrome, text]), among: [t1, c1, c2], named: [1: t1.id])
      == [.ambiguous([c1.id, c2.id]), .chosen(t1.id)])
}

/// A window on a screen that does as asked, or does not, and says where it is.
@AXWorker final class LayoutPaneFake: LayoutPane {
  var frame: CGRect?
  var refuses = false
  var moves: [CGRect] = []

  init(_ frame: CGRect?) { self.frame = frame }

  var current: CGRect? { frame }
  func layOut(_ frame: CGRect) -> Bool {
    guard !refuses else { return false }
    moves.append(frame)
    self.frame = frame
    return true
  }
  func putBack(_ frame: CGRect) -> Bool {
    moves.append(frame)
    self.frame = frame
    return true
  }
}

@Test @AXWorker func windowsMoveTogetherOrNotAtAll() {
  let a = LayoutPaneFake(document), b = LayoutPaneFake(page)
  #expect(LayoutSet.place([(a, CGRect(x: 0, y: 30, width: 960, height: 989)), (b, CGRect(x: 960, y: 30, width: 960, height: 989))]) == .applied)
  #expect(a.frame == CGRect(x: 0, y: 30, width: 960, height: 989) && b.frame?.minX == 960)
  // The second will not go: the first is back where it was, and so is the second.
  let c = LayoutPaneFake(document), d = LayoutPaneFake(page)
  d.refuses = true
  #expect(LayoutSet.place([(c, CGRect(x: 0, y: 30, width: 960, height: 989)), (d, CGRect(x: 960, y: 30, width: 960, height: 989))]) == .failed)
  #expect(c.frame == document && d.frame == page && c.moves.count == 2 && d.moves.count == 1)
  // One that cannot be read ends it the same way, before anything moves and after.
  let e = LayoutPaneFake(document), unreadable = LayoutPaneFake(nil)
  #expect(LayoutSet.place([(e, CGRect(x: 0, y: 30, width: 960, height: 989)), (unreadable, page)]) == .failed)
  // It went, and went back: two moves, and it is where it was.
  #expect(e.frame == document && e.moves == [CGRect(x: 0, y: 30, width: 960, height: 989), document])
  // Read first, the one that cannot be read ends it before anything moves.
  #expect(LayoutSet.place([(unreadable, page), (e, page)]) == .failed && e.moves.count == 2)
  #expect(LayoutSet.place([(LayoutPaneFake(nil), page)]) == .failed)
  #expect(LayoutSet.place([(LayoutPaneFake(document), page)]) == .applied)
}

@Test func aDraftStartsWithTheCurrentWindowAndSavesOnlyWhole() {
  var draft = PresetDraft(candidates: [t1, c1, loose], screen: screen, existing: [preset("写作", [text, chrome])], current: document)
  #expect(draft.chosen == [t1.id] && draft.focus == .list(0))
  // One window is not a layout; the reason is told and nothing is saved.
  #expect(draft.press(.confirm) == .stay && draft.problem == Strings.presetCountProblem(1, 2, 3))
  // The line of the space bar is marked; once more, unmarked.
  #expect(draft.press(.space) == .stay && draft.chosen.isEmpty)
  #expect(draft.press(.space) == .stay && draft.chosen == [t1.id])
  #expect(draft.press(.down) == .stay && draft.focus == .list(1) && draft.press(.space) == .stay && draft.chosen == [t1.id, c1.id])
  // A window whose application has no identifier cannot be saved.
  #expect(draft.press(.down) == .stay && draft.focus == .list(2) && draft.press(.space) == .stay && draft.chosen.count == 2)
  #expect(draft.problem == Strings.presetNoIdentifier)
  draft.type(" 阅读 ")
  let decision = draft.press(.confirm)
  guard case .save(let saved) = decision else {
    Issue.record("expected the layout to be saved, got \(decision)")
    return
  }
  #expect(saved.name == "阅读" && saved.screen == screen.frame && saved.visible == screen.visible)
  #expect(saved.slots.map(\.application) == [text, chrome])
  #expect(saved.slots.map { $0.frame(in: screen.visible) } == [document, page])
  // With the windows wrong the keys stay on the list.
  draft.chosen = []
  #expect(draft.press(.confirm) == .stay && draft.focus == .list(2) && draft.problem == Strings.presetCountProblem(0, 2, 3))
  draft.chosen = [t1.id, c1.id]
  // Lines: the document, the page, one without an identifier, and two more with one.
  let another = candidate(7, 40, "Safari", bundle: "com.apple.Safari", page)
  let extra = candidate(8, 50, "备忘录", bundle: "com.apple.Notes", page)
  draft.candidates += [another, extra]
  #expect(draft.press(.up) == .stay && draft.focus == .list(1) && draft.press(.down) == .stay && draft.focus == .list(2))
  // A window whose application has no identifier cannot be saved; a third can; a fourth is one too many.
  #expect(draft.press(.space) == .stay && draft.chosen.count == 2 && draft.problem == Strings.presetNoIdentifier)
  #expect(draft.press(.down) == .stay && draft.focus == .list(3) && draft.press(.space) == .stay && draft.chosen.count == 3 && draft.problem == nil)
  #expect(draft.press(.down) == .stay && draft.focus == .list(4) && draft.press(.space) == .stay && draft.chosen.count == 3)
  #expect(draft.problem == Strings.presetMost(3))
  // Unmarking the first and marking it again puts it last: the order is the order of choosing.
  draft.focus = .list(0)
  #expect(draft.press(.space) == .stay && draft.chosen == [c1.id, another.id] && draft.press(.space) == .stay)
  #expect(draft.chosen == [c1.id, another.id, t1.id])
  // A name already used, or none, keeps it from being saved and takes the keys to the name.
  draft.focus = .list(0)
  draft.type("写作")
  #expect(draft.press(.confirm) == .stay && draft.problem == Strings.presetNameTaken && draft.focus == .name)
  draft.type("")
  #expect(draft.press(.confirm) == .stay && draft.problem == Strings.presetNameNeeded && draft.focus == .name)
  // Esc leaves without saving anything.
  #expect(draft.press(.cancel) == .cancel)
  // Without the current window among the candidates, nothing is chosen from the start.
  let none = PresetDraft(candidates: [c1], screen: screen, existing: [], current: document)
  #expect(none.chosen.isEmpty && none.trouble == Strings.presetCountProblem(0, 2, 3))
}

@Test func theKeysWalkTheDraftFromTheWindowsToTheNameAndBack() {
  var draft = PresetDraft(candidates: [t1, c1], screen: screen, existing: [], current: document)
  // Up from the first line is the name; down from the name, the first line.
  #expect(draft.press(.up) == .stay && draft.focus == .name)
  #expect(draft.press(.down) == .stay && draft.focus == .list(0))
  #expect(draft.press(.down) == .stay && draft.focus == .list(1))
  // Down from the last line is the name; up from it, the last line.
  #expect(draft.press(.down) == .stay && draft.focus == .name)
  #expect(draft.press(.up) == .stay && draft.focus == .list(1))
  // The arrow keys left and right walk the same way; a space on the name does nothing.
  #expect(draft.press(.left) == .stay && draft.focus == .list(0) && draft.press(.right) == .stay && draft.focus == .list(1))
  #expect(draft.press(.right) == .stay && draft.focus == .name && draft.press(.space) == .stay && draft.chosen == [t1.id])
  // With no window to list, the keys start on the name and stay there.
  var empty = PresetDraft(candidates: [], screen: screen, existing: [], current: document)
  #expect(empty.focus == .name && empty.press(.up) == .stay && empty.focus == .name && empty.press(.down) == .stay && empty.focus == .name)
}

@Test func aLayoutIsChosenItsPlacesSettledAndThenApplied() {
  let layouts = [preset("写作", [text, chrome]), preset("双页", [chrome, chrome, text])]
  // One window of each application and none given: both places are open as the layout opens,
  // each with its one window to be named, and Return moves nothing.
  var one = PresetPick(presets: layouts, candidates: [t1, c1])
  #expect(one.stage == .list && one.focused == 0)
  #expect(one.press(.confirm) == .stay && one.placing == 0 && !one.settled)
  #expect(one.resolution == [.ambiguous([t1.id]), .ambiguous([c1.id])])
  #expect(one.press(.confirm) == .stay && one.stage == .placing(0) && one.problem == Strings.presetUnsettled(2))
  // Down names the document for the first place; Down twice more come to the page under the
  // second, which names it; Return places the layout.
  #expect(one.press(.down) == .stay && one.row == .candidate(0, t1.id) && one.open == 1)
  #expect(one.press(.down) == .stay && one.press(.down) == .stay && one.row == .candidate(1, c1.id))
  #expect(one.settled && one.problem == nil)
  #expect(one.press(.confirm) == .apply(one.presets[0], [t1.id, c1.id]))
  // Esc goes back to the list, and there it leaves.
  #expect(one.press(.cancel) == .stay && one.stage == .list && one.focused == 0)
  #expect(one.press(.cancel) == .cancel)

  // Two windows of one application and one of another: every place is open until a window is
  // named for it.
  var pick = PresetPick(presets: layouts, candidates: [t1, c1, c2])
  #expect(pick.press(.down) == .stay && pick.focused == 1 && pick.press(.confirm) == .stay && pick.placing == 1)
  #expect(pick.resolution == [.ambiguous([c1.id, c2.id]), .ambiguous([c1.id, c2.id]), .ambiguous([t1.id])])
  #expect(pick.rows == [.slot(0), .candidate(0, c1.id), .candidate(0, c2.id), .slot(1), .candidate(1, c1.id), .candidate(1, c2.id), .slot(2), .candidate(2, t1.id)])
  #expect(!pick.settled && pick.open == 3)
  #expect(pick.press(.confirm) == .stay && pick.problem == Strings.presetUnsettled(3))
  // Down twice to the second window of the first place: it is named there. The one left is
  // not had for the second place without being named for it.
  #expect(pick.press(.down) == .stay && pick.row == .candidate(0, c1.id))
  #expect(pick.press(.down) == .stay && pick.row == .candidate(0, c2.id))
  #expect(pick.resolution == [.chosen(c2.id), .ambiguous([c1.id]), .ambiguous([t1.id])])
  let chosen = pick.presets[1]
  #expect(pick.press(.confirm) == .stay && pick.problem == Strings.presetUnsettled(2))
  // A click names the document for the third place; the second is open still.
  pick.arrive(at: .candidate(2, t1.id))
  #expect(pick.named == [0: c2.id, 2: t1.id] && pick.open == 1)
  #expect(pick.press(.confirm) == .stay && pick.problem == Strings.presetUnsettled(1))
  pick.arrive(at: .candidate(1, c1.id))
  #expect(pick.resolution == [.chosen(c2.id), .chosen(c1.id), .chosen(t1.id)] && pick.settled && pick.problem == nil)
  #expect(pick.press(.confirm) == .apply(chosen, [c2.id, c1.id, t1.id]))
  // Back, and in again: nothing is named yet. The keys walk the lines round both ends.
  #expect(pick.press(.cancel) == .stay && pick.stage == .list && pick.focused == 1)
  #expect(pick.press(.confirm) == .stay && pick.placing == 1 && pick.named.isEmpty && pick.row == .slot(0))
  // Coming up from the first place rounds to the document under the third, which is named
  // there and leaves its lines; round the other way, from the first place to the last.
  #expect(pick.press(.up) == .stay && pick.row == .candidate(2, t1.id))
  #expect(pick.press(.right) == .stay && pick.row == .slot(0))
  #expect(pick.press(.left) == .stay && pick.row == .slot(2))
  // The windows given before, as when the layout was saved or placed in this run of Flit: the
  // places are had as the layout opens, and Return places it at once.
  let given = [layouts[1].id: [0: c2.id, 1: c1.id, 2: t1.id]]
  var again = PresetPick(presets: layouts, candidates: [t1, c1, c2], memories: given)
  #expect(again.press(.down) == .stay && again.press(.confirm) == .stay && again.settled)
  #expect(again.resolution == [.taken(c2.id), .taken(c1.id), .taken(t1.id)])
  #expect(again.press(.confirm) == .apply(layouts[1], [c2.id, c1.id, t1.id]))
  // One of them gone: its place is open, and the other window of its application, had for its
  // own place, is not offered for it.
  var less = PresetPick(presets: layouts, candidates: [t1, c1], memories: given)
  #expect(less.press(.down) == .stay && less.press(.confirm) == .stay && !less.settled)
  #expect(less.resolution == [.missing([]), .taken(c1.id), .taken(t1.id)])
  #expect(less.press(.confirm) == .stay && less.stage == .placing(1) && less.problem == Strings.presetUnsettled(1))
}

@Test func aPlaceWithoutItsWindowTakesTheOneTheUserComesTo() {
  let both = preset("双页", [chrome, chrome])
  // No window of the application: another may be named in its place, by the keys or by a click.
  var pick = PresetPick(presets: [both], candidates: [t1])
  #expect(pick.press(.confirm) == .stay && pick.resolution == [.missing([t1.id]), .missing([t1.id])])
  #expect(pick.rows == [.slot(0), .candidate(0, t1.id), .slot(1), .candidate(1, t1.id)])
  #expect(pick.press(.confirm) == .stay && pick.problem == Strings.presetUnsettled(2))
  // Down to the document under the first place: it goes there, and stays in view under the keys.
  #expect(pick.press(.down) == .stay && pick.row == .candidate(0, t1.id))
  #expect(pick.resolution == [.chosen(t1.id), .missing([t1.id])])
  #expect(pick.rows == [.slot(0), .candidate(0, t1.id), .slot(1), .candidate(1, t1.id)])
  // On to the second place and its line: the document changes places rather than being used twice.
  #expect(pick.press(.down) == .stay && pick.row == .slot(1))
  #expect(pick.rows == [.slot(0), .slot(1), .candidate(1, t1.id)])
  #expect(pick.press(.down) == .stay && pick.row == .candidate(1, t1.id))
  #expect(pick.resolution == [.missing([t1.id]), .chosen(t1.id)])
  // Up and away: the list closes up behind, and the first place is open again.
  #expect(pick.press(.up) == .stay && pick.row == .slot(1) && pick.rows == [.slot(0), .candidate(0, t1.id), .slot(1)])
  #expect(pick.press(.confirm) == .stay && pick.problem == Strings.presetUnsettled(1))
  // A line that is not there does nothing.
  pick.arrive(at: .candidate(1, t1.id))
  #expect(pick.row == .slot(1) && pick.resolution == [.missing([t1.id]), .chosen(t1.id)])
  // From a click, the second place takes it first.
  var other = PresetPick(presets: [both], candidates: [t1])
  other.open(0)
  other.arrive(at: .candidate(1, t1.id))
  #expect(other.resolution == [.missing([t1.id]), .chosen(t1.id)] && other.named == [1: t1.id])
  // One window for two places of its application, given for the first before: the first is
  // had, the second stays open, and Return keeps the page where it is rather than moving
  // anything.
  var alone = PresetPick(presets: [both], candidates: [c1], memories: [both.id: [0: c1.id]])
  #expect(alone.press(.confirm) == .stay && alone.resolution == [.taken(c1.id), .missing([])])
  #expect(!alone.settled && alone.open == 1 && alone.rows == [.slot(0), .slot(1)])
  #expect(alone.press(.confirm) == .stay && alone.stage == .placing(0) && alone.problem == Strings.presetUnsettled(1))
  // The same window not given for any place: it is offered to both and had for neither.
  var unnamed = PresetPick(presets: [both], candidates: [c1])
  #expect(unnamed.press(.confirm) == .stay && unnamed.resolution == [.ambiguous([c1.id]), .ambiguous([c1.id])])
  #expect(unnamed.rows == [.slot(0), .candidate(0, c1.id), .slot(1), .candidate(1, c1.id)] && !unnamed.settled)
  #expect(unnamed.press(.confirm) == .stay && unnamed.stage == .placing(0))
  // With no window at all on the screen nothing can be applied, and the keys have nowhere to go.
  var bare = PresetPick(presets: [preset("写作", [chrome])], candidates: [])
  #expect(bare.press(.confirm) == .stay && !bare.settled && bare.rows == [.slot(0)])
  #expect(bare.press(.up) == .stay && bare.press(.down) == .stay && bare.press(.confirm) == .stay && bare.stage == .placing(0))
}

@Test func aLayoutIsDeletedOnlyOnceAskedAndEscapeGoesBackOneLevel() {
  let first = preset("写作", [text, chrome]), second = preset("双页", [chrome, chrome])
  var pick = PresetPick(presets: [first, second], candidates: [])
  #expect(pick.press(.delete) == .stay && pick.stage == .deleting(0) && pick.presets.count == 2)
  // Any key but Return leaves it as it was; Esc there, as anywhere in the list, leaves.
  #expect(pick.press(.down) == .stay && pick.stage == .list && pick.presets.count == 2 && pick.focused == 0)
  #expect(pick.press(.cancel) == .cancel)
  #expect(pick.stage == .list && pick.press(.up) == .stay && pick.focused == 1)
  #expect(pick.press(.delete) == .stay && pick.stage == .deleting(1))
  #expect(pick.press(.confirm) == .deleted(second) && pick.presets == [first] && pick.stage == .list && pick.focused == 0)
  // Asked for from a click, the same; with the last one gone the list is empty and nothing opens.
  pick.askToDelete(0)
  #expect(pick.stage == .deleting(0) && pick.press(.confirm) == .deleted(first) && pick.presets.isEmpty)
  #expect(pick.stage == .list && pick.press(.delete) == .stay && pick.stage == .list && pick.press(.confirm) == .stay)
  // In the list the arrow keys go round; from a click too, a layout opens.
  var two = PresetPick(presets: [first, second], candidates: [])
  #expect(two.press(.up) == .stay && two.focused == 1 && two.press(.down) == .stay && two.focused == 0)
  two.open(1)
  #expect(two.placing == 1 && two.focused == 1)
  #expect(two.press(.space) == .stay && two.press(.delete) == .stay && two.stage == .placing(1))
}

@Test func aWindowReadAPointOverTheEdgeOfItsScreenIsSavedAndReadAgain() {
  // A window is read in whole points and the usable area in fractions: one that fills the
  // area is a point over its top and a point taller than it. What is saved is read again.
  let visible = CGRect(x: 0, y: 30, width: 1920, height: 988.5)
  let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: visible)
  let over = LayoutSlot(
    application: "com.apple.TextEdit", frame: CGRect(x: -1, y: 30, width: 960, height: 989.5), in: visible)
  // A point past the left edge is that: a thousandth and a half, and still a place on the screen.
  #expect(over.x < 0 && over.x > -0.001 && over.y == 0 && over.width < 1 && over.height == 1)
  let preset = LayoutPreset(
    name: "满", screen: screen, slots: [
      over, LayoutSlot(application: "com.apple.Safari", frame: CGRect(x: 960, y: 30, width: 960, height: 989.5), in: visible),
    ])
  let data = try! JSONEncoder().encode([preset])
  #expect(try! JSONDecoder().decode([LayoutPreset].self, from: data) == [preset])
  // A share kept a little past an edge, as one written without being kept within it would
  // be, is read all the same and kept within the place.
  let text = String(decoding: data, as: UTF8.self)
  guard let range = text.range(of: #""height":1"#) else {
    Issue.record("no height of one in what was written: \(text)")
    return
  }
  let past = text.replacingCharacters(in: range, with: #""height":1.004"#)
  let read = try? JSONDecoder().decode([LayoutPreset].self, from: Data(past.utf8))
  #expect(read == [preset])
  // A place that is no place at all is still refused.
  let unfit = text.replacingCharacters(in: range, with: #""height":1.5"#)
  #expect((try? JSONDecoder().decode([LayoutPreset].self, from: Data(unfit.utf8))) == nil)
}
