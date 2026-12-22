import AppKit
import Carbon.HIToolbox
import os
import Testing

@testable import Flit

private struct Fixture: Error {}

// A reader that answers from a script, on the executor the real one uses.
@AXWorker final class ScriptedReader: SelectionReadingSource {
  private var script: [SelectionReading] = []
  private var reads = 0
  // A first reading that takes its time, as a busy host's does.
  private var slow = false
  private var warmed: [pid_t] = []
  // Reachable from the test while a reading keeps this actor busy.
  private let watches = OSAllocatedUnfairLock<
    (listeners: [UInt: @Sendable () -> Void], presses: [pid_t], watched: Set<UInt>)
  >(initialState: ([:], [], []))
  private var nextWatch: UInt = 0

  func read(pid: pid_t, limit: Int) -> SelectionReading {
    reads += 1
    if slow { slow = false; Thread.sleep(forTimeInterval: 0.08) }
    return script.isEmpty ? SelectionReading(.empty) : script.removeFirst()
  }

  func hesitate() { slow = true }

  func warm(pid: pid_t) -> Bool {
    warmed.append(pid)
    return true
  }

  func forget(pid: pid_t) {}

  func watch(pid: pid_t, change: @escaping @Sendable () -> Void) -> UInt? {
    nextWatch += 1
    let id = nextWatch
    watches.withLock { $0.listeners[id] = change; $0.watched.insert(id) }
    return id
  }

  func press(pid: pid_t, change: @escaping @Sendable () -> Void) -> UInt? {
    nextWatch += 1
    let id = nextWatch
    watches.withLock { $0.presses.append(pid); $0.listeners[id] = change }
    return id
  }

  func unwatch(_ id: UInt) { watches.withLock { $0.listeners[id] = nil; $0.watched.remove(id) } }

  /// Whether a watch of the source is in place yet.
  nonisolated var watching: Bool { watches.withLock { !$0.watched.isEmpty } }

  // What the wait after a request ends with; the real reader asks `valid` before
  // every reading and returns nil as soon as it is refused.
  private var settling: [SelectionReading?] = []
  private var settles = 0

  func pushSettle(_ reading: SelectionReading?) { settling.append(reading) }

  func settle(
    pid: pid_t, limit: Int, point: CGPoint, reach: CGFloat, offsets: [Int],
    valid: @Sendable () async -> Bool
  ) async -> SelectionReading? {
    settles += 1
    guard await valid() else { return nil }
    try? await Task.sleep(for: .milliseconds(20))
    guard await valid() else { return nil }
    return settling.isEmpty ? nil : settling.removeFirst()
  }

  var settleCount: Int { get async { settles } }

  // Test-side access, one hop away.
  func push(_ readings: [SelectionReading]) { script.append(contentsOf: readings) }
  var count: Int { get async { reads } }
  var warmCount: [pid_t] { get async { warmed } }
  nonisolated var pressCount: [pid_t] { watches.withLock { $0.presses } }
  /// Whether a press observer is in place yet.
  nonisolated var observed: Bool { watches.withLock { !$0.presses.isEmpty } }
  // The source application changed its focus or selection: every watch hears it.
  nonisolated func change() { for listener in watches.withLock({ $0.listeners.values }) { listener() } }
}

private let editor = (pid: pid_t(4242), "com.apple.TextEdit")

// A bar for the scripted reader, switched on and free to show.
@MainActor private func bar(
  _ source: ScriptedReader, enabled: Bool = true, excluded: [String] = []
) -> SelectionBarController {
  let controller = SelectionBarController(source: source)
  controller.candidate = { editor }
  controller.blocked = { false }
  controller.keyCount = { 0 }
  var preferences = SelectionBarPreferences()
  preferences.enabled = enabled
  preferences.drag = true
  preferences.doubleClick = true
  preferences.excludedApps = excluded
  controller.configure(preferences, keys: hotkeys().0)
  return controller
}

@MainActor private func hotkeys() -> (Hotkeys, () -> Set<String>) {
  var registered: Set<String> = []
  let keys = Hotkeys(preferences: Preferences()) { id, shortcut in
    if shortcut != nil { registered.insert(id) } else { registered.remove(id) }
    return true
  }
  return (keys, { registered })
}

@MainActor private func click(_ count: Int, type: NSEvent.EventType = .leftMouseDown) throws -> NSEvent {
  try #require(NSEvent.mouseEvent(
    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
    eventNumber: 1, clickCount: count, pressure: 1))
}

// A mouse event of another application at a point of the main screen.
@MainActor private func mouse(
  _ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1
) throws -> NSEvent {
  if type == .scrollWheel {
    // A scroll event comes from the window server's own event type.
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -2, wheel2: 0, wheel3: 0)
    else { throw Fixture() }
    event.location = point
    return try #require(NSEvent(cgEvent: event))
  }
  return try #require(NSEvent.mouseEvent(
    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
    eventNumber: 1, clickCount: clicks, pressure: 1))
}

// A gesture of another application as the monitor delivers it: the first press
// that reads the baseline, then a drag or a second click.
@MainActor private func gesture(_ release: SelectionGesture.Release, at point: CGPoint, on controller: SelectionBarController) throws {
  if release == .drag {
    try drag(from: point, to: CGPoint(x: point.x + 40, y: point.y), on: controller)
  } else {
    controller.handle(try mouse(.leftMouseDown, point))
    controller.handle(try mouse(.leftMouseUp, point))
    controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  }
}

// A drag of another application from one point to another, ending in a release.
@MainActor private func drag(from: CGPoint, to: CGPoint, on controller: SelectionBarController) throws {
  controller.handle(try mouse(.leftMouseDown, from))
  controller.handle(try mouse(.leftMouseDragged, CGPoint(x: from.x + 5, y: from.y + 5)))
  controller.handle(try mouse(.leftMouseDragged, to))
  controller.handle(try mouse(.leftMouseUp, to))
}

// Waits for the reading the controller started. Tests run in parallel and the
// main actor is shared, so a fixed pause would end before the reading did.
@MainActor private func settled(_ controller: SelectionBarController) async {
  await controller.work?.value
  for _ in 0..<20 { await Task.yield() }
}

/// Waits until the press observer of the latest press is in place.
@MainActor private func observed(_ source: ScriptedReader, after count: Int) async {
  while source.pressCount.count <= count { await Task.yield() }
}

// Gives a change that arrives on its own task a bounded time to land.
@MainActor private func until(_ condition: @MainActor () -> Bool) async {
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: .seconds(3))
  while !condition(), clock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
}

private func isolated() throws -> (domain: String, defaults: UserDefaults, prefs: Preferences) {
  let domain = "Flit.Test." + UUID().uuidString
  guard let defaults = UserDefaults(suiteName: domain) else { throw Fixture() }
  return (domain, defaults, Preferences(defaults))
}

@Test @MainActor func selectionActionsConvertTextLocally() {
  typealias A = SelectionAction
  #expect(A.uppercase.run("hello World") == "HELLO WORLD" && !A.uppercase.applies(to: "123"))
  #expect(A.lowercase.run("Hello") == "hello")
  #expect(A.camel.run("hello world") == "helloWorld" && A.camel.run("URL session loader") == "urlSessionLoader")
  #expect(A.snake.run("Hello World") == "hello_world" && A.kebab.run("hello_world") == "hello-world")
  #expect(A.camel.run("hello, world!") == nil && A.camel.run("中文 text") == nil)
  #expect(A.mergeLines.run("first line\nsecond line") == "first line second line")
  #expect(A.mergeLines.run("第一行\n第二行") == "第一行第二行")
  #expect(A.mergeLines.run("single") == nil)
  #expect(A.cleanWhitespace.run("a  \t b \n\n\n\nc \n") == "a b\n\nc")
  #expect(A.cleanWhitespace.run("already clean") == nil)
  #expect(A.jsonPretty.run(#"{"a":[1,2]}"#) == "{\n  \"a\" : [\n    1,\n    2\n  ]\n}")
  #expect(A.jsonCompact.run("{\n  \"a\" : 1\n}") == #"{"a":1}"#)
  #expect(A.jsonPretty.run("{broken") == nil && A.jsonPretty.run("12") == nil)
  #expect(A.base64Decode.run("aGVsbG8gd29ybGQ=") == "hello world")
  #expect(A.base64Encode.run("hello world") == "aGVsbG8gd29ybGQ=")
  #expect(A.base64Decode.run("test") == nil)
  #expect(A.urlDecode.run("%E4%B8%AD%E6%96%87+a") == "中文 a" && A.urlDecode.run("plain") == nil)
  #expect(A.urlEncode.run("中文 a") == "%E4%B8%AD%E6%96%87+a")
  #expect(A.halfWidth.run("ＡＢＣ１２３！") == "ABC123!" && A.halfWidth.run("plain") == nil)
  #expect(A.fullWidth.run("ABC123!") == "ＡＢＣ１２３！")
  // Encoders and width changes wait in More; nothing else ranks that low.
  #expect([A.base64Encode, A.urlEncode, A.halfWidth, A.fullWidth].allSatisfy { $0.rank == A.overflowRank })
}

@Test @MainActor func selectionResultsFollowTheLauncherEngines() {
  let math = SelectionResults.evaluate("12*34")
  #expect(math.map(\.text) == ["408"] && math.first?.label == Strings.calculation)
  #expect(SelectionResults.evaluate("3 km").first?.text == "3000 m")
  #expect(SelectionResults.evaluate("#1A2B3C").first?.color == InstantColor(red: 26, green: 43, blue: 60))
  #expect(SelectionResults.evaluate("2024-03-01").isEmpty == false)
  #expect(SelectionResults.evaluate("hello world").isEmpty)
  #expect(SelectionResults.evaluate(String(repeating: "a", count: 257)).isEmpty)
}

@Test @MainActor func selectionBarKeepsCopyAndAtMostTwoSlots() {
  let phrase = SelectionBarModel.make(text: "hello world")
  #expect(phrase.slots == [.action(.camel), .action(.kebab)])
  #expect(phrase.menu.contains(.action(.snake)) && phrase.menu.contains(.action(.uppercase)))
  #expect(phrase.output(.action(.camel), text: "hello world") == "helloWorld")

  let sum = SelectionBarModel.make(text: "12*34")
  #expect(sum.slots == [.value(SelectionValue(label: Strings.calculation, text: "408", symbol: "equal", color: nil))])
  #expect(sum.menu == [.action(.base64Encode), .action(.fullWidth), .action(.urlEncode)])

  #expect(SelectionBarModel.make(text: #"{"a":1}"#).slots.first == .action(.jsonPretty))

  var open = SelectionBarModel.make(text: "hello world")
  open.more = true
  let expanded = SelectionBarLayout.size(.bar(open))
  #expect(expanded.height == SelectionBarLayout.height + CGFloat(open.menu.count + 1) * SelectionBarLayout.row + 8)
  #expect(SelectionBarLayout.size(.bar(SelectionBarModel.make(text: "hello world"))).height == SelectionBarLayout.height)
  #expect(SelectionBarLayout.size(.input("", open)) == CGSize(width: SelectionBarLayout.inputWidth, height: SelectionBarLayout.inputHeight))

  let plain = SelectionBarModel.make(text: "Hello")
  #expect(plain.slots == [.action(.camel), .action(.kebab)] && plain.menu.contains(.action(.lowercase)))
  #expect(plain.slots.count <= 2)
}

@Test @MainActor func selectionGestureReleasesOnlySelections() {
  var gesture = SelectionGesture()
  gesture.down(at: .zero, clicks: 1)
  #expect(gesture.active && gesture.up(at: .zero) == nil && !gesture.active)
  gesture.down(at: .zero, clicks: 1)
  gesture.drag(to: CGPoint(x: 2, y: 2))
  #expect(gesture.up(at: CGPoint(x: 2, y: 2)) == nil)
  gesture.down(at: .zero, clicks: 1)
  gesture.drag(to: CGPoint(x: 3, y: 0))
  #expect(gesture.up(at: CGPoint(x: 30, y: 4)) == .drag)
  gesture.down(at: .zero, clicks: 2)
  #expect(gesture.up(at: .zero) == .double)
  gesture.down(at: .zero, clicks: 3)
  #expect(gesture.up(at: .zero) == .triple)
  gesture.down(at: .zero, clicks: 1)
  gesture.down(at: CGPoint(x: 9, y: 9), clicks: 1)
  #expect(gesture.up(at: .zero) == nil)
}

@Test @MainActor func selectionPreferencesStartOffAndRefusePasswordManagers() throws {
  let preferences = SelectionBarPreferences()
  #expect(!preferences.enabled && !preferences.drag && !preferences.doubleClick && !preferences.listensToMouse)
  #expect(preferences.excludes("com.apple.Passwords") && preferences.excludes("COM.BITWARDEN.DESKTOP"))
  #expect(!preferences.excludes("com.apple.TextEdit"))
  var custom = preferences
  custom.drag = true
  custom.excludedApps = ["com.example.Editor"]
  #expect(!custom.listensToMouse && custom.excludes("com.example.editor"))
  custom.enabled = true
  #expect(custom.listensToMouse)
  let data = try JSONEncoder().encode(custom)
  #expect(try JSONDecoder().decode(SelectionBarPreferences.self, from: data) == custom)
  // Fields of the retired toolbar are not settings of this one; missing ones decode to off.
  let legacy = try JSONSerialization.data(withJSONObject: ["mouseSelection": true, "compatibilityMode": true])
  let decoded = try JSONDecoder().decode(SelectionBarPreferences.self, from: legacy)
  #expect(!decoded.enabled && !decoded.drag && !decoded.doubleClick && decoded.excludedApps.isEmpty)
}

// The hotkey exists only while the feature is on, and a default combination is
// offered once, only when nothing else in use has it.
@Test @MainActor func selectionHotkeyFollowsTheFeatureSwitch() throws {
  let (domain, defaults, prefs) = try isolated()
  defer { defaults.removePersistentDomain(forName: domain) }
  let launcher: [String: Shortcut] = ["launcher": .launcher]
  try prefs.write(launcher, key: "shortcuts")
  var registered: [String: Shortcut] = [:]
  let keys = Hotkeys(preferences: prefs) { id, shortcut in
    if let shortcut { registered[id] = shortcut } else { registered.removeValue(forKey: id) }
    return true
  }
  let controller = SelectionBarController(source: ScriptedReader())
  controller.candidate = { editor }
  controller.blocked = { false }
  keys.start()
  let before = registered
  controller.configure(SelectionBarController.saved(from: defaults), keys: keys)
  #expect(registered == before && keys.values["selection.bar"] == nil)

  var on = SelectionBarPreferences()
  on.enabled = true
  controller.configure(on, keys: keys)
  #expect(registered["selection.bar"] == .selectionBar && keys.values["selection.bar"] == .selectionBar)
  #expect(keys.unavailable.isEmpty && keys.message(for: "selection.bar") == nil)

  on.enabled = false
  controller.configure(on, keys: keys)
  #expect(registered["selection.bar"] == nil && registered == before)
  // The saved binding stays for the next time the feature is switched on.
  #expect(keys.values["selection.bar"] == .selectionBar)

  // Another command already has the combination: nothing is taken from it.
  let (other, otherDefaults, otherPrefs) = try isolated()
  defer { otherDefaults.removePersistentDomain(forName: other) }
  var taken: [String: Shortcut] = [:]
  let bindings: [String: Shortcut] = ["launcher": .launcher, "capture": .selectionBar]
  try otherPrefs.write(bindings, key: "shortcuts")
  let occupied = Hotkeys(preferences: otherPrefs) { id, shortcut in
    if let shortcut { taken[id] = shortcut } else { taken.removeValue(forKey: id) }
    return true
  }
  occupied.start()
  controller.configure(on, keys: occupied)
  on.enabled = true
  controller.configure(on, keys: occupied)
  #expect(occupied.values["selection.bar"] == nil && occupied.message(for: "capture") == nil)
  #expect(taken["capture"] == .selectionBar && taken["selection.bar"] == nil)
}

// What 0.5.15 left behind does not switch the bar on, register anything or move.
@Test @MainActor func legacySelectionSettingsDoNotReachTheBar() throws {
  let (domain, defaults, prefs) = try isolated()
  defer { defaults.removePersistentDomain(forName: domain) }
  let launcher: [String: Shortcut] = ["launcher": .launcher]
  try prefs.write(launcher, key: "shortcuts")
  var registered: Set<String> = []
  let keys = Hotkeys(preferences: prefs) { id, shortcut in
    if let shortcut { registered.insert(id) } else { registered.remove(id) }
    return true
  }
  // An older version stored its toolbar and its switch next to everything else.
  defaults.set(
    try JSONSerialization.data(withJSONObject: ["enabled": true, "mouseSelection": true]),
    forKey: "selectionPreferences")
  var shortcuts = try JSONDecoder().decode([String: Shortcut].self, from: defaults.data(forKey: "shortcuts")!)
  shortcuts["selection.toolbar"] = .selectionBar
  defaults.set(try JSONEncoder().encode(shortcuts), forKey: "shortcuts")
  let stored = defaults.persistentDomain(forName: domain) ?? [:]

  keys.start()
  let controller = SelectionBarController(source: ScriptedReader())
  controller.candidate = { editor }
  controller.blocked = { false }
  controller.keyCount = { 0 }
  let loaded = SelectionBarController.saved(from: defaults)
  #expect(!loaded.enabled && !loaded.drag)
  controller.configure(loaded, keys: keys)
  #expect(registered == ["launcher", "history"])
  controller.wake(.hotkey)
  #expect(!controller.isActive && !controller.visible)
  // The suite's own keys only: the global domain shares the search list and
  // changes with other processes.
  #expect(NSDictionary(dictionary: defaults.persistentDomain(forName: domain) ?? [:]).isEqual(to: stored))
}

// Without a range, the hotkey says why: no permission, nothing selected, or an
// application that exposes nothing. A refused read stays silent.
@Test @MainActor func selectionHotkeyExplainsWhatItCouldNotRead() async throws {
  for (state, hint) in [
    (SelectionReading.State.noPermission, SelectionHint.permission),
    (.empty, .nothing), (.unsupported, .unsupported),
  ] {
    let source = ScriptedReader()
    await source.push([SelectionReading(state)])
    let controller = bar(source)
    controller.wake(.hotkey)
    await settled(controller)
    #expect(controller.content == .hint(hint))
    controller.dismiss()
    #expect(!controller.isActive)
  }
  for silent in [SelectionReading.State.refused, .gone] {
    let source = ScriptedReader()
    await source.push([SelectionReading(silent)])
    let controller = bar(source)
    controller.wake(.hotkey)
    await settled(controller)
    #expect(controller.content == nil && !controller.visible)
  }
}

@Test(arguments: [SelectionGesture.Release.double, .triple]) @MainActor
func selectionGestureShowsASettledSelection(_ release: SelectionGesture.Release) async throws {
  let source = ScriptedReader()
  // The point lies inside the word, which Accessibility reports in top-left
  // coordinates of the main screen.
  let point = CGPoint(x: 400, y: 870)
  let control = CGRect(x: 380, y: 200, width: 120, height: 20)
  await source.push([
    SelectionReading(.empty, anchor: control),
    SelectionReading(.selection("settled"), bounds: CGRect(x: 390, y: 202, width: 60, height: 16), anchor: control),
  ])
  let controller = bar(source)
  controller.wake(.gesture(release, point))
  await settled(controller)
  #expect(controller.content == .bar(SelectionBarModel.make(text: "settled")) && controller.text == "settled")
  #expect(controller.visible == SelectionBarController.displays)
  // The bar stays whole inside the main screen, centered above the selection.
  let visible = (NSScreen.screens.first ?? NSScreen.main)!.frame
  let frame = controller.panel.frame
  #expect(visible.contains(frame) && frame.height == SelectionBarLayout.height)
  #expect(abs(frame.midX - 420) <= 40)
  controller.dismiss()
  #expect(!controller.isActive && controller.content == nil)
}

// A Chromium page reports its selection without geometry. The gesture counts
// only when the selection differs from the one the first press found; the bar
// then sits right above the pointer.
@Test(arguments: [SelectionGesture.Release.drag, .double]) @MainActor
func selectionGestureWithoutGeometryNeedsAChangedSelection(_ release: SelectionGesture.Release) async throws {
  let source = ScriptedReader()
  let point = CGPoint(x: 500, y: 400)
  let area = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let old = SelectionReading(.selection("page text"), anchor: area, location: 4, length: 9)
  let fresh = SelectionReading(.selection("other text"), anchor: area, location: 20, length: 10)
  // The selection is the one that was already there: nothing appears.
  await source.push([old, old, old, old, old, old, old, old, old])
  let controller = bar(source)
  if release == .drag {
    try drag(from: point, to: CGPoint(x: point.x + 40, y: point.y), on: controller)
  } else {
    controller.handle(try mouse(.leftMouseDown, point, clicks: 1))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 1))
    controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  }
  await settled(controller)
  #expect(controller.content == nil)
  // The same text at another place is a new selection as well.
  let moved = SelectionReading(.selection("page text"), anchor: area, location: 30, length: 9)
  await source.push([old, moved])
  if release == .drag {
    try drag(from: point, to: CGPoint(x: point.x + 40, y: point.y), on: controller)
  } else {
    controller.handle(try mouse(.leftMouseDown, point, clicks: 1))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 1))
    controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  }
  await settled(controller)
  #expect(controller.content == .bar(SelectionBarModel.make(text: "page text")))
  controller.dismiss()
  // A selection other than the first press found appears by the pointer.
  await source.push([old, fresh])
  if release == .drag {
    try drag(from: point, to: CGPoint(x: point.x + 40, y: point.y), on: controller)
  } else {
    controller.handle(try mouse(.leftMouseDown, point, clicks: 1))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 1))
    controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  }
  await settled(controller)
  #expect(controller.content == .bar(SelectionBarModel.make(text: "other text")))
  let frame = controller.panel.frame
  // Just above and to the right of where the pointer released.
  #expect(frame.minX == (release == .drag ? point.x + 40 : point.x) + 12)
  controller.dismiss()
}

// The reading taken at the first press may come back after the gesture has made
// its selection and then reads as the selection from before. What the source
// reports during the gesture is the proof then; without it nothing is shown.
@Test(arguments: [SelectionGesture.Release.drag, .double]) @MainActor
func selectionGestureWithoutGeometryAcceptsAReportedChange(_ release: SelectionGesture.Release) async throws {
  let point = CGPoint(x: 500, y: 400)
  let area = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let same = SelectionReading(.selection("page text"), anchor: area, location: 4, length: 9)
  for reported in [true, false] {
    let source = ScriptedReader()
    await source.push(Array(repeating: same, count: 12))
    let controller = bar(source)
    let presses = source.pressCount.count
    controller.handle(try mouse(.leftMouseDown, point))
    await observed(source, after: presses)
    if reported { source.change() }
    if release == .drag {
      // The drag continues from the press above.
      controller.handle(try mouse(.leftMouseDragged, CGPoint(x: point.x + 5, y: point.y)))
      controller.handle(try mouse(.leftMouseDragged, CGPoint(x: point.x + 40, y: point.y)))
      controller.handle(try mouse(.leftMouseUp, CGPoint(x: point.x + 40, y: point.y)))
    } else {
      controller.handle(try mouse(.leftMouseUp, point))
      controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
      controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
    }
    await settled(controller)
    #expect(controller.text == (reported ? "page text" : nil))
    #expect(source.pressCount == [editor.0])
    controller.dismiss()
  }
}

// Without a reading from the first press, a selection without geometry is not
// shown: it could be the one that was already there.
@Test @MainActor func selectionWithoutGeometryAndWithoutBaselineStaysHidden() async throws {
  let source = ScriptedReader()
  await source.push([SelectionReading(.selection("page text"))])
  let controller = bar(source)
  controller.wake(.gesture(.drag, CGPoint(x: 500, y: 400)))
  await settled(controller)
  #expect(controller.content == nil)
}

// A click that selects a word must land inside it; a drag must end inside its selection.
@Test @MainActor func selectionClicksAndDragsMustLandInTheSelection() async throws {
  let source = ScriptedReader()
  let control = CGRect(x: 380, y: 200, width: 120, height: 20)
  await source.push([
    SelectionReading(.selection("settled"), bounds: CGRect(x: 390, y: 202, width: 60, height: 16), anchor: control),
    SelectionReading(.selection("settled"), bounds: CGRect(x: 390, y: 202, width: 60, height: 16), anchor: control),
  ])
  let controller = bar(source)
  // In top-left coordinates the word spans y 202–218, that is 862–878 from below.
  controller.wake(.gesture(.double, CGPoint(x: 400, y: 820)))
  await settled(controller)
  #expect(controller.content == nil)
  controller.dismiss()
  await source.push([SelectionReading(.selection("settled"), bounds: CGRect(x: 390, y: 202, width: 60, height: 16), anchor: control)])
  controller.wake(.gesture(.double, CGPoint(x: 400, y: 870)))
  await settled(controller)
  #expect(controller.text == "settled")
  controller.dismiss()
}

// The first selection in a cold Chromium host: the request is followed by one
// bounded wait, and the bar appears over the selection the gesture made.
@Test(arguments: [SelectionGesture.Release.drag, .double]) @MainActor
func selectionColdGestureSettlesWithoutARepeat(_ release: SelectionGesture.Release) async throws {
  let source = ScriptedReader()
  let point = CGPoint(x: 500, y: 400)
  let control = CGRect(x: 0, y: 0, width: 1900, height: 900)
  // Accessibility coordinates: the release point is 680 from the top.
  await source.push([SelectionReading(.pending, anchor: control), SelectionReading(.pending, anchor: control)])
  await source.pushSettle(
    SelectionReading(.selection("FlitProbe alpha"), bounds: CGRect(x: 450, y: 665, width: 110, height: 20), anchor: control))
  let controller = bar(source)
  try gesture(release, at: point, on: controller)
  await settled(controller)
  #expect(controller.content == .bar(SelectionBarModel.make(text: "FlitProbe alpha")))
  #expect(controller.text == "FlitProbe alpha")
  // Above the selection, centered on it: the selection's top edge is 415 from below.
  #expect(abs(controller.panel.frame.midX - 505) <= 40 && abs(controller.panel.frame.minY - 423) < 1)
  let warmed = await source.warmCount, settles = await source.settleCount
  // Asked once while the gesture went on and once at its release.
  #expect(warmed == [editor.0, editor.0] && settles == 1)
  controller.dismiss()
}

// The request goes out while a drag or a second click is under way, so the wait
// after the release is shorter. A plain click in the same host asks for nothing.
@Test(arguments: [SelectionGesture.Release.drag, .double]) @MainActor
func selectionColdHostIsAskedDuringTheGesture(_ release: SelectionGesture.Release) async throws {
  let point = CGPoint(x: 500, y: 400)
  let control = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let source = ScriptedReader()
  await source.push([
    SelectionReading(.pending, anchor: control), SelectionReading(.pending, anchor: control),
    SelectionReading(.pending, anchor: control),
  ])
  let controller = bar(source)
  // A plain click: the first press reads, nothing is asked.
  controller.handle(try mouse(.leftMouseDown, point))
  controller.handle(try mouse(.leftMouseUp, point))
  await settled(controller)
  var warmed = await source.warmCount
  #expect(warmed.isEmpty && controller.content == nil)
  // The gesture asks once while it goes on and once more at its release.
  if release == .drag {
    try drag(from: point, to: CGPoint(x: point.x + 40, y: point.y), on: controller)
  } else {
    controller.handle(try mouse(.leftMouseDown, point, clicks: 1))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 1))
    controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  }
  await settled(controller)
  warmed = await source.warmCount
  #expect(warmed == [editor.0, editor.0] && controller.content == nil)
  controller.dismiss()
}

// Nothing appears after a request without proof: no geometry, a selection away
// from the gesture, a host that never answers, or the user moving on.
@Test @MainActor func selectionColdGestureShowsNothingUnproven() async throws {
  let point = CGPoint(x: 500, y: 400)
  let control = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let cases: [SelectionReading?] = [
    nil,
    SelectionReading(.selection("nowhere"), anchor: control),
    SelectionReading(.selection("elsewhere"), bounds: CGRect(x: 40, y: 40, width: 80, height: 20), anchor: control),
    SelectionReading(.empty, anchor: control),
  ]
  for reading in cases {
    let source = ScriptedReader()
    await source.push([SelectionReading(.pending, anchor: control), SelectionReading(.pending, anchor: control)])
    await source.pushSettle(reading)
    let controller = bar(source)
    try gesture(.drag, at: point, on: controller)
    await settled(controller)
    #expect(controller.content == nil)
    controller.dismiss()
  }
}

// A key, a scroll, another press, a switch-off or a new front application while
// the cold host is still publishing ends the wait; the bar never follows.
@Test @MainActor func selectionColdWaitCancelsOnNewInput() async throws {
  let point = CGPoint(x: 500, y: 400)
  let control = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let proof = SelectionReading(
    .selection("FlitProbe alpha"), bounds: CGRect(x: 450, y: 665, width: 110, height: 20), anchor: control)
  for cancel in 0..<4 {
    let source = ScriptedReader()
    await source.push([SelectionReading(.pending, anchor: control), SelectionReading(.pending, anchor: control)])
    await source.pushSettle(proof)
    let controller = bar(source)
    try gesture(.drag, at: point, on: controller)
    // The scripted wait asks twice; the input lands once it has begun. Late
    // input ends the bar the same way.
    Task { @MainActor in
      while await source.settleCount == 0 { await Task.yield() }
      switch cancel {
      case 0: controller.handle(try! mouse(.scrollWheel, point))
      case 1: controller.handle(try! mouse(.rightMouseDown, point))
      case 2: controller.handle(try! mouse(.leftMouseDown, point))
      default:
        var off = SelectionBarPreferences()
        off.drag = true
        off.doubleClick = true
        controller.configure(off, keys: hotkeys().0)
      }
    }
    await settled(controller)
    #expect(controller.content == nil && !controller.isActive)
    controller.dismiss()
  }
}

// The open list and the temporary input keep the row under the pointer.
@Test @MainActor func selectionListKeepsTheRowInPlace() {
  let visible = CGRect(x: 0, y: 0, width: 1920, height: 990)
  let anchor = CGRect(x: 300, y: 300, width: 200, height: 20)
  let bar = SelectionBarLayout.frame(
    size: CGSize(width: 300, height: 36), anchor: anchor, bounds: nil, visible: visible, keep: nil)
  let list = SelectionBarLayout.frame(
    size: CGSize(width: 300, height: 200), anchor: anchor, bounds: nil, visible: visible,
    keep: bar.origin)
  #expect(list.origin == bar.origin && list.maxY > bar.maxY)
}

// A selection the host reports without proving it whole is not offered: the
// hotkey says so and offers the paste path, a drag shows nothing, and only a
// double-click, which selects a word of the host's own choosing, counts.
@Test @MainActor func selectionNotProvenWholeIsNotOffered() async throws {
  let point = CGPoint(x: 500, y: 400)
  let area = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let whole = SelectionReading(.unverified("Para onePara two"), anchor: area, location: 4, length: 13)
  let source = ScriptedReader()
  await source.push([whole])
  let controller = bar(source)
  controller.wake(.hotkey)
  await settled(controller)
  #expect(controller.content == .hint(.unverified) && controller.text == nil)
  controller.dismiss()

  await source.push([whole, whole, whole])
  try drag(from: point, to: CGPoint(x: point.x + 40, y: point.y), on: controller)
  await settled(controller)
  #expect(controller.content == nil)

  // The second click makes a new selection of the same word: reported.
  await source.push([whole, whole, whole])
  let presses = source.pressCount.count
  controller.handle(try mouse(.leftMouseDown, point))
  await observed(source, after: presses)
  controller.handle(try mouse(.leftMouseUp, point))
  controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
  source.change()
  controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  await settled(controller)
  #expect(controller.content == .bar(SelectionBarModel.make(text: "Para onePara two")))
  controller.dismiss()

  // Without a report, the same reading is the selection from before.
  await source.push([whole, whole, whole])
  let again = source.pressCount.count
  controller.handle(try mouse(.leftMouseDown, point))
  await observed(source, after: again)
  while await source.count == 0 { await Task.yield() }
  controller.handle(try mouse(.leftMouseUp, point))
  controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
  controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  await settled(controller)
  #expect(controller.content == nil)
  controller.dismiss()

  // A reading that is not proven whole counts as the same selection as one that is.
  let proven = SelectionReading(.selection("Para onePara two"), anchor: area, location: 4, length: 13)
  #expect(whole.shows(proven) && proven.shows(whole) && !whole.shows(SelectionReading(.empty)))
}

// A drag that begins on the selection already there and leaves it as it was
// moved it; nothing is shown. A drag from the edge of it, a drag that changes
// it, and a drag whose reading of the first press came in late still show.
@Test @MainActor func selectionDraggedInPlaceShowsNothing() async throws {
  // In top-left coordinates the selection spans y 218–242, that is 838–862 from below.
  let old = CGRect(x: 400, y: 218, width: 160, height: 24)
  let point = CGPoint(x: 460, y: 850)
  let area = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let same = SelectionReading(.selection("kept"), bounds: old, anchor: area, location: 3, length: 4)
  // A drag from inside the old selection that selects something else: shown.
  let moved = SelectionReading(.selection("other"), bounds: old, anchor: area, location: 10, length: 5)
  for press in [point, CGPoint(x: 401, y: 850)] {
    let source = ScriptedReader()
    await source.push([same, moved, moved, moved, moved])
    let controller = bar(source)
    let presses = source.pressCount.count
    controller.handle(try mouse(.leftMouseDown, press))
    await observed(source, after: presses)
    controller.handle(try mouse(.leftMouseDragged, CGPoint(x: press.x + 5, y: press.y)))
    controller.handle(try mouse(.leftMouseDragged, CGPoint(x: press.x + 30, y: press.y)))
    controller.handle(try mouse(.leftMouseUp, CGPoint(x: press.x + 30, y: press.y)))
    await settled(controller)
    #expect(controller.text == "other", "\(press)")
    controller.dismiss()
  }
  // Same reading after the drag: shown only from the edge, elsewhere or late.
  // The drag that starts elsewhere selects at its own place, around y 790.
  let near = SelectionReading(.selection("kept"), bounds: CGRect(x: 440, y: 268, width: 160, height: 24), anchor: area, location: 3, length: 4)
  for (press, expected, hesitate, reading) in [
    (point, false, false, same), (CGPoint(x: 401, y: 850), true, false, same),
    (CGPoint(x: 460, y: 790), true, false, near), (point, true, true, same),
  ] {
    let source = ScriptedReader()
    if hesitate { await source.hesitate() }
    await source.push([same, reading, reading, reading, reading, reading])
    let controller = bar(source)
    let presses = source.pressCount.count
    controller.handle(try mouse(.leftMouseDown, press))
    await observed(source, after: presses)
    if hesitate { source.change() }
    controller.handle(try mouse(.leftMouseDragged, CGPoint(x: press.x + 5, y: press.y)))
    controller.handle(try mouse(.leftMouseDragged, CGPoint(x: press.x + 30, y: press.y)))
    controller.handle(try mouse(.leftMouseUp, CGPoint(x: press.x + 30, y: press.y)))
    await settled(controller)
    #expect((controller.content != nil) == expected, "\(press) hesitate=\(hesitate)")
    controller.dismiss()
  }
}

// A node's own text inside the range it reports, counted as the host does.
@Test func selectionReaderTakesTheNodesOwnPart() {
  let text = "Para two 中文段落一：文字选区跨越节点😀🎉 与表情符号🧪结尾。"
  #expect(SelectionAXReader.part(of: text, range: CFRange(location: 0, length: 38)) == text)
  #expect(SelectionAXReader.part(of: text, range: CFRange(location: 28, length: 3)) == "与表情")
  // 😀 is two units.
  #expect(SelectionAXReader.part(of: text, range: CFRange(location: 23, length: 2)) == "😀")
  #expect(SelectionAXReader.part(of: text, range: CFRange(location: 21, length: 2)) == "节点")
  #expect(SelectionAXReader.part(of: text, range: CFRange(location: 0, length: 39)) == nil)
  #expect(SelectionAXReader.part(of: text, range: CFRange(location: 38, length: 1)) == nil)
  #expect(SelectionAXReader.part(of: text, range: CFRange(location: -1, length: 2)) == nil)
}

// A drag that ends outside what the control reports is the previous selection.
// A cold Chromium host is asked once and nothing appears late.
@Test @MainActor func selectionGestureIgnoresStaleAndColdReads() async throws {
  let source = ScriptedReader()
  let point = CGPoint(x: 400, y: 300)
  let far = CGRect(x: 40, y: 40, width: 80, height: 20)
  await source.push([SelectionReading(.selection("stale"), bounds: far, anchor: far)])
  let controller = bar(source)
  controller.wake(.gesture(.drag, point))
  await settled(controller)
  let reads = await source.count
  #expect(controller.content == nil && reads >= 2)
  controller.dismiss()

  let cold = ScriptedReader()
  await cold.push([SelectionReading(.pending), SelectionReading(.pending)])
  let second = bar(cold)
  try gesture(.double, at: point, on: second)
  await settled(second)
  let warmed = await cold.warmCount
  #expect(second.content == nil && warmed == [editor.0, editor.0])
  second.dismiss()
}

// A host that answered at the first press and then fails to answer in time is
// not cold: nothing is asked for it, and the reading goes on.
@Test(arguments: [SelectionGesture.Release.drag, .double]) @MainActor
func selectionGestureReadsOnWhenAWarmHostHesitates(_ release: SelectionGesture.Release) async throws {
  let point = CGPoint(x: 400, y: 870)
  let control = CGRect(x: 380, y: 200, width: 120, height: 20)
  let source = ScriptedReader()
  await source.push([
    SelectionReading(.empty, anchor: control),
    SelectionReading(.pending, anchor: control),
    SelectionReading(.selection("settled"), bounds: CGRect(x: 390, y: 202, width: 60, height: 16), anchor: control),
  ])
  let controller = bar(source)
  // The reading of the first press is in before the gesture goes on, so that
  // the readings that follow are the gesture's own.
  controller.handle(try mouse(.leftMouseDown, point))
  while await source.count == 0 { await Task.yield() }
  if release == .drag {
    controller.handle(try mouse(.leftMouseDragged, CGPoint(x: point.x + 5, y: point.y)))
    controller.handle(try mouse(.leftMouseDragged, CGPoint(x: point.x + 40, y: point.y)))
    controller.handle(try mouse(.leftMouseUp, CGPoint(x: point.x + 40, y: point.y)))
  } else {
    controller.handle(try mouse(.leftMouseUp, point))
    controller.handle(try mouse(.leftMouseDown, point, clicks: 2))
    controller.handle(try mouse(.leftMouseUp, point, clicks: 2))
  }
  await settled(controller)
  #expect(controller.text == "settled")
  let warmed = await source.warmCount, settles = await source.settleCount
  #expect(warmed.isEmpty && settles == 0)
  controller.dismiss()
}

// Nothing reaches the pasteboard until a cell is tapped; then exactly one text does.
@Test(.privateBoard) @MainActor func selectionBarWritesOnlyWhatWasTapped() async throws {
  let source = ScriptedReader()
  await source.push([SelectionReading(.selection("hello world"), anchor: CGRect(x: 300, y: 200, width: 200, height: 20))])
  let controller = bar(source)
  let board = Board.current
  let count = board.changeCount
  controller.wake(.hotkey)
  await settled(controller)
  #expect(board.changeCount == count)
  guard case .bar(let model) = controller.content else { throw Fixture() }
  controller.run(model.slots[0])
  #expect(board.string(forType: .string) == "helloWorld" && board.changeCount == count + 1)
  #expect(!controller.isActive)

  await source.push([SelectionReading(.selection("second"))])
  controller.wake(.hotkey)
  await settled(controller)
  controller.copyOriginal()
  #expect(board.string(forType: .string) == "second" && board.changeCount == count + 2)
  #expect(!controller.isActive && !controller.visible)
}

// Escape, a click elsewhere, a change in the source and a new front application
// all end the bar without touching the pasteboard.
@Test(.privateBoard) @MainActor func selectionBarDismissesWithoutEffects() async throws {
  let source = ScriptedReader()
  let reading = SelectionReading(.selection("kept"), anchor: CGRect(x: 300, y: 200, width: 200, height: 20))
  let controller = bar(source)
  let board = Board.current
  let count = board.changeCount
  await source.push([reading])
  controller.wake(.hotkey)
  await settled(controller)
  #expect(controller.route(SelectionBarController.escape) && !controller.isActive)
  #expect(!controller.route("launcher"))

  for end in 0..<3 {
    await source.push([reading])
    controller.candidate = { editor }
    controller.wake(.hotkey)
    await settled(controller)
    #expect(controller.isActive)
    switch end {
    case 0: controller.handle(try click(1))
    case 1:
      // The watch of the presented bar hears the change.
      await until { source.watching }
      source.change()
    default:
      controller.candidate = { (pid: 99, "com.apple.other") }
      controller.handle(try click(1))
    }
    await until { !controller.isActive }
    #expect(!controller.isActive && controller.content == nil)
  }
  #expect(board.changeCount == count)
}

// The explicit path: the field takes the keyboard, only typing or ⌘V fills it,
// and the cells work on the typed text. The pasteboard is never read here.
@Test(.privateBoard) @MainActor func selectionInputTakesTypedTextOnly() async throws {
  let source = ScriptedReader()
  await source.push([SelectionReading(.unsupported)])
  let controller = bar(source)
  let board = Board.current
  controller.wake(.hotkey)
  await settled(controller)
  #expect(controller.content == .hint(.unsupported))
  controller.startInput()
  guard case .input = controller.content else { throw Fixture() }
  #expect(controller.text == nil && controller.panel.canBecomeKey)
  controller.typed("3 km")
  #expect(controller.text == "3 km")
  guard case .input(_, let model) = controller.content else { throw Fixture() }
  #expect(model.slots.first?.title == "3000 m")
  let count = board.changeCount
  controller.run(model.slots[0])
  #expect(board.string(forType: .string) == "3000 m" && board.changeCount == count + 1)
  #expect(!controller.isActive)
}

@Test @MainActor func selectionExcludedApplicationsNeverTrigger() async throws {
  let source = ScriptedReader()
  let controller = bar(source, excluded: ["com.apple.TextEdit"])
  controller.wake(.hotkey)
  await settled(controller)
  var reads = await source.count
  #expect(controller.content == nil && reads == 0)
  controller.handle(try click(2, type: .leftMouseDown))
  controller.handle(try click(2, type: .leftMouseUp))
  await settled(controller)
  reads = await source.count
  #expect(controller.content == nil && reads == 0)
}

// While the launcher, a capture or a recording has the input, the hotkey is inert.
@Test @MainActor func selectionYieldsToOtherInput() async throws {
  let source = ScriptedReader()
  await source.push([SelectionReading(.selection("kept"))])
  let controller = bar(source)
  var busy = true
  controller.blocked = { busy }
  controller.wake(.hotkey)
  await settled(controller)
  let reads = await source.count
  #expect(controller.content == nil && reads == 0)
  busy = false
  controller.wake(.hotkey)
  await settled(controller)
  #expect(controller.text == "kept")
}

// A Chromium web area answers a selection's bounds with success and an empty
// rectangle; only real geometry may place or reject a bar.
@Test func selectionReaderUsesOnlyRealGeometry() {
  let real = CGRect(x: 50, y: 172, width: 121, height: 21)
  #expect(SelectionAXReader.usable(real) == real)
  #expect(SelectionAXReader.usable(CGRect(x: 0, y: 1080, width: 0, height: 0)) == nil)
  #expect(SelectionAXReader.usable(CGRect(x: 1_000_000, y: 10, width: 10, height: 8)) == nil)
  #expect(SelectionAXReader.usable(CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)) == nil)
  #expect(SelectionAXReader.usable(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10)) == nil)
}

// A drag may end a little outside its selection; a click has to be inside.
@Test func selectionReaderMeasuresTheGestureAgainstTheSelection() {
  let bounds = CGRect(x: 50, y: 172, width: 121, height: 21)
  #expect(SelectionAXReader.reachable(bounds, CGPoint(x: 170, y: 182), reach: 30))
  #expect(SelectionAXReader.reachable(bounds, CGPoint(x: 180, y: 182), reach: 30))
  #expect(!SelectionAXReader.reachable(bounds, CGPoint(x: 210, y: 182), reach: 30))
  #expect(SelectionAXReader.reachable(bounds, CGPoint(x: 60, y: 180), reach: 2))
  #expect(!SelectionAXReader.reachable(bounds, CGPoint(x: 180, y: 182), reach: 2))
  // The same selection reads the same; the same text elsewhere is another one.
  let area = CGRect(x: 0, y: 0, width: 1900, height: 900)
  let first = SelectionReading(.selection("word"), anchor: area, location: 4, length: 4)
  #expect(first.shows(SelectionReading(.selection("word"), anchor: area, location: 4, length: 4)))
  #expect(!first.shows(SelectionReading(.selection("word"), anchor: area, location: 9, length: 4)))
  #expect(!first.shows(SelectionReading(.selection("other"), anchor: area, location: 4, length: 4)))
  #expect(SelectionReading(.empty, anchor: area).shows(SelectionReading(.empty, anchor: area, location: 3)))
  #expect(!first.shows(SelectionReading(.empty)))
}

@Test func selectionReaderRecognizesHostsAndSensitiveControls() {
  #expect(SelectionAXReader.sensitive(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole))
  #expect(!SelectionAXReader.sensitive(role: kAXTextAreaRole, subrole: "AXTextArea"))
  #expect(SelectionAXReader.chromium(["AXEnhancedUserInterface", "AXTitle"]))
  #expect(!SelectionAXReader.chromium(["AXTitle"]))
}
