import AppKit
import ApplicationServices
import Carbon
import Foundation
import IOKit

// Drives a signed Flit through its real launcher and its split layout panel, over windows of a
// fixture that show synthetic documents, and measures what the panel does: its size before and
// after its list arrives, whether its buttons are on screen and uncovered, that the keys it
// takes go to it and not into the document behind it, where a click lands, that a preview ends
// without a window moving, and where the two windows end for each share, side and choice.
// Nothing of the installed Flit, of the user's preferences or of the system's permissions is
// touched: Flit runs as an isolated --inspect-ui session with a preference suite of its own
// that goes when the session ends, an empty folder as its home, a private pasteboard, and
// hotkeys that exist only in that suite.
//
// Run it on an unlocked desktop that nobody is using. It posts arrow keys, Return, Escape, a
// few letters, three hotkeys of its own and some clicks, each only after verifying that the
// frontmost application is the fixture with the expected key window, that the keyboard focus
// is Flit's own panel, that what is under a click belongs to the window it aims at, that no
// modifier is held and that nobody else is typing; at the first sign of outside input it stops.
//   LayoutHarness --app <Flit.app> --fixture <FlitTileFixture.app> --out <dir> [--only a,b]
//                   [--probe] [--hotkey-probe] [--real-probe] [--scenarios a,b] [--chrome <Google Chrome.app>]
//
// Other applications' windows are on the screen too. A session lists none of them: it is told
// the processes of the run, each by its number and by when it started, and nothing is sent
// that could move a window outside them. Were one listed all the same, nothing of it is
// written down: its row is counted, never named, and is covered in every picture before the
// picture is kept.
//
// Every key, click and drag goes past one place (Halt), and a check that fails stops the
// sending: what a run meant to do next is not done, and only a key or a button held is let go.
//
// The two product files name these when a command is shown as a row; the harness never shows
// one, so they are empty here.
struct ResultRow {
  init(id: String, title: String, subtitle: String, symbol: String, group: String, windowCommand: WindowCommand?) {}
}
enum Strings {
  static let commands = "命令"
  static let windowCommands = Array(repeating: ("", ""), count: 64)
}

struct Failure: Error, CustomStringConvertible { let description: String }
func fail(_ text: String) throws -> Never { throw Failure(description: text) }

// MARK: Accessibility

func ax(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
  var value: AnyObject?
  guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
  return value
}
func axString(_ element: AXUIElement, _ attribute: String) -> String { ax(element, attribute) as? String ?? "" }
func axBool(_ element: AXUIElement, _ attribute: String) -> Bool {
  (ax(element, attribute) as? NSNumber)?.boolValue ?? false
}
func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
  ax(element, attribute).map { $0 as! AXUIElement }
}
func axFrame(_ element: AXUIElement) -> CGRect {
  var point = CGPoint.zero, size = CGSize.zero
  if let value = ax(element, kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &point) }
  if let value = ax(element, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
  return CGRect(origin: point, size: size)
}
func axChildren(_ element: AXUIElement) -> [AXUIElement] { ax(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func axAll(_ element: AXUIElement, role: String, depth: Int = 16) -> [AXUIElement] {
  var out: [AXUIElement] = axString(element, kAXRoleAttribute) == role ? [element] : []
  guard depth > 0 else { return out }
  for child in axChildren(element) { out += axAll(child, role: role, depth: depth - 1) }
  return out
}
func axIdentifier(_ element: AXUIElement) -> String { axString(element, kAXIdentifierAttribute) }
func axOwner(_ element: AXUIElement) -> pid_t {
  var owner: pid_t = 0
  AXUIElementGetPid(element, &owner)
  return owner
}
func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
  guard let a, let b else { return false }
  return CFEqual(a, b)
}

// MARK: Outside input

// Seconds since a keyboard or a pointer last reported. Posted events count as input as well,
// so what tells outside input apart is the moment this harness last posted one: a report
// more recent than that is somebody else's, and the run stops.
func hidIdle() -> TimeInterval? {
  let system = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
  guard system != 0 else { return nil }
  defer { IOObjectRelease(system) }
  guard let value = IORegistryEntryCreateCFProperty(system, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
    .takeRetainedValue() as? NSNumber
  else { return nil }
  return value.doubleValue / 1e9
}
var lastOwnEvent = Date.now
var outsideInput = false
func watchInput() throws {
  guard let idle = hidIdle() else { return }
  if idle < Date.now.timeIntervalSince(lastOwnEvent) - 0.1 { outsideInput = true }
  if outsideInput { throw Failure(description: "stopped: input from outside this harness") }
}
func modifiers() -> UInt64 {
  CGEventSource.flagsState(.hidSystemState).rawValue & CGEventFlags([.maskCommand, .maskAlternate, .maskControl, .maskShift]).rawValue
}
func capsLock() -> Bool { CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift) }
func mouse() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

struct OnScreen { let pid: pid_t; let id: CGWindowID; let layer: Int; let frame: CGRect }
func onScreen() -> [OnScreen] {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return list.compactMap { item in
    guard let id = item[kCGWindowNumber as String] as? UInt32,
      let pid = item[kCGWindowOwnerPID as String] as? pid_t,
      let layer = item[kCGWindowLayer as String] as? Int,
      let frame = CGRect(dictionaryRepresentation: item[kCGWindowBounds as String] as? NSDictionary ?? [:])
    else { return nil }
    return OnScreen(pid: pid, id: id, layer: layer, frame: frame)
  }
}
// The normal windows that are in front of the first window of `pid` over a rectangle, as the
// screen is ordered from the front.
func covering(_ rect: CGRect, of pid: pid_t) -> [OnScreen] {
  var others: [OnScreen] = []
  for window in onScreen() where window.layer == 0 && window.frame.intersects(rect) {
    if window.pid == pid { return others }
    others.append(window)
  }
  return others
}

/// The windows of other applications that are in front of the first window of `pid` over a
/// rectangle, as the screen is ordered from the front, whatever the layer of either: a panel
/// of Flit's floats above ordinary windows, and anything in front of it counts as well. The
/// layers macOS keeps for the menu bar, the Dock and Notification Center cover the whole
/// screen on every Mac and show nothing there; they take no part.
func inFront(_ rect: CGRect, of pid: pid_t) -> [OnScreen] {
  var others: [OnScreen] = []
  for window in onScreen() where window.layer < 20 && window.frame.intersects(rect) {
    if window.pid == pid { return others }
    others.append(window)
  }
  return others
}

// MARK: Processes

func launch(_ executable: URL, _ arguments: [String], _ environment: [String: String]) throws -> Process {
  let process = Process()
  process.executableURL = executable
  process.arguments = arguments
  var env = ProcessInfo.processInfo.environment
  for (key, value) in environment { env[key] = value }
  process.environment = env
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try process.run()
  return process
}
func wait(_ seconds: TimeInterval, _ condition: () throws -> Bool) async throws -> Bool {
  let deadline = Date.now.addingTimeInterval(seconds)
  while Date.now < deadline {
    if try condition() { return true }
    try watchInput()
    try await Task.sleep(for: .milliseconds(40))
  }
  return try condition()
}

// MARK: The session

/// The hotkeys of a session, seeded into its own suite, never the user's. F20 with three sets
/// of modifiers: of the function keys a person can record, F17 to F19 do not reach a Carbon
/// hot key on this machine when another process posts them (F20 does, with each set used
/// here), and nothing on this machine is bound to F20.
let testKey = CGKeyCode(kVK_F20)
let launcherModifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
let historyModifiers = UInt32(optionKey | shiftKey | cmdKey)
let layoutModifiers = UInt32(controlKey | shiftKey | cmdKey)
func shortcut(_ code: CGKeyCode, _ label: String, _ modifiers: UInt32) -> [String: Any] {
  ["code": Int(code), "modifiers": Int(modifiers), "label": label]
}
/// The list of the panel shows this many rows at once, the choice to keep the other side first;
/// a longer list moves with its arrows.
let listRowsAtOnce = 5

var hotkeySeed: [String: Any] {
  [
    "shortcuts": try! JSONSerialization.data(
      withJSONObject: [
        "launcher": shortcut(testKey, "F20", launcherModifiers),
        "history": shortcut(testKey, "F20", historyModifiers),
        "window.splitLayout": shortcut(testKey, "F20", layoutModifiers),
      ]),
    "historyShortcutInstalled": try! JSONEncoder().encode(true),
  ]
}

/// One launch of Flit: an inspection session with its own preference suite under an empty
/// home, seeded with `seed` before the launch.
final class Flit {
  let process: Process
  let pid: pid_t
  let identifier: String
  let suite: String
  let home: URL
  let root: URL
  let out: URL
  /// Where the session writes what its drag watcher sees, when it is asked to.
  let trace: URL?

  /// `identifier` is given by a session that is to come back with what the last one saved in
  /// the same suite; otherwise each session has a suite of its own.
  init(
    app: URL, out: URL, seed: [String: Any], appearance: String?, extra: [String: String] = [:], trace: URL? = nil,
    identifier: String? = nil
  ) throws {
    self.out = out
    self.trace = trace
    self.identifier = identifier ?? UUID().uuidString
    suite = "Flit.Test." + self.identifier
    LayoutHarness.note("session suite \(suite)")
    home = FileManager.default.temporaryDirectory.appending(path: "flit-layout-home-" + self.identifier, directoryHint: .isDirectory)
    root = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    // The suite is the session's own: it lives under its unique name among the user's
    // preference files, as with the other inspection sessions, and goes when the session ends.
    if let defaults = UserDefaults(suiteName: suite) {
      for (key, value) in seed { defaults.set(value, forKey: key) }
    }
    var environment = [
      "FLIT_INSPECTION_ID": self.identifier, "FLIT_TEST_BOARD": "Flit.Test." + self.identifier,
      "CFFIXED_USER_HOME": home.path, "FLIT_INSPECTION_HOTKEYS": "1",
    ]
    // The session renders either appearance without touching System Settings.
    if let appearance { environment["FLIT_INSPECTION_APPEARANCE"] = appearance }
    for (key, value) in extra { environment[key] = value }
    if let trace { environment["FLIT_INSPECTION_TRACE"] = trace.path }
    process = try launch(app.appending(path: "Contents/MacOS/Flit"), ["--inspect-ui", "--system-only"], environment)
    pid = process.processIdentifier
    for _ in 0..<100 {
      if ax(application, kAXWindowsAttribute) != nil { break }
      usleep(100_000)
    }
    // The session runs the file of the bundle, and the code the bundle was read with: a run
    // is on what this process runs, and on nothing left over under the same name.
    let proof: [String]
    do {
      guard let hash = cdhash(app.appending(path: "Contents/MacOS/Flit").path) else {
        throw Failure(description: "the code signature of the bundle cannot be read")
      }
      proof = try BundleProof.running(pid, app: app, cdhash: hash)
    } catch {
      process.terminate()
      throw Failure(description: "the session started is not the bundle given: \(error)")
    }
    for line in proof { LayoutHarness.note("session \(self.identifier.prefix(8)): \(line)") }
  }

  var application: AXUIElement { AXUIElementCreateApplication(pid) }
  var windows: [AXUIElement] { ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
  var settings: [AXUIElement] { windows.filter { axString($0, kAXTitleAttribute).contains("设置") } }
  /// The launcher panel: the window of the session that holds the search field.
  var panel: AXUIElement? { windows.first { axAll($0, role: "AXTextField").first != nil } }
  var search: AXUIElement? { panel.flatMap { axAll($0, role: "AXTextField").first } }
  /// The keyboard focus is the search field of the launcher panel.
  var focused: Bool {
    guard let panel, let search, let window = axElement(application, kAXFocusedWindowAttribute),
      let field = axElement(application, kAXFocusedUIElementAttribute)
    else { return false }
    var owner: pid_t = 0
    AXUIElementGetPid(field, &owner)
    return owner == pid && axString(field, kAXRoleAttribute) == "AXTextField"
      && axFrame(field) == axFrame(search) && same(window, panel)
  }
  /// The split layout panel: the window of the session that holds its Apply button.
  var layout: (window: AXUIElement, apply: AXUIElement)? {
    for window in windows {
      if let apply = axAll(window, role: "AXButton").first(where: { axIdentifier($0) == "layout.apply" }) {
        return (window, apply)
      }
    }
    return nil
  }
  /// The keyboard focus is the layout panel: it is the session's focused window.
  var layoutFocused: Bool {
    guard let (window, _) = layout, let focused = axElement(application, kAXFocusedWindowAttribute) else { return false }
    return same(focused, window)
  }

  struct Row { let element: AXUIElement; let title: String; let frame: CGRect }
  /// The row buttons of the launcher list, top to bottom, each with the title before its separator.
  func rows() -> [Row] {
    guard let panel, let area = axAll(panel, role: "AXScrollArea").first else { return [] }
    return axAll(area, role: "AXButton")
      .filter { axFrame($0).height > 20 && axFrame($0).width > 100 }
      .map { element in
        let text = [axString(element, kAXTitleAttribute), axString(element, kAXDescriptionAttribute)]
          .first { !$0.isEmpty } ?? ""
        return Row(element: element, title: text.components(separatedBy: "、").first ?? text, frame: axFrame(element))
      }
      .sorted { $0.frame.minY < $1.frame.minY }
  }
  /// The selected row by its own AXSelected attribute. The count under the list cannot name
  /// it: the list is laid out as it scrolls, so fewer rows are readable than it counts.
  func selectedRow() -> Row? { rows().first { axBool($0.element, kAXSelectedAttribute) } }
  /// The text of a notice the session shows, if any: a window of Flit's own, other than the
  /// panels and the settings, that holds a text.
  func notice() -> String? {
    let known = [panel, layout?.window].compactMap { $0 }
    for window in windows {
      guard !known.contains(where: { same(window, $0) }), axString(window, kAXTitleAttribute).contains("设置") == false else { continue }
      let texts = axAll(window, role: "AXStaticText").map { axString($0, kAXValueAttribute) }.filter { !$0.isEmpty }
      if !texts.isEmpty { return texts.joined(separator: " | ") }
    }
    return nil
  }
  func pressStatusItem(_ title: String) throws {
    guard let extras = axElement(application, kAXExtrasMenuBarAttribute) else { try fail("no status menu") }
    guard let item = axAll(extras, role: "AXMenuItem").first(where: {
      [axString($0, kAXTitleAttribute), axString($0, kAXDescriptionAttribute)].contains(title)
    }) else { try fail("no '\(title)' in the status menu") }
    guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
      try fail("the status menu item '\(title)' could not be pressed")
    }
  }
  func closeSettings() async throws {
    for window in settings {
      for button in axChildren(window) where axString(button, kAXSubroleAttribute) == "AXCloseButton" {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
    }
    _ = try await wait(5) { self.settings.isEmpty }
  }
  /// Quits through Flit's own status menu item, addressed to this session by its process; a
  /// session that does not go is terminated. What the session wrote goes with it.
  func quit(keepingSuite: Bool = false) {
    if (try? pressStatusItem("退出 Flit")) != nil {
      for _ in 0..<100 where process.isRunning { usleep(100_000) }
    }
    if process.isRunning { process.terminate() }
    for _ in 0..<100 where process.isRunning { usleep(100_000) }
    for path in [root.path, home.path] {
      _ = chmod(path, 0o700)
      try? FileManager.default.removeItem(atPath: path)
    }
    // A session that is to come back with what it saved keeps its suite.
    if !keepingSuite { purge() }
  }

  /// What the drag watcher of the session wrote, from a line on.
  func traced(from line: Int) -> [String] {
    guard let trace, let text = try? String(contentsOf: trace, encoding: .utf8) else { return [] }
    return text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst(line).map(String.init)
  }
  /// The saved layouts of the session as the preferences keep them, decoded.
  func savedLayouts() throws -> [[String: Any]] {
    guard let data = UserDefaults(suiteName: suite)?.data(forKey: "layoutPresets"),
      let json = try? JSONSerialization.jsonObject(with: data)
    else { return [] }
    guard let list = json as? [[String: Any]] else { try fail("the saved layouts are not a list") }
    return list
  }
  /// The session's preference suite, domain and file: an inspection session keeps it for its
  /// next launch, so the harness takes it away.
  func purge() {
    guard let defaults = UserDefaults(suiteName: suite) else { return }
    defaults.removePersistentDomain(forName: suite)
    defaults.synchronize()
    let file = NSHomeDirectory() + "/Library/Preferences/" + suite + ".plist"
    if let data = try? Data(contentsOf: URL(fileURLWithPath: file)), data.count < 1024,
      (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] != nil
    {
      try? FileManager.default.removeItem(atPath: file)
    }
  }
}

// MARK: What the panel shows

/// The split layout panel as it stands, read through accessibility. A row of the list is a
/// window number of the window server; whose window it is, the harness looks up itself.
struct Observation: Codable {
  /// The frame of the panel's window.
  let frame: CGRect
  /// The list is still being read.
  let searching: Bool
  let apply: CGRect?
  let cancel: CGRect?
  /// The share or shares marked selected, in percent.
  let shares: [Int]
  let side: String?
  /// What is chosen for the other side: "keep", or a window number.
  let other: String?
  /// The rows shown, top to bottom, and where each stands.
  let rows: [RowPlace]
  /// The arrows that move a longer list are shown.
  let pagers: Bool
  /// What the keyboard focus of the session is, by role and identifier.
  let focus: String?
  struct RowPlace: Codable { let window: Int; let frame: CGRect }
}
func rectText(_ rect: CGRect) -> String { String(format: "(%.1f,%.1f,%.1f,%.1f)", rect.minX, rect.minY, rect.width, rect.height) }

extension Flit {
  func observe() -> Observation? {
    guard let (window, _) = layout else { return nil }
    var apply: CGRect?, cancel: CGRect?, side: String?, other: String?, pagers = false, searching = false
    var shares: [Int] = []
    var rows: [Observation.RowPlace] = []
    for element in axAll(window, role: "AXButton") {
      let id = axIdentifier(element)
      let selected = axBool(element, kAXSelectedAttribute)
      if id == "layout.apply" { apply = axFrame(element) }
      else if id == "layout.cancel" { cancel = axFrame(element) }
      else if id.hasPrefix("layout.ratio.") {
        if selected, let share = Int(id.dropFirst("layout.ratio.".count)) { shares.append(share) }
      } else if id == "layout.side.left" || id == "layout.side.right" {
        if selected { side = String(id.dropFirst("layout.side.".count)) }
      } else if id == "layout.other.keep" {
        if selected { other = "keep" }
      } else if id == "layout.other" || id.hasPrefix("layout.other.") {
        if id == "layout.other.up" || id == "layout.other.down" {
          pagers = true
        } else if let number = Int(id.dropFirst("layout.other.".count)), id != "layout.other" {
          rows.append(Observation.RowPlace(window: number, frame: axFrame(element)))
          if selected { other = String(number) }
        } else if id == "layout.other" {
          // A row not named by its window, as when a name on the column covers the rows' own.
          rows.append(Observation.RowPlace(window: -1, frame: axFrame(element)))
        }
      }
    }
    rows.sort { $0.frame.minY < $1.frame.minY }
    for text in axAll(window, role: "AXStaticText") where axString(text, kAXValueAttribute).hasPrefix("正在查找") {
      searching = true
    }
    var focus: String?
    if let element = axElement(application, kAXFocusedUIElementAttribute) {
      let role = axString(element, kAXRoleAttribute), id = axIdentifier(element)
      focus = role + (id.isEmpty ? "" : " " + id)
    }
    return Observation(
      frame: axFrame(window), searching: searching, apply: apply, cancel: cancel, shares: shares.sorted(), side: side,
      other: other, rows: rows, pagers: pagers, focus: focus)
  }
}

/// The document windows of the fixture, "A" first, by number.
final class Documents {
  let process: Process
  let pid: pid_t
  let commands: URL
  /// How many document windows the fixture was asked for.
  let count: Int
  /// The number of the first name its windows take, as two processes of the fixture name theirs apart.
  private let first: Int
  /// The process as the run started it: it is ended by its number only while it is still that process.
  private let identity: RunProcess?
  static let names = ["Flit Tile Fixture A", "Flit Tile Fixture B", "Flit Tile Fixture C", "Flit Tile Fixture D", "Flit Tile Fixture E", "Flit Tile Fixture F", "Flit Tile Fixture G", "Flit Tile Fixture H"]
  var names: [String] { Array(Self.names.dropFirst(first).prefix(count)) }
  let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0

  /// `first`: the number of the name of its first window. `exact`: only the windows asked for
  /// are shown, not the two the fixture shows at least. `apart`: where its windows start
  /// beside the first process's. `channel`: the folder its commands come through, apart where
  /// processes share the folder of the run.
  init(
    app: URL, folder: URL, windows: Int, minWidth: [Int?], editable: [Int], first: Int = 0, exact: Bool = false,
    apart shift: (Double, Double) = (0, 0), channel: String = "commands"
  ) throws {
    commands = folder.appending(path: channel)
    try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
    var environment: [String: String] = ["FLIT_TILE_COMMANDS": commands.path]
    if first != 0 { environment["FLIT_TILE_FIRST"] = String(first) }
    if exact { environment["FLIT_TILE_EXACT"] = "1" }
    if shift != (0, 0) { environment["FLIT_TILE_SHIFT"] = "\(shift.0),\(shift.1)" }
    // Where the documents start, in AppKit coordinates: spread over the screen, none of them
    // past its edges, the first a little left of the middle.
    let starts = [(140, 380), (900, 300), (1100, 230), (300, 170), (760, 140), (1040, 520), (420, 520), (1160, 470)]
    for index in 0..<windows {
      let name = Self.names[first + index].dropFirst("Flit Tile Fixture ".count)
      // A document starts as wide as its minimum at least, as a real application's window
      // would: one narrower than its own minimum would be a state no application shows.
      let width = max(760, minWidth[index] ?? 0)
      let start = starts[index % starts.count]
      environment["FLIT_TILE_RECT_\(name)"] = "\(start.0),\(start.1),\(width),480"
      if let minimum = minWidth[index] { environment["FLIT_TILE_MIN_WIDTH_\(name)"] = String(minimum) }
      if editable[index] != 0 { environment["FLIT_TILE_EDITABLE_\(name)"] = "1" }
    }
    process = try launch(app.appending(path: "Contents/MacOS/FlitTileFixture"), [], environment)
    pid = process.processIdentifier
    identity = RunProcess.of(pid)
    count = windows
    self.first = first
  }
  var application: AXUIElement { AXUIElementCreateApplication(pid) }
  var found: [AXUIElement] {
    let windows = ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
    return names.compactMap { name in windows.first { axString($0, kAXTitleAttribute) == name } }
  }
  /// The document windows still open, by number; one that was closed is missing.
  var open: [Int: AXUIElement] {
    let windows = ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
    var result: [Int: AXUIElement] = [:]
    for (index, name) in names.enumerated() {
      if let window = windows.first(where: { axString($0, kAXTitleAttribute) == name }) { result[index] = window }
    }
    return result
  }
  func element(_ index: Int) throws -> AXUIElement {
    guard count > index else { try fail("no document window \(index) was asked for") }
    guard let element = open[index] else { try fail("document window \(index) is not open") }
    return element
  }
  /// The window server's number of a document window, by which the layout panel names its row.
  func windowNumber(_ index: Int) -> Int? {
    guard let element = try? element(index) else { return nil }
    let frame = axFrame(element)
    return onScreen().first { $0.pid == pid && $0.layer == 0 && $0.frame.isNear(frame) }.map { Int($0.id) }
  }
  var focused: AXUIElement? { axElement(application, kAXFocusedWindowAttribute) }
  /// Brings a window to the front as the key window of the frontmost fixture. Both are
  /// waited for together, the key window and the front: the system gives an application the
  /// front in its own time, and a window can be key a moment before. Asked up to three times.
  func front(_ index: Int) async throws {
    let expected = try element(index)
    var reply = ""
    for _ in 0..<3 {
      reply = try await command("front \(index)")
      if try await wait(4, {
        self.focused.map { same($0, expected) } == true
          && NSWorkspace.shared.frontmostApplication?.processIdentifier == self.pid
      }) { return }
    }
    try fail(
      "window \(index) did not become the key window of the frontmost fixture: the fixture answered '\(reply)', the application in front is \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) and the fixture is \(pid); the key window of the fixture is \(focused.map { axString($0, kAXTitleAttribute) } ?? "none")")
  }
  /// The window's own frame as AppKit has it, with the origin at the top left of the main display.
  func frame(_ index: Int) async throws -> CGRect {
    let parts = (try await command("frame \(index)")).split(separator: ",").compactMap { Double($0) }
    guard parts.count == 4 else { try fail("no frame from the fixture") }
    let rect = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    return CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
  }
  /// Puts a window at a frame nothing asked Flit for, given with the origin at the top left.
  func place(_ index: Int, _ rect: CGRect) async throws {
    let top = primaryTop - rect.maxY
    let reply = try await command(String(format: "place %d %.0f,%.0f,%.0f,%.0f", index, rect.minX, top, rect.width, rect.height))
    guard reply == "placed" else { try fail("the fixture did not place window \(index): \(reply)") }
  }
  /// The text of a document and where its insertion point is.
  func probe(_ index: Int) async throws -> (text: String, insertion: String) {
    (try await command("text \(index)"), try await command("insertion \(index)"))
  }
  func command(_ text: String) async throws -> String {
    let reply = commands.appending(path: "reply")
    try? FileManager.default.removeItem(at: reply)
    try text.write(to: commands.appending(path: "cmd"), atomically: true, encoding: .utf8)
    var escaped = false
    for tick in 0..<200 {
      if let value = try? String(contentsOf: reply, encoding: .utf8) { return value }
      // A menu the pointer's resting place opened holds the fixture in a loop of its own: an
      // Escape, sent once to the application in front, closes it.
      if tick == 60, !escaped, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, modifiers() == 0 {
        escaped = true
        LayoutHarness.note("the fixture has not answered '\(text)' for two and a half seconds; Escape sent to close a menu it may be showing")
        try LayoutHarness.post(LayoutHarness.escape, down: true)
        try LayoutHarness.post(LayoutHarness.escape, down: false)
      }
      try watchInput()
      try await Task.sleep(for: .milliseconds(40))
    }
    // Said for the record: what the fixture shows, and what its main thread is doing.
    let shown = (ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? [])
      .map { "\(axString($0, kAXRoleAttribute))/\(axString($0, kAXSubroleAttribute))/\(axString($0, kAXTitleAttribute)) focused \((axElement(application, kAXFocusedWindowAttribute) != nil))" }
    LayoutHarness.note("the fixture shows \(shown.joined(separator: "; ")); frontmost \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), fixture \(pid), button held \(CGEventSource.buttonState(.hidSystemState, button: .left))")
    let sample = Process()
    sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    sample.arguments = [String(pid), "1", "-file", commands.deletingLastPathComponent().appending(path: "fixture-sample.txt").path]
    sample.standardOutput = FileHandle.nullDevice
    sample.standardError = FileHandle.nullDevice
    try? sample.run()
    sample.waitUntilExit()
    try fail("the fixture did not answer '\(text)'")
  }
  /// Asked to end first, by a command of its own: ended by a signal, it leaves a prompt of
  /// macOS on the desktop that says it quit unexpectedly.
  func close() {
    try? "quit all".write(to: commands.appending(path: "cmd"), atomically: true, encoding: .utf8)
    for _ in 0..<50 where process.isRunning { usleep(20_000) }
    // Ended by its number only while the process under it is the one the run started.
    if process.isRunning, RunProcess.of(pid) == identity { process.terminate() }
    for _ in 0..<100 where process.isRunning { usleep(20_000) }
  }

  /// How many times a window's frame was set, and by which hand, as the fixture counts them.
  func writes(_ index: Int) async throws -> Writes? {
    guard let reply = try? await command("writes \(index)") else { return nil }
    return Writes(reply)
  }
}

// MARK: Pictures

var scale: CGFloat { NSScreen.screens.first?.backingScaleFactor ?? 2 }
func screencapture(_ arguments: [String], _ file: URL) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  process.arguments = ["-x"] + arguments + [file.path]
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: file.path) else {
    throw Failure(description: "no picture at \(file.lastPathComponent)")
  }
}
func shoot(id: CGWindowID, to file: URL) throws { try screencapture(["-l", String(id)], file) }
func shoot(rect: CGRect, to file: URL) throws {
  try screencapture(
    ["-R", "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"], file)
}
/// Pixels of a picture as RGBA, 8 bits a channel.
struct Raster {
  let width: Int
  let height: Int
  let image: CGImage
  let bytes: [UInt8]
  init(_ file: URL) throws {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw Failure(description: "cannot read \(file.lastPathComponent)") }
    self.image = image
    width = image.width
    height = image.height
    bytes = try Self.pixels(image, width: width, height: height)
  }
  /// A picture drawn into RGBA with 8 bits a channel, its own transparency kept.
  private static func pixels(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    try data.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { throw Failure(description: "no bitmap context") }
      context.setBlendMode(.copy)
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return data
  }
  /// How far the picture reaches beyond the fully opaque part, the window itself, on each
  /// side: a picture of a window comes with its shadow around it.
  var beyond: (left: Double, right: Double, top: Double, bottom: Double) {
    var minX = width, maxX = -1, minY = height, maxY = -1
    for row in 0..<height {
      for column in 0..<width where bytes[(row * width + column) * 4 + 3] == 255 {
        minX = min(minX, column); maxX = max(maxX, column)
        minY = min(minY, row); maxY = max(maxY, row)
      }
    }
    guard maxX >= minX, maxY >= minY else { return (0, 0, 0, 0) }
    return (Double(minX) / scale, Double(width - 1 - maxX) / scale, Double(minY) / scale, Double(height - 1 - maxY) / scale)
  }
  /// The mean color of the picture, or of a part of it given in points from its top left.
  func mean(over part: CGRect? = nil) -> (red: Double, green: Double, blue: Double) {
    let rect = (part ?? CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale))
      .intersection(CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale))
    let left = max(0, Int(rect.minX * scale)), right = min(width, Int(rect.maxX * scale))
    let top = max(0, Int(rect.minY * scale)), bottom = min(height, Int(rect.maxY * scale))
    var red = 0.0, green = 0.0, blue = 0.0, count = 0.0
    guard left < right, top < bottom else { return (0, 0, 0) }
    for row in top..<bottom {
      for column in left..<right {
        let at = (row * width + column) * 4
        red += Double(bytes[at]); green += Double(bytes[at + 1]); blue += Double(bytes[at + 2]); count += 1
      }
    }
    return (red / count, green / count, blue / count)
  }
  /// Covers rectangles, given in points from the top left of the picture, and writes the
  /// picture again: what stood there is not to be kept.
  func covered(_ parts: [CGRect], inFile file: URL) throws {
    var out = [UInt8](repeating: 0, count: width * height * 4)
    let made: CGImage? = out.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { return nil }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      context.setFillColor(red: 0.82, green: 0.82, blue: 0.84, alpha: 1)
      for part in parts {
        // The context has its origin at the bottom; the rectangles are counted from the top.
        context.fill(
          CGRect(
            x: part.minX * scale, y: CGFloat(height) - part.maxY * scale,
            width: part.width * scale, height: part.height * scale))
      }
      return context.makeImage()
    }
    guard let made, let data = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)
    else { throw Failure(description: "cannot write \(file.lastPathComponent)") }
    CGImageDestinationAddImage(data, made, nil)
    guard CGImageDestinationFinalize(data) else { throw Failure(description: "cannot write \(file.lastPathComponent)") }
  }
}

// MARK: The run

struct Config {
  let name: String
  var seed: [String: Any] = [:]
  /// The narrowest width each document window keeps; nil for none.
  var minWidth: [Int?] = Array(repeating: nil, count: 8)
  /// Whether each document's text can be edited, as a probe for keys that go astray.
  var editable: [Int] = Array(repeating: 0, count: 8)
  /// How many document windows the fixture shows.
  var windows = 2
  /// The processes of the fixture, when there are more than one; empty for one.
  var processes: [Group] = []
  /// Whether the session is told of the process of the one; it is always told of those it names among `processes`.
  var telling = true
  /// The processes of the run: one with `windows` windows, or those named here.
  var groups: [Group] {
    processes.isEmpty ? [Group(windows: windows, named: telling)] : processes
  }
  /// The windows are those of real applications started for the run, not the fixture's.
  var real = false
  /// The modifiers of the launcher hotkey the session is seeded with, for the diagnostic runs.
  var launcher: UInt32 = launcherModifiers
  /// The appearance the session renders, as the name of an appearance.
  var appearance: String? = nil
  /// The windows are up before the session, which is told it may snap them.
  var snap = false
  var scenarios: [String]
}
struct Step: Codable {
  let scenario: String
  let action: String
  let before: [String: String]?
  let requested: String?
  let expected: String?
  let expectedPartner: String?
  let noticeExpected: Bool
  let actual: String?
  let partner: String?
  let othersMoved: Bool
  let notice: String?
  let passes: Bool
}
/// What was seen of the panel itself, for the record.
struct PanelSeen: Codable {
  let config: String
  let scenario: String
  let via: String
  /// The panel as first seen, and once its list had arrived.
  let first: Observation?
  let final: Observation?
  let applyInside: Bool?
  let cancelInside: Bool?
  let applyOnScreen: Bool?
  let cancelOnScreen: Bool?
  let applyCoveredBy: Int?
  let cancelCoveredBy: Int?
  /// How many rows are windows of other applications.
  let otherApplications: Int?
  let panelKey: Bool?
  let pictures: [String]
  let passes: Bool
}
struct Report: Codable {
  let displays: [String]
  let steps: [Step]
  let panels: [PanelSeen]
  let pictures: [String]
  let notes: [String]
}

let titles: [WindowCommand: String] = [.left: "左半屏", .right: "右半屏", .restore: "恢复", .swapSides: "左右互换"]
let layoutTitle = "分屏布局"
let letters = ["A", "B", "C", "D", "E", "F", "G", "H"]
let shares = [70, 67, 60, 50, 40, 33, 30]
let crowdingNotice = "两个窗口的最小宽度加起来超过这一屏，已恢复到调整前"
let otherGoneNotice = "所选的另一个窗口已经移动、变化或关闭，没有做任何调整"
let noPairNotice = "没有和它左右相接的窗口"

func text(_ rect: CGRect?) -> String {
  rect.map { String(format: "(%.1f,%.1f,%.1f,%.1f)", $0.minX, $0.minY, $0.width, $0.height) } ?? "nil"
}

/// What the product is specified to do with the documents, written down apart from its code:
/// Flit remembers each window it put on a side; a window changed since is let go; two windows
/// on opposite sides of a screen share its width, each keeping the width its application
/// insists on; a pair is exchanged by the swap and put back together by one restore. The split
/// layout panel is one more way to put a window on a side, with the window chosen for the
/// other side taking the rest, moved or already standing there.
final class Layout {
  struct Laid {
    let side: WindowCommand
    let screen: ScreenArea
    let frame: CGRect
    let asked: CGFloat
    let kept: CGFloat?
  }
  struct Plan {
    var requested: CGRect?
    var expected: CGRect
    var partner: Int?
    var partnerFrame: CGRect?
    var notice = false
    /// The notice as worded, where the product has one of its own for the case.
    var saying: String? = nil
    var text: String
  }
  let config: Config
  let options: WindowOptions
  let screens: [ScreenArea]
  var laid: [Int: Laid] = [:]
  var newest: [Int] = []
  /// The one cycle Flit remembers: the latest window and command cycled, its next step and
  /// where it left the window.
  var cycle: (run: String, step: Int, actual: CGRect)?
  var undo: Set<Int> = []
  /// Where each window was before Flit first laid it out on a side, until it is restored.
  var beforeSplit: [Int: CGRect] = [:]

  init(config: Config, starts: [Int: CGRect]) {
    self.config = config
    options = WindowOptions(
      edge: CGFloat(config.seed["edge"] as? Int ?? 0), gap: CGFloat(config.seed["gap"] as? Int ?? 0),
      sideWidths: WindowWidths(stored: config.seed["windowSideWidths"] as? String, fallback: .side), centerWidths: .center)
    let primary = NSScreen.screens.first!
    screens = NSScreen.screens.map {
      ScreenArea.fromAppKit(frame: $0.frame, visible: $0.visibleFrame, primaryTop: primary.frame.maxY)
    }
  }

  /// Where a window settles at a width: an application keeps its minimum.
  func place(_ window: Int, _ side: WindowCommand, width: CGFloat, screen: ScreenArea) -> CGRect? {
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let kept = max(width, CGFloat(config.minWidth[window] ?? 0))
    return screen.anchored(side, size: CGSize(width: kept, height: region.height), edge: options.edge)
  }
  func record(_ window: Int, _ side: WindowCommand, _ frame: CGRect, asked: CGFloat, kept: CGFloat?, screen: ScreenArea) {
    laid[window] = Laid(side: side, screen: screen, frame: frame, asked: asked, kept: kept)
    newest.removeAll { $0 == window }
    newest.append(window)
  }
  func release(_ window: Int) {
    laid[window] = nil
    newest.removeAll { $0 == window }
  }
  /// A new session of Flit: it remembers none of the windows the last one laid out.
  func forget() {
    laid = [:]
    newest = []
    undo = []
    beforeSplit = [:]
    cycle = nil
  }
  func kept(_ window: Int, settled: CGFloat, asked: CGFloat) -> CGFloat? {
    settled > asked + 2 ? settled : laid[window]?.kept
  }
  func screen(of window: Int, _ frames: [Int: CGRect]) -> (ScreenArea, CGRect)? {
    guard let before = frames[window], let index = ScreenArea.best(screens, for: before) else { return nil }
    return (screens[index], before)
  }
  /// The window Flit newest put on the other side, while it still stands where Flit left it.
  /// One that cannot be read ends the search; nothing older is guessed in its place.
  func partner(_ window: Int, of side: WindowCommand, on screen: ScreenArea, _ frames: [Int: CGRect]) -> Int? {
    for key in newest.reversed() {
      guard let record = laid[key], key != window, record.side == side.across, record.screen == screen else { continue }
      guard let frame = frames[key] else { return nil }
      if !frame.isNear(record.frame) {
        release(key)
        continue
      }
      return key
    }
    return nil
  }

  /// A confirmed choice of the split layout panel: `window` goes to `side` at `share` percent
  /// of the width; the window chosen for the other side takes the rest, or, with none chosen,
  /// the one Flit last put there if it still stands where it was left.
  func panel(_ window: Int, side: WindowCommand, share: Int, chosen: Int?, frames: [Int: CGRect]) -> Plan {
    guard let (screen, before) = screen(of: window, frames) else {
      return Plan(requested: nil, expected: .zero, partner: nil, partnerFrame: nil, notice: true, text: "unreadable")
    }
    func refused(_ text: String, _ saying: String?) -> Plan {
      Plan(requested: nil, expected: before, partner: nil, partnerFrame: nil, notice: true, saying: saying, text: text)
    }
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let available = region.width - options.gap
    let asked = floor(available * CGFloat(share) / 100)
    let requested = screen.anchored(side, size: CGSize(width: asked, height: region.height), edge: options.edge)
    // Laid out on a side by Flit before and unchanged since: it goes back to where it was
    // before the first of those, not before this choice.
    var known = false
    if let own = laid[window] {
      if before.isNear(own.frame) { known = true } else { release(window) }
    }
    let other = chosen ?? partner(window, of: side, on: screen, frames)
    var width = asked
    if let other, let keptWidth = laid[other]?.kept, keptWidth > available - width { width = available - keptWidth }
    guard let placed = place(window, side, width: width, screen: screen) else {
      cycle = nil
      var plan = refused("cannot be placed", nil)
      plan.requested = requested
      return plan
    }
    var now = placed
    guard let other else {
      record(window, side, now, asked: asked, kept: kept(window, settled: now.width, asked: asked), screen: screen)
      cycle = nil
      undo.insert(window)
      if !known { beforeSplit[window] = before }
      return Plan(requested: requested, expected: now, partner: nil, partnerFrame: nil, text: "alone")
    }
    guard let otherBefore = frames[other] else { return refused("unreadable", nil) }
    let rest = available - now.width
    if rest <= 0 {
      cycle = nil
      return refused("crowded", crowdingNotice)
    }
    // The window chosen already may stand where its side would put it: it is not moved, and is
    // of the pair all the same.
    let anchor = screen.anchored(side.across, size: CGSize(width: rest, height: otherBefore.height), edge: options.edge)
    if otherBefore.width == rest, otherBefore.height == region.height, anchor?.origin == otherBefore.origin {
      record(window, side, now, asked: asked, kept: kept(window, settled: now.width, asked: asked), screen: screen)
      record(other, side.across, otherBefore, asked: rest, kept: kept(other, settled: rest, asked: rest), screen: screen)
      cycle = nil
      undo.insert(window)
      undo.insert(other)
      if !known { beforeSplit[window] = before }
      if beforeSplit[other] == nil { beforeSplit[other] = otherBefore }
      return Plan(requested: requested, expected: now, partner: other, partnerFrame: nil, text: "the chosen window already in place")
    }
    guard let moved = place(other, side.across, width: rest, screen: screen) else {
      cycle = nil
      return refused("cannot be moved", otherGoneNotice)
    }
    if moved.width > rest + 2 {
      // The chosen window keeps more than its share: the current window gives way.
      let left = available - moved.width
      guard left > 0, let again = place(window, side, width: left, screen: screen), again.width <= left + 2 else {
        cycle = nil
        return refused("crowded", crowdingNotice)
      }
      now = again
    }
    let keptOther = moved.width > rest + 2 ? moved.width : laid[other]?.kept
    record(window, side, now, asked: asked, kept: kept(window, settled: now.width, asked: asked), screen: screen)
    record(other, side.across, moved, asked: available - now.width, kept: keptOther, screen: screen)
    cycle = nil
    undo.insert(window)
    undo.insert(other)
    if !known { beforeSplit[window] = before }
    if beforeSplit[other] == nil { beforeSplit[other] = otherBefore }
    return Plan(requested: requested, expected: now, partner: other, partnerFrame: moved, text: "shared")
  }

  /// One command as the product is specified to run it, from where the documents are now.
  func plan(_ window: Int, _ command: WindowCommand, frames: [Int: CGRect]) -> Plan {
    guard let (screen, before) = screen(of: window, frames) else {
      return Plan(requested: nil, expected: .zero, partner: nil, partnerFrame: nil, notice: true, text: "unreadable")
    }
    let refused = Plan(requested: nil, expected: before, partner: nil, partnerFrame: nil, notice: true, text: "")
    // Both the swap and the restore are for a window Flit still knows where it left, with a
    // window on the other side it knows as well.
    var pair: Int?
    if command == .restore || command == .swapSides, let own = laid[window], before.isNear(own.frame) {
      pair = partner(window, of: own.side, on: own.screen, frames)
      if pair == nil, !screens.contains(own.screen) { release(window) }
    }
    if command == .restore {
      guard undo.contains(window), let start = beforeSplit[window] else {
        var plan = refused
        plan.text = "nothing to restore"
        return plan
      }
      release(window)
      undo.remove(window)
      beforeSplit[window] = nil
      cycle = nil
      var plan = Plan(requested: nil, expected: start, partner: nil, partnerFrame: nil, text: "restored")
      if let pair, let other = beforeSplit[pair] {
        release(pair)
        undo.remove(pair)
        beforeSplit[pair] = nil
        plan.partner = pair
        plan.partnerFrame = other
        plan.text = "both restored"
      }
      return plan
    }
    if command == .swapSides {
      guard let own = laid[window], before.isNear(own.frame), let pair, let other = frames[pair],
        let mine = screen.anchored(own.side.across, size: before.size, edge: options.edge),
        let moved = screen.anchored(own.side, size: other.size, edge: options.edge)
      else {
        var plan = refused
        plan.saying = noPairNotice
        plan.text = "no pair to swap"
        return plan
      }
      let keptOther = laid[pair]?.kept
      record(window, own.side.across, mine, asked: mine.width, kept: own.kept, screen: screen)
      record(pair, own.side, moved, asked: moved.width, kept: keptOther, screen: screen)
      undo.insert(window)
      cycle = nil
      return Plan(requested: nil, expected: mine, partner: pair, partnerFrame: moved, text: "swapped")
    }
    let run = "\(window)\(command)"
    var step = 0
    if let previous = cycle, previous.run == run, previous.actual.isNear(before) { step = previous.step }
    let first = step
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let available = region.width - options.gap
    let partner = command.isSide ? partner(window, of: command, on: screen, frames) : nil
    var known = false
    if let own = laid[window] {
      if before.isNear(own.frame) { known = true } else { release(window) }
    }
    var seen: Set< CGFloat> = []
    func settled(_ at: Int, _ actual: CGRect) {
      cycle = (run, at + 1, actual)
      undo.insert(window)
      if !known { beforeSplit[window] = before }
    }
    for offset in 0..<3 {
      let at = step + offset
      guard
        let asked = screen.target(
          command, original: before, edge: options.edge, gap: options.gap, step: at, widths: options.sideWidths)
      else { break }
      guard seen.insert(asked.width).inserted else { continue }
      if asked == before {
        if first == 0 {
          settled(at, before)
          return Plan(requested: asked, expected: before, partner: nil, partnerFrame: nil, text: "already there")
        }
        continue
      }
      let keptWidth = partner.flatMap { laid[$0]?.kept }
      var width = asked.width
      if let keptWidth, keptWidth > available - width { width = available - keptWidth }
      let other = partner.flatMap { frames[$0] }
      let anchored = screen.anchored(command, size: CGSize(width: width, height: region.height), edge: options.edge)
      if partner != nil, before.width == width, before.height == region.height, anchored?.origin == before.origin,
        other?.width == available - width
      {
        if first == 0 {
          settled(at, before)
          return Plan(requested: asked, expected: before, partner: nil, partnerFrame: nil, text: "already there")
        }
        continue
      }
      guard let placed = place(window, command, width: partner == nil ? asked.width : width, screen: screen) else {
        cycle = nil
        var plan = refused
        plan.requested = asked
        plan.text = "cannot be placed"
        return plan
      }
      var now = placed
      // No window on the other side: the step is the window's alone.
      if partner == nil {
        if now == before, first > 0 { continue }
        record(window, command, now, asked: asked.width, kept: kept(window, settled: now.width, asked: asked.width), screen: screen)
        settled(at, now)
        return Plan(requested: asked, expected: now, partner: nil, partnerFrame: nil, text: "alone")
      }
      let otherWindow = partner!
      guard let other else {
        var plan = refused
        plan.text = "unreadable"
        return plan
      }
      let share = available - now.width
      if share <= 0 {
        cycle = nil
        var plan = refused
        plan.requested = asked
        plan.saying = crowdingNotice
        plan.text = "crowded"
        return plan
      }
      let anchor = screen.anchored(command.across, size: CGSize(width: share, height: other.height), edge: options.edge)
      if other.width == share, other.height == region.height, anchor?.origin == other.origin {
        record(window, command, now, asked: asked.width, kept: kept(window, settled: now.width, asked: asked.width), screen: screen)
        settled(at, now)
        return Plan(requested: asked, expected: now, partner: nil, partnerFrame: nil, text: "the other window already has the rest")
      }
      guard let moved = place(otherWindow, command.across, width: share, screen: screen) else {
        cycle = nil
        var plan = refused
        plan.requested = asked
        plan.text = "cannot be placed"
        return plan
      }
      if moved.width > share + 2 {
        let left = available - moved.width
        guard left > 0, let again = place(window, command, width: left, screen: screen), again.width <= left + 2 else {
          cycle = nil
          var plan = refused
          plan.requested = asked
          plan.saying = crowdingNotice
          plan.text = "crowded"
          return plan
        }
        now = again
      }
      let keptOther = moved.width > share + 2 ? moved.width : keptWidth
      record(window, command, now, asked: asked.width, kept: kept(window, settled: now.width, asked: asked.width), screen: screen)
      record(otherWindow, command.across, moved, asked: available - now.width, kept: keptOther, screen: screen)
      cycle = (run, at + 1, now)
      undo.insert(window)
      undo.insert(otherWindow)
      if !known { beforeSplit[window] = before }
      if beforeSplit[otherWindow] == nil { beforeSplit[otherWindow] = other }
      return Plan(requested: asked, expected: now, partner: otherWindow, partnerFrame: moved, text: "shared")
    }
    cycle = (run, step, before)
    return Plan(requested: nil, expected: before, partner: nil, partnerFrame: nil, text: "no distinct step")
  }
}

@main struct LayoutHarness {
  static var flit: Flit?
  static var documents: (any Windows)?
  static var app: URL?
  static var layout: Layout?
  static var config: Config?
  static var capsLockAtStart = capsLock()
  static var pointerAtStart = mouse()
  static var steps: [Step] = []
  static var panels: [PanelSeen] = []
  static var notes: [String] = []
  static var pictures: [String] = []
  static var sessions: [Flit] = []
  /// The scenarios asked for, if only some were.
  static var chosen: [String] = []
  /// What the run started and may still address: its processes, each by number and by when it
  /// started, and the windows of them by number in the window server. Every session is told
  /// the processes, and no Return that may apply is let at a window outside it.
  static var scope = RunScope()
  static var hotkeyProbe = false
  static var realProbe = false
  /// Set by the hotkey watch: told of every event a hotkey posts, with what is seen right after.
  static var trace: ((String) -> Void)?
  static var passed = 0
  static var failed = 0
  static func ok(_ what: String) { passed += 1; print("PASS \(what)") }
  /// A check that failed. Nothing more is sent from here on: the next key, click or drag is
  /// not posted, and the run ends with what led to it.
  static func bad(_ what: String) {
    failed += 1
    print("FAIL \(what)")
    Halt.stop("a check failed: \(what)")
  }
  static func note(_ what: String) { notes.append(what); print("note \(what)") }

  static func main() async {
    // What is written goes out at once: a run watched from outside sees where it is.
    setvbuf(stdout, nil, _IONBF, 0)
    // The rules of what a run may address, over made-up numbers and this process alone: nothing
    // is launched, shown or asked of any window.
    if CommandLine.arguments.contains("--check-scope") { exit(ScopeCheck.run() ? 0 : 1) }
    Watchdog.start()
    var arguments = Array(CommandLine.arguments.dropFirst())
    var options: [String: String] = [:]
    var only: [String] = []
    var scenarios: [String] = []
    var probe = false
    while !arguments.isEmpty {
      let argument = arguments.removeFirst()
      if argument == "--probe" { probe = true; continue }
      if argument == "--hotkey-probe" { hotkeyProbe = true; continue }
      if argument == "--real-probe" { realProbe = true; continue }
      guard ["--app", "--fixture", "--pages", "--out", "--only", "--scenarios", "--chrome", "--receipt"].contains(argument),
        !arguments.isEmpty
      else {
        print("FAIL unknown or incomplete argument \(argument)")
        exit(2)
      }
      if argument == "--only" { only = arguments.removeFirst().split(separator: ",").map(String.init) }
      else if argument == "--scenarios" { scenarios = arguments.removeFirst().split(separator: ",").map(String.init) }
      else { options[argument] = arguments.removeFirst() }
    }
    chosen = scenarios
    // The bundle must be newer than every source of the product: a run on one built before a
    // fix tests the fault and not the fix.
    if let app = options["--app"], let stale = staleBundle(URL(fileURLWithPath: app).standardizedFileURL) {
      print("FAIL \(stale)")
      exit(2)
    }
    guard let app = options["--app"], let fixture = options["--fixture"], let out = options["--out"] else {
      print("FAIL --app, --fixture and --out are required")
      exit(2)
    }
    do {
      try await run(
        app: URL(fileURLWithPath: app).standardizedFileURL, fixture: URL(fileURLWithPath: fixture).standardizedFileURL,
        pages: options["--pages"].map { URL(fileURLWithPath: $0).standardizedFileURL },
        out: URL(fileURLWithPath: out).standardizedFileURL, only: only, probe: probe, scenarios: scenarios,
        chrome: options["--chrome"].map { URL(fileURLWithPath: $0).standardizedFileURL }
          ?? URL(fileURLWithPath: "/Applications/Google Chrome.app"),
        receipt: options["--receipt"].map { URL(fileURLWithPath: $0).standardizedFileURL })
    } catch {
      bad("\(error)")
      halted(out: URL(fileURLWithPath: options["--out"]!).standardizedFileURL)
      documents?.close()
      for flit in sessions { flit.quit() }
    }
    // The pointer goes back to where its owner left it, unless the sending has stopped: at a
    // desktop somebody came back to, not even that is moved.
    if !Halt.stopped { park(at: pointerAtStart) }
    exit(failed == 0 ? 0 : 1)
  }

  /// Written when a run stops before its end: what accessibility shows of the session's own
  /// windows, with nothing of another application, and the report as far as it went.
  static func halted(out: URL) {
    if let flit, flit.process.isRunning {
      var lines: [String] = ["Halted: \(Halt.reason ?? "for a reason not kept")", "The session says: \(flit.notice() ?? "nothing")"]
      for window in flit.windows { dump(window, 0, &lines) }
      let file = flit.out.appending(path: "halted-ax.txt")
      do {
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        note("what the session showed when the run stopped is in \(file.lastPathComponent) of that configuration")
      } catch { note("what the session showed could not be written") }
    }
    try? writeReport(to: out)
  }

  static func writeReport(to out: URL) throws {
    let display = NSScreen.screens.map { "frame \($0.frame) usable \($0.visibleFrame) scale \($0.backingScaleFactor)" }
    let report = Report(displays: display, steps: steps, panels: panels, pictures: pictures, notes: notes)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(report).write(to: out.appending(path: "summary.json"))
  }

  /// True while the screen is locked or no user is at the console.
  static var screenLocked: Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    return (session["CGSSessionScreenIsLocked"] as? Bool ?? false) || !(session["kCGSSessionOnConsoleKey"] as? Bool ?? true)
      || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
  }

  /// Nobody else is typing, no modifier is held, the screen is unlocked, and the fixture is
  /// the frontmost application with the expected key window.
  static func quiet(_ what: String, key window: Int? = nil) throws {
    guard !screenLocked else { try fail("stopped: the screen is locked before \(what)") }
    try watchInput()
    if modifiers() != 0 { try fail("stopped: a modifier key is held before \(what)") }
    if capsLock() != capsLockAtStart { try fail("stopped: caps lock changed before \(what)") }
    guard let documents else { try fail("no document windows") }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == documents.pid else {
      try fail("stopped: the frontmost application is \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none") before \(what)")
    }
    if let flit, NSRunningApplication(processIdentifier: flit.pid)?.isActive == true {
      try fail("stopped: Flit came to the front before \(what)")
    }
    if let window {
      guard let expected = try? documents.element(window), let focused = documents.focused else {
        try fail("stopped: the key window of the application in front is unknown before \(what)")
      }
      guard same(focused, expected) else {
        try fail("stopped: the key window of the application in front is not window \(window) before \(what)")
      }
    }
  }

  static let down: CGKeyCode = 125, up: CGKeyCode = 126, left: CGKeyCode = 123, right: CGKeyCode = 124
  static let `return`: CGKeyCode = 36, escape: CGKeyCode = 53

  static func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) throws {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { try fail("no key event") }
    event.flags = flags
    try Halt.send(event, lettingGo: !down)
    lastOwnEvent = .now
    usleep(25_000)
    trace?(String(format: "key %d %@", code, down ? "down" : "up"))
  }

  /// A key of the launcher's own, posted only once the keyboard focus is its search field.
  static func key(_ code: CGKeyCode, _ what: String) async throws {
    try quiet(what)
    guard let flit else { try fail("no session") }
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    // The panel is given a moment to take the keyboard, then it is read.
    guard try await wait(1.0, { flit.focused }) else {
      let window = axElement(flit.application, kAXFocusedWindowAttribute)
        .map { axString($0, kAXRoleAttribute) + "/" + axString($0, kAXSubroleAttribute) } ?? "none"
      let element = axElement(flit.application, kAXFocusedUIElementAttribute).map { axString($0, kAXRoleAttribute) } ?? "none"
      try fail("stopped: the keyboard focus is not Flit's search field before \(what); panel \(flit.panel != nil), Flit's focused window \(window), its focus \(element), frontmost \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), Flit \(flit.pid), documents \(documents?.pid ?? 0)")
    }
    try await Task.sleep(for: .milliseconds(80))
    try post(code, down: true)
    try post(code, down: false)
  }

  /// A key of the layout panel's own: the keyboard focus is that panel, and the document the
  /// command is about is still the key window of the fixture, with its text as it was.
  static func panelKey(_ code: CGKeyCode, on window: Int, _ what: String) async throws {
    try quiet(what, key: window)
    guard let flit else { try fail("no session") }
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    guard flit.layout != nil else { try fail("stopped: the layout panel is gone before \(what)") }
    guard flit.layoutFocused else {
      try fail("stopped: the keyboard focus is not Flit's layout panel before \(what) (session focus \(flit.observe()?.focus ?? "none"); panel \(rectText(axFrame(flit.layout!.window))))")
    }
    try await Task.sleep(for: .milliseconds(80))
    try post(code, down: true)
    try post(code, down: false)
  }

  /// Moves the pointer without clicking. A parked pointer waits at the left edge of the
  /// screen, over nothing that reacts to it.
  static func park(at point: CGPoint) {
    guard CGPreflightPostEventAccess() else { return }
    guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
    else { return }
    if (try? Halt.send(event)) != nil { lastOwnEvent = .now }
  }
  static var parked: CGPoint {
    let visible = NSScreen.screens.first?.visibleFrame ?? .zero
    return CGPoint(x: visible.minX + 2, y: NSScreen.screens.first!.frame.maxY - visible.midY)
  }

  /// Clicks at a point after reading what is under it: it must belong to the application the
  /// click is for, lie inside the control it aims at, and have no window of another
  /// application in front of it.
  static func click(at point: CGPoint, owner: pid_t, within control: CGRect, key window: Int, _ what: String) async throws {
    try quiet(what, key: window)
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    guard control.contains(point) else { try fail("the point of '\(what)' is not inside its control") }
    var hit: AXUIElement?
    guard
      AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
      let hit
    else { try fail("nothing is under the point of '\(what)'") }
    guard axOwner(hit) == owner else {
      try fail("stopped: the point of '\(what)' is an element of another process (\(axOwner(hit)))")
    }
    let under = axFrame(hit)
    guard control.contains(under) || under.contains(point) else {
      try fail("stopped: what is under '\(what)' is not within its control: \(under) in \(control)")
    }
    let front = inFront(CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: owner)
    guard front.isEmpty else {
      try fail("stopped: a window of another application is in front of '\(what)' (\(front.map { "pid \($0.pid)" }))")
    }
    try await Task.sleep(for: .milliseconds(80))
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
      guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
      else { try fail("no mouse event") }
      event.setIntegerValueField(.mouseEventClickState, value: type == .mouseMoved ? 0 : 1)
      try Halt.send(event, lettingGo: type == .leftMouseUp)
      lastOwnEvent = .now
      usleep(45_000)
    }
  }

  /// A hotkey of the session's own, as the keyboard would send it: the four modifier keys
  /// down, the key down and up, the modifiers up again. Posted only once no modifier is held;
  /// the modifiers are let go whatever happens on the way.
  static let modifierKeys: [(key: CGKeyCode, flag: CGEventFlags, bit: UInt32)] = [
    (56, .maskShift, UInt32(shiftKey)), (58, .maskAlternate, UInt32(optionKey)),
    (59, .maskControl, UInt32(controlKey)), (55, .maskCommand, UInt32(cmdKey)),
  ]
  static var held: CGEventFlags = []
  /// A hotkey of the session: the keys of its modifiers down, the test key down and up, the
  /// modifiers up again. Posted only once no modifier is held; the modifiers are let go
  /// whatever happens on the way.
  static func hotkey(_ bits: UInt32, key window: Int, _ what: String, releaseAfter pause: TimeInterval = 0) async throws {
    try quiet(what, key: window)
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    try await Task.sleep(for: .milliseconds(80))
    let keys = modifierKeys.filter { bits & $0.bit != 0 }
    var flags: CGEventFlags = []
    for key in keys { flags.insert(key.flag) }
    defer {
      // Whatever was posted, nothing stays held.
      var left = flags
      for key in keys.reversed() where held.contains(key.flag) {
        left.remove(key.flag)
        if let event = CGEvent(keyboardEventSource: nil, virtualKey: key.key, keyDown: !left.isEmpty) {
          event.type = .flagsChanged
          event.flags = left
          // Letting go: sent whatever the state of the sending.
          try? Halt.send(event, lettingGo: true)
        }
      }
      held = []
    }
    // The modifiers go as the flags-changed events a keyboard sends for them, not as key
    // events: a key event for a modifier key reaches the active application as well.
    var down: CGEventFlags = []
    func changed(_ key: CGKeyCode, _ flags: CGEventFlags) throws {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: !flags.isEmpty) else {
        try fail("no flags-changed event")
      }
      event.type = .flagsChanged
      event.flags = flags
      try Halt.send(event, lettingGo: flags.isEmpty)
      lastOwnEvent = .now
      usleep(25_000)
      trace?(String(format: "flags 0x%llx", flags.rawValue))
    }
    for key in keys {
      down.insert(key.flag)
      held.insert(key.flag)
      try changed(key.key, down)
    }
    try post(testKey, down: true, flags: flags)
    if pause > 0 { try await Task.sleep(for: .seconds(pause)) }
    try post(testKey, down: false, flags: flags)
    for key in keys.reversed() {
      held.remove(key.flag)
      down.remove(key.flag)
      try changed(key.key, down)
    }
    if !(try await wait(3) { modifiers() == 0 }) { try fail("stopped: a modifier is still held after '\(what)'") }
  }

  /// The frame of a window once it has stopped changing.
  static func settled(_ element: AXUIElement) async -> CGRect {
    var last = axFrame(element), stable = 0
    for _ in 0..<50 {
      try? await Task.sleep(for: .milliseconds(80))
      let now = axFrame(element)
      stable = now == last ? stable + 1 : 0
      last = now
      if stable >= 3 { break }
    }
    return last
  }

  static var screens: [ScreenArea] {
    let primary = NSScreen.screens.first!
    return NSScreen.screens.map {
      ScreenArea.fromAppKit(frame: $0.frame, visible: $0.visibleFrame, primaryTop: primary.frame.maxY)
    }
  }
  static func frames() -> [Int: CGRect] { (documents?.open ?? [:]).mapValues(axFrame) }

  // The scenarios follow, and the run.
}

extension LayoutHarness {
  // MARK: Opening things

  enum Route: String { case launcher, hotkey }

  /// Opens the launcher, moves the selection to a row with the arrow keys and leaves it there.
  /// Before every key the fixture is the frontmost application with the expected key window,
  /// and the keyboard focus is the search field of Flit's own panel. Titles the arrows pass
  /// are not written down: among them are the names of applications in use.
  static func selectLauncherRow(_ title: String, on window: Int) async throws {
    guard let flit else { try fail("no session") }
    try quiet("opening the launcher for '\(title)'", key: window)
    guard flit.panel == nil else { try fail("the launcher is open before '\(title)'") }
    try flit.pressStatusItem("打开启动器")
    guard try await wait(8, { flit.focused }) else { try fail("the launcher did not open with its search field focused") }
    try quiet("the launcher is open")
    var passed = 0
    var row: Flit.Row?
    for _ in 0..<120 {
      try quiet("an arrow to '\(title)'", key: window)
      guard flit.focused else { try fail("the keyboard focus left the search field on the way to '\(title)'") }
      guard let current = flit.selectedRow() else { try fail("no selected row on the way to '\(title)'") }
      if current.title == title { row = current; break }
      let rows = flit.rows()
      guard let index = rows.firstIndex(where: { $0.title == title }) else {
        // Not laid out yet: go on down until it shows or the list ends.
        if let last = rows.last, same(last.element, current.element) {
          try fail("'\(title)' is not in the list of \(rows.count) rows")
        }
        try await key(down, "an arrow to '\(title)'")
        passed += 1
        try await Task.sleep(for: .milliseconds(60))
        continue
      }
      let here = rows.firstIndex(where: { same($0.element, current.element) }) ?? index
      if here == index { try fail("the selection stays on another row instead of '\(title)'") }
      try await key(index > here ? down : up, "an arrow to '\(title)'")
      passed += 1
      try await Task.sleep(for: .milliseconds(60))
    }
    guard let row, row.title == title, let panel = flit.panel else { try fail("the selection is not on '\(title)'") }
    // The row is laid out inside Flit's panel, and nothing else covers it.
    let panelFrame = axFrame(panel)
    guard axOwner(row.element) == flit.pid, panelFrame.contains(row.frame), row.frame.height > 20 else {
      try fail("'\(title)' is not a row laid out in Flit's panel: \(row.frame) in \(panelFrame)")
    }
    note("\(passed) arrows took the selection to '\(title)'")
  }

  /// Runs a command of the launcher's list on a document, the way a user does, and holds the
  /// product to what the model says of it.
  static func command(_ window: Int, _ command: WindowCommand, scenario: String) async throws {
    guard let flit, let layout, let documents, let title = titles[command] else { try fail("no session") }
    try await documents.front(window)
    let element = try documents.element(window)
    let before = frames()
    let plan = layout.plan(window, command, frames: before)
    let written = try await whatWasWritten()
    try await selectLauncherRow(title, on: window)
    try quiet("Return on '\(title)'", key: window)
    guard flit.focused, flit.selectedRow()?.title == title else { try fail("the selection left '\(title)'") }
    try await key(`return`, "Return on '\(title)'")
    guard try await wait(5, { flit.panel == nil }) else { try fail("the launcher did not close after '\(title)'") }
    let actual = await settled(element)
    try await Task.sleep(for: .milliseconds(200))
    let notice = flit.notice()
    let after = frames()
    let partner = plan.partner.flatMap { after[$0] }
    let othersMoved = after.contains { $0.key != window && $0.key != plan.partner && $0.value != before[$0.key] }
    let passes = actual == plan.expected && (notice != nil) == plan.notice
      && (plan.saying == nil || notice == plan.saying)
      && (plan.partner == nil || partner == plan.partnerFrame) && !othersMoved
    _ = try await bystanders(apartFrom: [window, plan.partner], since: written, "the command \(letters[window]) \(command): the windows outside it")
    steps.append(Step(
      scenario: scenario, action: "\(letters[window]) \(command)", before: named(before),
      requested: text(plan.requested), expected: text(plan.expected), expectedPartner: text(plan.partnerFrame),
      noticeExpected: plan.notice, actual: text(actual), partner: partner.map(text), othersMoved: othersMoved,
      notice: notice, passes: passes))
    print("STEP \(config!.name)/\(scenario) \(letters[window]) \(command), \(plan.text): requested \(text(plan.requested)) expected \(text(plan.expected))\(plan.partnerFrame.map { " and \(letters[plan.partner!]) \($0)" } ?? "") actual \(text(actual))\(partner.map { ", \(letters[plan.partner!]) \(text($0))" } ?? "")\(notice.map { ", notice '\($0)'" } ?? "") \(passes ? "matches" : "DIFFERS")")
    if passes { ok("\(config!.name)/\(scenario): \(letters[window]) \(command), \(plan.text), at \(text(actual))") }
    else {
      bad("\(config!.name)/\(scenario) \(letters[window]) \(command): expected \(text(plan.expected)) (\(plan.text), notice \(plan.notice ? "expected" : "none")), actual \(text(actual)), notice \(notice ?? "none")\(plan.saying.flatMap { " (expected '\($0)')" } ?? "")\(othersMoved ? ", another window moved: \(after.filter { $0.key != window && $0.key != plan.partner && $0.value != before[$0.key] }.map { "\(letters[$0.key]) \(text($0.value))" })" : "")")
    }
  }

  // MARK: The panel

  static func control(_ identifier: String) -> (element: AXUIElement, frame: CGRect)? {
    guard let (window, _) = flit?.layout else { return nil }
    return axAll(window, role: "AXButton").first { axIdentifier($0) == identifier }.map { ($0, axFrame($0)) }
  }

  /// Opens the split layout panel for a document, through the launcher's list or its hotkey,
  /// and reads it as first seen and once its list has arrived. No window moves: the frames of
  /// the documents are the same after the panel is up as before.
  static func openPanel(on window: Int, via route: Route = .launcher, scenario: String) async throws -> (first: Observation?, final: Observation?) {
    guard let flit, let documents else { try fail("no session") }
    let before = frames()
    try await documents.front(window)
    park(at: parked)
    try await Task.sleep(for: .milliseconds(120))
    switch route {
    case .launcher:
      try await selectLauncherRow(layoutTitle, on: window)
      try quiet("Return on '\(layoutTitle)'", key: window)
      guard flit.focused, flit.selectedRow()?.title == layoutTitle else { try fail("the selection left '\(layoutTitle)'") }
      try await key(`return`, "Return on '\(layoutTitle)'")
    case .hotkey:
      try await hotkey(layoutModifiers, key: window, "the hotkey of the layout command")
    }
    var first: Observation?
    guard try await wait(8, {
      if first == nil { first = flit.observe() }
      return first != nil
    }) else {
      let shown = flit.windows.map { axString($0, kAXRoleAttribute) + "/" + axString($0, kAXSubroleAttribute) + "/" + axString($0, kAXTitleAttribute) }
      let notice = flit.notice()
      try fail("the layout panel did not open by \(route): Flit shows \(shown)\(notice.map { ", says '\($0)'" } ?? ""); frontmost \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), Flit active \(NSRunningApplication(processIdentifier: flit.pid)?.isActive == true)")
    }
    guard try await wait(8, { !(flit.observe()?.searching ?? true) }) else {
      try fail("the list of the layout panel was still being read after 8 seconds")
    }
    try await Task.sleep(for: .milliseconds(300))
    let final = flit.observe()
    let now = frames()
    let moved = now.contains { $0.value != before[$0.key] }
    if moved { bad("\(config!.name)/\(scenario): opening the panel moved \(now.filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) to \(text($0.value))" })") }
    else { ok("\(config!.name)/\(scenario): the panel opened over \(letters[window]) by \(route.rawValue) and no window moved") }
    return (first, final)
  }

  /// What the panel has to be in every state: one size from before its list arrives to after,
  /// its buttons inside it, on the screen, uncovered and drawn in their own color, the rows of
  /// the documents listed and the rows of other applications left unnamed, and the keyboard
  /// its own while the document stays the key window of the fixture.
  static func checkPanel(
    _ seen: (first: Observation?, final: Observation?), scenario: String, via route: Route, on window: Int,
    documentsRows: Int? = nil
  ) async throws {
    guard let final = seen.final, let flit, let documents else { try fail("no panel to read") }
    let label = "\(config!.name)/\(scenario)"
    let first = seen.first
    if let first {
      if first.frame == final.frame { ok("\(label): the panel is \(rectText(final.frame)) as first seen\(first.searching ? ", while its list was still being read" : "") and after the list arrived") }
      else { bad("\(label): the panel was \(rectText(first.frame)) as first seen and \(rectText(final.frame)) after its list arrived") }
    }
    note("\(label): first seen\(first?.searching == true ? " with the list still being read" : " with the list already there")\(first.map { ", focus \($0.focus ?? "none")" } ?? "")")
    var inside = true, onScreen = true, uncovered = true, drawn = true
    for (name, rect) in [("Apply", final.apply), ("Cancel", final.cancel)] {
      guard let rect else { bad("\(label): no \(name) button in the panel"); inside = false; continue }
      if !final.frame.contains(rect) { bad("\(label): the \(name) button \(rectText(rect)) is outside the panel \(rectText(final.frame))"); inside = false }
      let visible = screens[0].visible
      if !visible.contains(rect) { bad("\(label): the \(name) button \(rectText(rect)) is outside the screen \(visible)"); onScreen = false }
      let front = inFront(rect, of: flit.pid)
      if !front.isEmpty { bad("\(label): \(front.map { "pid \($0.pid)" }) is in front of the \(name) button"); uncovered = false }
    }
    // The Apply button, as drawn on the screen: the accent color of the appearance.
    if let apply = final.apply, uncovered {
      let file = FileManager.default.temporaryDirectory.appending(path: "flit-layout-apply-" + UUID().uuidString + ".png")
      if (try? shoot(rect: apply.insetBy(dx: 6, dy: 6), to: file)) != nil, let raster = try? Raster(file) {
        let mean = raster.mean()
        let accent = mean.blue > mean.red + 40 && mean.blue > mean.green
        note(String(format: "%@: the Apply button on screen is (%.0f, %.0f, %.0f) red, green, blue", label, mean.red, mean.green, mean.blue))
        if !accent { bad("\(label): the Apply button is not drawn in the accent color: (\(Int(mean.red)), \(Int(mean.green)), \(Int(mean.blue)))"); drawn = false }
      }
      try? FileManager.default.removeItem(at: file)
    }
    if inside { ok("\(label): Apply at \(final.apply.map(rectText) ?? "?") and Cancel at \(final.cancel.map(rectText) ?? "?") are inside the panel") }
    if onScreen { ok("\(label): both buttons are on the screen") }
    if uncovered { ok("\(label): no window of another application is in front of a button") }
    // The rows: one for each other document, the rest of other applications and not named. A
    // list longer than it is tall shows its rows at once and arrows to move it: the documents
    // out of view are reached by those, which the scenario of the long list tries.
    let mine = documents.scoped.filter { $0 != window }.compactMap { documents.windowNumber($0) }
    let listed = final.rows.filter { mine.contains($0.window) }
    let others = final.rows.count - listed.count
    let scrolls = final.pagers
    if !scrolls, listed.count == mine.count {
      ok("\(label): the list holds \(mine.count) row\(mine.count == 1 ? "" : "s") of the documents\(others == 0 ? "" : " and \(others) of other applications"), shown \(final.rows.count)")
    } else if scrolls, !listed.isEmpty, listed.count <= listRowsAtOnce - 1 {
      ok("\(label): the list shows \(final.rows.count) rows at once, \(listed.count) of the documents\(others == 0 ? "" : " and \(others) of other applications"), with arrows for the other \(mine.count - listed.count)")
    } else { bad("\(label): \(listed.count) of \(mine.count) other documents are in the list\(scrolls ? ", with arrows" : "")") }
    if let documentsRows, listed.count != (scrolls ? min(documentsRows, listRowsAtOnce - 1) : documentsRows) {
      bad("\(label): \(listed.count) rows of documents, \(documentsRows) expected")
    }
    // Every control says what it is, and has a name of its own: a row is named by its window.
    let buttons = axAll(flit.layout!.window, role: "AXButton")
    let named = buttons.allSatisfy { ![axString($0, kAXDescriptionAttribute), axString($0, kAXTitleAttribute)].allSatisfy(\.isEmpty) }
    if named { ok("\(label): every button of the panel has a label for accessibility") } else { bad("\(label): a button of the panel has no label for accessibility") }
    let identifiers = buttons.map(axIdentifier)
    let shared = Set(identifiers.filter { identifier in !identifier.isEmpty && identifiers.filter { $0 == identifier }.count > 1 })
    if identifiers.contains("") { bad("\(label): \(identifiers.filter { $0.isEmpty }.count) buttons of the panel have no identifier") }
    if !shared.isEmpty { bad("\(label): \(shared.sorted()) is the identifier of more than one button, so a row cannot be told from another") }
    let missing = listed.filter { !identifiers.contains("layout.other.\($0.window)") }
    if missing.isEmpty { ok("\(label): every row of a document is named by its window") }
    else { bad("\(label): \(missing.count) rows of documents are not named by their window (identifiers: \(Set(identifiers).sorted()))") }
    if identifiers.contains("layout.apply"), identifiers.contains("layout.cancel"), shared.isEmpty, !identifiers.contains("") {
      ok("\(label): every button of the panel has an identifier of its own")
    }
    // The keyboard is the panel's; the document is still the key window of the fixture in front.
    var panelKey = false
    if flit.layoutFocused, quietWorks() { panelKey = true; ok("\(label): the keyboard focus is the layout panel, the application in front has \(letters[window]) as its key window") }
    else { bad("\(label): the keyboard focus is not the layout panel (session focus \(axElement(flit.application, kAXFocusedWindowAttribute).map { rectText(axFrame($0)) } ?? "none"), panel \(rectText(final.frame))\(quietWorks() ? "" : ", or the fixture is not in front with its key window"))") }
    panels.append(PanelSeen(
      config: config!.name, scenario: scenario, via: route.rawValue, first: first, final: final,
      applyInside: final.apply.map { final.frame.contains($0) }, cancelInside: final.cancel.map { final.frame.contains($0) },
      applyOnScreen: final.apply.map { screens[0].visible.contains($0) }, cancelOnScreen: final.cancel.map { screens[0].visible.contains($0) },
      applyCoveredBy: final.apply.map { inFront($0, of: flit.pid).count }, cancelCoveredBy: final.cancel.map { inFront($0, of: flit.pid).count },
      otherApplications: others, panelKey: panelKey, pictures: [], passes: inside && onScreen && uncovered && drawn && listed.count == mine.count && named && panelKey))
  }
  static func quietWorks() -> Bool { (try? quiet("reading the panel")) != nil }

  /// A picture of the panel's window, with the rows of other applications covered.
  static func panelPicture(_ name: String, scenario: String) async throws {
    guard let flit, let seen = flit.observe(), let documents else { return }
    guard let on = onScreen().first(where: { $0.pid == flit.pid && $0.frame.isNear(seen.frame) }) else {
      note("\(config!.name)/\(scenario): the panel is not on screen for a picture"); return
    }
    let file = "\(name).png"
    try shoot(id: on.id, to: flit.out.appending(path: file))
    let mine = documents.scoped.compactMap { documents.windowNumber($0) }
    let others = seen.rows.filter { !mine.contains($0.window) }
    if !others.isEmpty {
      let url = flit.out.appending(path: file)
      let raster = try Raster(url)
      // The picture has the shadow of the panel around it: the panel starts further in.
      let margin = raster.beyond
      let covered = others.map {
        CGRect(
          x: $0.frame.minX - seen.frame.minX + margin.left - 2, y: $0.frame.minY - seen.frame.minY + margin.top,
          width: $0.frame.width + 4, height: $0.frame.height)
      }
      try raster.covered(covered, inFile: url)
      // Read back: nothing of the rows may be left showing, so the cover reaches past each row.
      let again = try Raster(url)
      var showing: [String] = []
      for rect in covered {
        let mean = again.mean(over: rect)
        if abs(mean.red - 209) > 6 || abs(mean.green - 209) > 6 || abs(mean.blue - 214) > 6 { showing.append(rectText(rect)) }
      }
      if showing.isEmpty { note("\(config!.name)/\(scenario): \(others.count) rows of other applications covered in \(file)") }
      else { bad("\(config!.name)/\(scenario): rows of other applications are not all covered in \(file): \(showing)") }
    }
    pictures.append("\(config!.name)/\(file)")
    note("\(config!.name)/\(scenario): picture \(file)")
  }

  // MARK: Keys, clicks and the text behind

  static var probes: [Int: (text: String, insertion: String)] = [:]
  static func takeProbes() async throws {
    probes = [:]
    guard let documents else { return }
    for index in 0..<documents.count where config?.editable[index] == 1 && documents.open[index] != nil {
      let probe = try await documents.probe(index)
      probes[index] = (probe.text, probe.insertion)
    }
  }
  /// The text of each editable document is as it was, and its insertion point where it was.
  @discardableResult
  static func probesIntact(_ what: String) async throws -> Bool {
    guard let documents else { return false }
    var intact = true
    for (index, before) in probes.sorted(by: { $0.key < $1.key }) {
      guard documents.open[index] != nil else { continue }
      let now = try await documents.probe(index)
      if now.text != before.text {
        bad("\(what): keys reached the text of \(letters[index]) (\(now.text.count) characters, \(before.text.count) before)"); intact = false
      } else if now.insertion != before.insertion {
        bad("\(what): the insertion point of \(letters[index]) moved from \(before.insertion) to \(now.insertion)"); intact = false
      }
    }
    if intact, !probes.isEmpty {
      let names = probes.keys.sorted().map { letters[$0] }
      let text = names.count == 1 ? "the text of \(names[0]) and its insertion point" : "the text of \(names.dropLast().joined(separator: ", ")) and \(names.last!) and their insertion points"
      ok("\(what): \(text) are as they were")
    }
    return intact
  }

  /// A key of the layout panel's own, then a moment, then that no document moved.
  static func press(_ code: CGKeyCode, on window: Int, _ what: String, still before: [Int: CGRect]? = nil) async throws {
    try await panelKey(code, on: window, what)
    try await Task.sleep(for: .milliseconds(90))
    if let before {
      let now = frames()
      if now.contains(where: { $0.value != before[$0.key] }) {
        bad("\(config!.name): '\(what)' moved \(now.filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) to \(text($0.value))" })")
      }
    }
  }

  static func click(_ identifier: String, on window: Int, _ what: String) async throws {
    guard let target = control(identifier) else { try fail("no control '\(identifier)' in the panel") }
    try await click(
      at: CGPoint(x: target.frame.midX, y: target.frame.midY), owner: flit!.pid, within: target.frame, key: window,
      "clicking \(what)")
    try await Task.sleep(for: .milliseconds(160))
  }

  /// Leaves the panel by a key, by its Cancel button or by a click on a document, and holds
  /// that nothing moved and the text behind is as it was.
  static func dismiss(_ how: String, on window: Int, scenario: String, still before: [Int: CGRect]) async throws {
    guard let flit, let documents else { try fail("no session") }
    let label = "\(config!.name)/\(scenario)"
    switch how {
    case "Escape": try await press(escape, on: window, "Escape")
    case "Cancel": try await click("layout.cancel", on: window, "the Cancel button")
    case "document":
      // The title bar of another document, at a point that nothing covers: not the document
      // the command is about, not a window of another application. Windows of real
      // applications stand where the windows of other applications may cover them: each of
      // the others is tried, and Escape closes the panel when none can be.
      let targets = (config!.real ? [1, 2, 0] : [window == 0 ? 1 : 0]).filter { $0 != window }
      var placed = false
      for target in targets {
        guard let other = documents.open[target] else { continue }
        let bar = axFrame(other)
        var x = bar.minX + 180
        while x < bar.maxX - 16, !placed {
          let point = CGPoint(x: x, y: bar.minY + 12)
          if (try? aim(point, at: other)) == true {
            try await click(at: point, owner: axOwner(other), within: bar, key: window, "clicking the title bar of \(letters[target])")
            placed = true
          }
          x += 24
        }
        if placed { break }
      }
      if !placed, config!.real {
        note("\(label): no title bar of another window is uncovered; Escape closes the panel instead")
        try await press(escape, on: window, "Escape")
      } else if !placed { try fail("no point of the title bar of another document is uncovered") }
      try await Task.sleep(for: .milliseconds(160))
    default: try fail("no way to leave the panel named '\(how)'")
    }
    guard try await wait(5, { flit.layout == nil }) else { try fail("the layout panel did not close after \(how)") }
    let now = frames()
    if now == before { ok("\(label): \(how) closed the panel and no window moved") }
    else { bad("\(label): \(how) closed the panel but \(now.filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) went to \(text($0.value))" })") }
    _ = try await probesIntact("\(label): \(how)")
    if flit.panel != nil { bad("\(label): the launcher is showing after \(how)") }
  }

  /// Makes the panel's choice with its keys: the share, the side, and the window for the other
  /// side or none. The panel is read after every key.
  static func choose(on window: Int, side: WindowCommand, share: Int, other: Int?) async throws -> Observation? {
    guard let flit, let documents else { try fail("no session") }
    let still = frames()
    func state() -> Observation? { flit.observe() }
    func check(_ what: String, _ holds: (Observation) -> Bool) async throws {
      // The panel is given a moment to show the change, then read.
      if try await !wait(1.0, { state().map(holds) == true }) {
        guard let seen = state() else { try fail("the panel is gone after \(what)") }
        bad("\(config!.name): after \(what) the panel shows share \(seen.shares), side \(seen.side ?? "none"), other \(seen.other ?? "none"); focus \(seen.focus ?? "none")")
      }
    }
    let start = state()?.shares.first ?? 50
    let from = shares.firstIndex(of: start) ?? 3
    let to = shares.firstIndex(of: share) ?? 3
    let forward = (to - from + shares.count) % shares.count
    if forward <= shares.count - forward {
      for step in 1...max(1, forward) where forward > 0 {
        try await press(right, on: window, "→ to a share of \(shares[(from + step) % shares.count])", still: still)
        try await check("→ to \(shares[(from + step) % shares.count])") { $0.shares == [shares[(from + step) % shares.count]] }
      }
    } else {
      for step in 1...(shares.count - forward) {
        try await press(left, on: window, "← to a share of \(shares[(from - step + shares.count * 2) % shares.count])", still: still)
        try await check("← to \(shares[(from - step + shares.count * 2) % shares.count])") { $0.shares == [shares[(from - step + shares.count * 2) % shares.count]] }
      }
    }
    try await press(down, on: window, "↓ to the side", still: still)
    try await press(side == .left ? left : right, on: window, side == .left ? "← for the left side" : "→ for the right side", still: still)
    try await check("the side") { $0.side == (side == .left ? "left" : "right") }
    try await press(down, on: window, "↓ past 'keep'", still: still)
    try await check("↓ past 'keep'") { $0.other == "keep" }
    if let other {
      guard let number = documents.windowNumber(other) else { try fail("no window number for document \(other)") }
      var seen = state()
      for _ in 0..<(documents.count + 12) {
        seen = state()
        if seen?.other == String(number) { break }
        try await press(down, on: window, "↓ along the list", still: still)
      }
      seen = state()
      guard seen?.other == String(number) else {
        try fail("the row of \(letters[other]) (window \(number)) was not reached by the arrows: other \(seen?.other ?? "none"), rows \(seen?.rows.map { mine($0.window) ? "document" : "application" } ?? [])")
      }
      ok("\(config!.name): the arrows took the choice to \(letters[other])")
    }
    _ = try await probesIntact("\(config!.name): after the arrows")
    return state()
  }
  static func mine(_ number: Int) -> Bool {
    (documents?.open.keys.compactMap { documents?.windowNumber($0) } ?? []).contains(number)
  }

  /// Notes the windows of the run as they are open now, by their numbers in the window server:
  /// the only windows a Return that may apply is let at.
  static func noteWindows() {
    guard let documents else { return }
    for index in documents.scoped.sorted() where documents.open[index] != nil {
      if let number = documents.windowNumber(index) { scope.saw(window: CGWindowID(number)) }
    }
  }

  /// Whether the panel could apply what it shows now: its Apply button is enabled. A button
  /// that cannot be read counts as one that could.
  static var applyEnabled: Bool { control("layout.apply").map { axBool($0.element, kAXEnabledAttribute) } ?? true }

  /// Whether the window the panel has chosen for the other side is one the run started, or
  /// none. Any other, and the panel is left by Escape and the run stops: Return is not let at
  /// it, whatever the run meant to choose before.
  static func otherOfTheRun(on window: Int, before what: String) async throws {
    guard let flit, let other = flit.observe()?.other else { try fail("stopped: the panel cannot be read before \(what)") }
    if other != "keep", number(other).map({ !scope.holds(window: $0) }) ?? true {
      try await press(escape, on: window, "Escape: the other side is chosen for a window the run did not start")
      _ = try await wait(5, { flit.layout == nil })
      try fail("stopped: before \(what) the other side is chosen for '\(other)', not a window of the run; Escape was pressed and Return is not")
    }
  }

  /// The number in the identifier of a row of the panel, where the identifier is one.
  static func number(_ identifier: String) -> CGWindowID? { UInt32(identifier) }

  /// Makes the panel's choice with the pointer and confirms it, and holds the product to the
  /// model for where the windows end.
  static func apply(
    side: WindowCommand, share: Int, other: Int?, scenario: String, via route: Route = .launcher, by: Way = .keys,
    on window: Int = 0
  ) async throws {
    guard let flit, let layout, let documents else { try fail("no session") }
    let label = "\(config!.name)/\(scenario)"
    let before = frames()
    let written = try await whatWasWritten()
    let seen = try await openPanel(on: window, via: route, scenario: scenario)
    try await checkPanel(seen, scenario: scenario, via: route, on: window)
    try await takeProbes()
    let chosen = by == .keys
      ? try await choose(on: window, side: side, share: share, other: other)
      : try await chooseByPointer(on: window, side: side, share: share, other: other)
    guard let chosen else { try fail("no panel") }
    // With no window asked for the other side, the panel keeps its first choice, to leave it.
    let askedOther = other.flatMap { documents.windowNumber($0) }.map { String($0) } ?? "keep"
    if chosen.shares != [share] || chosen.side != (side == .left ? "left" : "right") || chosen.other != askedOther {
      bad("\(label): before Return the panel shows share \(chosen.shares), side \(chosen.side ?? "none"), other \(chosen.other ?? "none"); asked were \(share), \(side), \(other.map { letters[$0] } ?? "none")")
      // The panel would move what the run did not ask for. It is left by Escape, and nothing is applied.
      try await press(escape, on: window, "Escape: the choice is not what was asked")
      guard try await wait(5, { flit.layout == nil }) else { try fail("the layout panel did not close after Escape") }
      try fail("stopped: before \(by == .keys ? "Return" : "Apply") the panel shows share \(chosen.shares), side \(chosen.side ?? "none"), other \(chosen.other ?? "none"); asked were \(share), \(side), \(other.map { letters[$0] } ?? "none"); Escape was pressed and \(by == .keys ? "Return" : "Apply") is not")
    }
    // Nothing is applied to a window the run did not start: the window for the other side is
    // read once more, by its number, before the key that applies.
    noteWindows()
    try await otherOfTheRun(on: window, before: by == .keys ? "Return" : "Apply")
    if by == .keys { try await press(`return`, on: window, "Return") }
    else { try await click("layout.apply", on: window, "the Apply button") }
    guard try await wait(6, { flit.layout == nil }) else { try fail("the layout panel did not close after \(by == .keys ? "Return" : "Apply")") }
    let plan = layout.panel(window, side: side, share: share, chosen: other, frames: before)
    for (_, element) in documents.open { _ = await settled(element) }
    let after = frames()
    let notice = flit.notice()
    let partner = plan.partner.flatMap { after[$0] }
    let othersMoved = after.contains { $0.key != window && $0.key != plan.partner && $0.value != before[$0.key] }
    _ = try await bystanders(apartFrom: [window, other], since: written, "the split page over \(letters[window]): the windows outside it and its choice")
    let stays = plan.text == "the chosen window already in place" && plan.partner.map { after[$0] != before[$0] } == true
    let passes = after[window] == plan.expected && (notice != nil) == plan.notice
      && (plan.saying == nil || notice == plan.saying)
      && (plan.partnerFrame == nil || partner == plan.partnerFrame) && !othersMoved && !stays
    steps.append(Step(
      scenario: scenario, action: "panel \(share):\(100 - share) \(side == .left ? "left" : "right"), other \(other.map { letters[$0] } ?? "kept")",
      before: named(before), requested: text(plan.requested), expected: text(plan.expected),
      expectedPartner: text(plan.partnerFrame), noticeExpected: plan.notice, actual: text(after[window]),
      partner: partner.map(text), othersMoved: othersMoved, notice: notice, passes: passes))
    print("STEP \(label) \(letters[window]) share \(share) on the \(side == .left ? "left" : "right"), other \(other.map { letters[$0] } ?? "kept"), \(plan.text): requested \(text(plan.requested)) expected \(text(plan.expected))\(plan.partnerFrame.map { " and \(letters[plan.partner!]) \($0)" } ?? "") actual \(text(after[window]))\(partner.map { ", \(letters[plan.partner!]) \(text($0))" } ?? "")\(notice.map { ", notice '\($0)'" } ?? "") \(passes ? "matches" : "DIFFERS")")
    if passes { ok("\(label): \(letters[window]) at \(text(after[window]))\(partner.map { ", \(letters[plan.partner!]) at \(text($0))" } ?? ""), \(plan.text)") }
    else {
      bad("\(label): expected \(letters[window]) at \(text(plan.expected)) (\(plan.text), notice \(plan.notice ? "expected" : "none")), actual \(text(after[window])), notice \(notice ?? "none")\(plan.saying.flatMap { " (expected '\($0)')" } ?? "")\(partner.map { ", \(letters[plan.partner!]) at \(text($0)) expected \(text(plan.partnerFrame))" } ?? "")\(othersMoved ? ", another window moved" : "")\(stays ? ", the chosen window in place was moved" : "")")
    }
    _ = try await probesIntact("\(label): after Return")
  }

  /// The launcher works again once the panel is gone: opened from its menu, and by its hotkey.
  static func launcherWorksAgain(scenario: String, on window: Int) async throws {
    guard let flit else { try fail("no session") }
    let label = "\(config!.name)/\(scenario)"
    try await documents!.front(window)
    let before = frames()
    try quiet("opening the launcher from its menu", key: window)
    try flit.pressStatusItem("打开启动器")
    guard try await wait(8, { flit.focused }) else { try fail("the launcher did not open from its menu after the panel") }
    try await key(escape, "Escape in the launcher")
    guard try await wait(5, { flit.panel == nil }) else { try fail("the launcher did not close") }
    ok("\(label): the launcher opens from its menu after the panel and closes with Escape")
    try await hotkey(launcherModifiers, key: window, "the launcher hotkey")
    guard try await wait(8, { flit.focused }) else { try fail("the launcher did not open by its hotkey after the panel") }
    try await key(escape, "Escape in the launcher")
    guard try await wait(5, { flit.panel == nil }) else { try fail("the launcher did not close after its hotkey") }
    if frames() == before { ok("\(label): the launcher opens by its hotkey after the panel, and no window moved") }
    else { bad("\(label): windows moved while the launcher opened by its hotkey") }
  }
}

extension LayoutHarness {
  // MARK: Scenarios

  static var starts: [Int: CGRect] = [:]
  /// Whether a click at a point would land on that window: what is under it belongs to the
  /// fixture and is that window or part of it, and no window of another application is in front.
  static func aim(_ point: CGPoint, at window: AXUIElement) throws -> Bool {
    // The process of the window itself: the run may have several.
    let owner = axOwner(window)
    var hit: AXUIElement?
    guard
      AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
      let hit, axOwner(hit) == owner
    else { return false }
    var element: AXUIElement? = hit
    for _ in 0..<12 where !(same(element, window)) { element = element.flatMap { axElement($0, kAXParentAttribute) } }
    guard same(element, window) else { return false }
    return inFront(CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: owner).isEmpty
  }
  /// The frames of the documents for the record, by letter.
  static func named(_ frames: [Int: CGRect]) -> [String: String] {
    frames.reduce(into: [:]) { $0[letters[$1.key]] = text($1.value) }
  }
  static let knownTexts = [
    "分屏布局", "比例", "当前窗口放在", "另一侧的窗口", "↑↓", "回车应用", "正在查找", "这一屏的当前桌面上没有其他可调整的窗口",
    "不改动另一侧", "应用", "取消",
  ]

  static func scenario(_ name: String) async throws {
    switch name {
    case "basics", "dark-basics": try await basics(name)
    case "fill-40-60-left": try await fill(.left, 40, scenario: name)
    case "fill-40-60-right": try await fill(.right, 40, scenario: name)
    case "fill-30-70-left": try await fill(.left, 30, scenario: name)
    case "fill-30-70-right": try await fill(.right, 30, scenario: name)
    case "mirror-60-40-right": try await fill(.right, 60, scenario: name)
    case "mirror-70-30-left": try await fill(.left, 70, scenario: name)
    case "dark-fill-40-60-left": try await fill(.left, 40, scenario: name)
    case "fill-by-pointer": try await fill(.left, 40, scenario: name, by: .pointer)
    case "keep-other": try await keepOther(name)
    case "keep-then-unlink": try await keepThenUnlink(name)
    case "chosen-minimized": try await chosenGone("minimized", name)
    case "chosen-closed": try await chosenGone("closed", name)
    case "in-place": try await inPlace(name)
    case "hotkeys": try await hotkeys(name)
    case "long-list": try await longList(name)
    case "yield-b-700": try await fill(.left, 70, scenario: name)
    case "yield-a-700": try await fill(.right, 30, scenario: name)
    case "crowded": try await crowded(name)
    case "real-minimum": try await realMinimum(name)
    case "real-same-name": try await realSameName(name)
    case "real-restart": try await realRestart(name)
    case "real-hotkeys": try await hotkeys(name)
    case "hotkey-watch": try await hotkeyWatch(name)
    case "hotkey-watch-chrome": try await hotkeyWatch(name, on: 1)
    case "real-fill": try await fill(.left, 40, scenario: name)
    case "snap-off": try await snapOff(name)
    case "snap-edges": try await snapEdges(name)
    case "snap-away": try await snapAway(name)
    case "snap-escape": try await snapEscape(name)
    case "snap-resize": try await snapResize(name)
    case "snap-text": try await snapText(name)
    case "snap-setting": try await snapSetting(name)
    case "settings-dump": try await settingsDump(name)
    case "real-snap": try await realSnap(name)
    case "preset-save", "preset-save-again": try await presetSave(name)
    case "preset-place": try await presetPlace(name)
    case "preset-restore": try await presetRestore(name)
    case "preset-restart": try await presetRestart(name)
    case "preset-rollback": try await presetRollback(name)
    case "preset-missing": try await presetMissing(name)
    case "preset-delete": try await presetDelete(name)
    case "preset-settings": try await presetSettings(name)
    case "real-presets": try await realPresets(name)
    case "preset-save-three": try await presetSaveThree(name)
    case "preset-place-three": try await presetPlaceThree(name)
    case "preset-restore-three": try await presetRestoreThree(name)
    case "stand-save", "stand-place", "stand-restore", "stand-gone", "stand-rollback", "stand-same-process",
      "stand-only-stranger", "stand-restart", "stand-delete", "stand-snap":
      try await standIn(name)
    case "empty-panel", "empty-command", "empty-restore", "empty-presets", "empty-snap": try await namedNobody(name)
    default: try fail("no scenario \(name)")
    }
  }

  /// The panel as it opens and while nothing is confirmed: its size, its buttons, the keys it
  /// takes and those it leaves alone, the pointer on it, and three ways out that move nothing.
  static func basics(_ scenario: String) async throws {
    guard let flit, let documents, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let before = frames()
    let seen = try await openPanel(on: 0, scenario: scenario)
    try await checkPanel(seen, scenario: scenario, via: .launcher, on: 0)
    try await takeProbes()
    // The panel is drawn in the appearance the session was asked for.
    if let frame = seen.final?.frame {
      let file = FileManager.default.temporaryDirectory.appending(path: "flit-layout-corner-" + UUID().uuidString + ".png")
      let corner = CGRect(x: frame.minX + 40, y: frame.minY + 5, width: 24, height: 7)
      if (try? shoot(rect: corner, to: file)) != nil, let raster = try? Raster(file) {
        let mean = raster.mean()
        let level = (mean.red + mean.green + mean.blue) / 3
        let dark = config.appearance == "NSAppearanceNameDarkAqua"
        note(String(format: "%@: the background of the panel on screen is (%.0f, %.0f, %.0f)", label, mean.red, mean.green, mean.blue))
        if dark ? level < 90 : level > 180 { ok("\(label): the panel is drawn in the \(dark ? "dark" : "light") appearance") }
        else { bad("\(label): the panel's background is level \(Int(level)), not \(dark ? "dark" : "light")") }
      }
      try? FileManager.default.removeItem(at: file)
    }
    try await panelPicture("panel-open", scenario: scenario)
    // Letters are not the panel's: they go nowhere, not into the document behind it.
    for (code, letter) in [(CGKeyCode(3), "f"), (37, "l"), (34, "i"), (17, "t")] {
      try await press(code, on: 0, "the letter '\(letter)'", still: before)
    }
    if let now = flit.observe(), let then = seen.final, now.shares == then.shares, now.side == then.side, now.other == then.other {
      ok("\(label): the letters f, l, i and t changed nothing in the panel")
    } else { bad("\(label): the letters f, l, i and t changed the panel") }
    _ = try await probesIntact("\(label): after the letters f, l, i and t")
    // The shares, round: → from 50 takes 40, 33, 30, 70, 67, 60 and back to 50.
    var at = shares.firstIndex(of: seen.final?.shares.first ?? 50) ?? 3
    for _ in 0..<shares.count {
      at = (at + 1) % shares.count
      try await press(right, on: 0, "→ to \(shares[at])", still: before)
      if flit.observe()?.shares != [shares[at]] {
        bad("\(label): → did not take the share to \(shares[at]): \(flit.observe()?.shares ?? [])")
      }
    }
    ok("\(label): → walked the seven shares round to \(shares[at])")
    // The side, then the list: past "keep", along the rows of the documents, and back.
    try await press(down, on: 0, "↓ to the side", still: before)
    func side(_ expected: String, _ what: String) async throws -> Bool {
      // The panel is given a moment to show the change, then read.
      guard try await wait(1.0, { flit.observe()?.side == expected }) else {
        bad("\(label): \(what) did not take the side to \(expected): \(flit.observe()?.side ?? "none")")
        return false
      }
      return true
    }
    try await press(right, on: 0, "→ for the right side", still: before)
    let wentRight = try await side("right", "→")
    try await press(left, on: 0, "← for the left side", still: before)
    let wentLeft = try await side("left", "←")
    if wentRight, wentLeft { ok("\(label): ← and → take the side to the left and to the right") }
    try await press(down, on: 0, "↓ to 'keep'", still: before)
    if flit.observe()?.other != "keep" { bad("\(label): ↓ did not take the choice to 'keep'") }
    let mine = documents.scoped.filter { $0 != 0 }.compactMap { documents.windowNumber($0) }
    var visited: [Int] = []
    for _ in 0..<(mine.count + 1) {
      try await press(down, on: 0, "↓ along the list", still: before)
      if let other = flit.observe()?.other, let number = Int(other), mine.contains(number) { visited.append(number) }
    }
    if Set(visited) == Set(mine) { ok("\(label): ↓ took the choice along the \(mine.count) other document\(mine.count == 1 ? "" : "s") and on past the last of them") }
    else { bad("\(label): ↓ along the list reached \(visited.count) of \(mine.count) documents") }
    for _ in 0..<12 where flit.observe()?.other != "keep" { try await press(up, on: 0, "↑ back to 'keep'", still: before) }
    if flit.observe()?.other == "keep" { ok("\(label): ↑ took the choice back to 'keep'") } else { bad("\(label): ↑ did not take the choice back to 'keep'") }
    _ = try await probesIntact("\(label): after the arrows")
    try await panelPicture("panel-after-keys", scenario: scenario)
    try await dismiss("Escape", on: 0, scenario: scenario, still: before)

    // Again, with the pointer: what a share looks like under it, a share, a side and a row
    // clicked, and the Cancel button.
    let second = try await openPanel(on: 0, scenario: scenario + "-pointer")
    try await checkPanel(second, scenario: scenario + "-pointer", via: .launcher, on: 0)
    try await takeProbes()
    if let chip = control("layout.ratio.67") {
      park(at: parked)
      try await Task.sleep(for: .milliseconds(250))
      let file = FileManager.default.temporaryDirectory.appending(path: "flit-layout-hover-" + UUID().uuidString + ".png")
      let inner = chip.frame.insetBy(dx: 14, dy: 9)
      func level() throws -> Double {
        try shoot(rect: inner, to: file)
        let mean = try Raster(file).mean()
        return (mean.red + mean.green + mean.blue) / 3
      }
      let away = try level()
      park(at: CGPoint(x: chip.frame.midX, y: chip.frame.midY))
      try await Task.sleep(for: .milliseconds(300))
      let over = try level()
      park(at: parked)
      try? FileManager.default.removeItem(at: file)
      note(String(format: "%@-pointer: the share 67:33 is level %.1f with the pointer away and %.1f with it over", config.name, away, over))
      if abs(over - away) > 1.5 { ok("\(config.name)/\(scenario)-pointer: the share 67:33 changes under the pointer") }
      else { bad("\(config.name)/\(scenario)-pointer: nothing shows under the pointer on a share (\(Int(away)) and \(Int(over)))") }
    }
    try await click("layout.ratio.40", on: 0, "the share 40:60")
    if flit.observe()?.shares == [40] { ok("\(label)-pointer: a click takes the share to 40:60") } else { bad("\(label)-pointer: a click on the share 40:60 left \(flit.observe()?.shares ?? [])") }
    try await click("layout.side.right", on: 0, "the right side")
    if flit.observe()?.side == "right" { ok("\(label)-pointer: a click takes the side to the right") } else { bad("\(label)-pointer: a click on the right side left \(flit.observe()?.side ?? "none")") }
    if let number = documents.windowNumber(1) {
      try await click("layout.other.\(number)", on: 0, "the row of \(letters[1])")
      if flit.observe()?.other == String(number) { ok("\(label)-pointer: a click takes the choice to \(letters[1])") } else { bad("\(label)-pointer: a click on the row of \(letters[1]) left \(flit.observe()?.other ?? "none")") }
    }
    _ = try await probesIntact("\(label)-pointer: after the clicks")
    try await panelPicture("panel-after-clicks", scenario: scenario)
    try await dismiss("Cancel", on: 0, scenario: scenario, still: before)

    // Again: a click on a document closes the panel.
    let third = try await openPanel(on: 0, scenario: scenario + "-click-outside")
    _ = third
    try await takeProbes()
    try await dismiss("document", on: 0, scenario: scenario, still: before)
    try await launcherWorksAgain(scenario: scenario, on: 0)
  }

  /// A share and a side with a window for the other side, then what a pair does: a side
  /// command on one moves both, the swap exchanges them and one restore takes both back.
  static func fill(_ side: WindowCommand, _ share: Int, scenario: String, other: Int = 1, by: Way = .keys) async throws {
    try await apply(side: side, share: share, other: other, scenario: scenario, by: by)
    try await command(0, side, scenario: scenario)
    try await command(0, side, scenario: scenario)
    try await command(other, .swapSides, scenario: scenario)
    try await command(0, .restore, scenario: scenario)
  }

  /// "Keep" the other side: the current window goes to its side, the other stays, and the two
  /// are not a pair.
  static func keepOther(_ scenario: String) async throws {
    try await apply(side: .right, share: 40, other: nil, scenario: scenario)
    try await command(0, .left, scenario: scenario)
    let now = frames()
    if let start = starts[1], now[1] == start { ok("\(config!.name)/\(scenario): \(letters[1]) never moved") }
    else { bad("\(config!.name)/\(scenario): \(letters[1]) is at \(text(now[1])) though the other side was kept") }
  }

  /// A pair made by the panel, and one of them moved by hand: the two are let go.
  static func keepThenUnlink(_ scenario: String) async throws {
    guard let documents, let layout else { try fail("no session") }
    try await apply(side: .right, share: 50, other: 1, scenario: scenario)
    _ = try await documents.command("move 1 300 40")
    layout.release(1)
    try await command(0, .left, scenario: scenario)
    try await command(1, .right, scenario: scenario)
  }

  /// Diagnostic: the launcher opened by its hotkey, watched for three seconds to see whether
  /// and when it loses the keyboard or closes.
  static func hotkeyWatch(_ scenario: String, on watched: Int = 0) async throws {
    guard let flit, let documents, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    for round in 0..<8 {
      try await documents.front(watched)
      if round % 2 == 1 {
        // The way it was opened the times it failed: from the menu, closed with Escape, then by its hotkey.
        _ = try? flit.pressStatusItem("打开启动器")
        if try await wait(5, { flit.focused }) { try await key(escape, "Escape in the launcher") }
        _ = try await wait(5) { flit.panel == nil }
        try await Task.sleep(for: .milliseconds(300))
      }
      let started = Date.now
      trace = { event in
        note(String(
          format: "watch %@ round %d trail %.0fms: %@, panel %d, search focused %d, app's focused window %d", label, round,
          Date.now.timeIntervalSince(started) * 1000, event, flit.panel != nil ? 1 : 0, flit.focused ? 1 : 0,
          ((try? documents.element(watched)).map { same(documents.focused, $0) } ?? false) ? 1 : 0))
      }
      defer { trace = nil }
      try await hotkey(config.launcher, key: watched, "the launcher hotkey")
      trace = nil
      var last = "", seen = false, lost = false
      for _ in 0..<60 {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let state = "panel \(flit.panel != nil), search focused \(flit.focused), front \(front), Flit active \(NSRunningApplication(processIdentifier: flit.pid)?.isActive == true), modifiers \(modifiers())"
        if state != last {
          note(String(format: "watch %@ round %d %.2fs: %@", label, round, Date.now.timeIntervalSince(started), state))
          last = state
        }
        if flit.focused { seen = true }
        if seen, flit.panel == nil { lost = true; break }
        try await Task.sleep(for: .milliseconds(33))
      }
      note("watch \(label) round \(round): opened \(seen), closed by itself \(lost)")
      if flit.panel != nil {
        if try await wait(2, { flit.focused }) { try await key(escape, "Escape in the launcher") }
        _ = try await wait(5) { flit.panel == nil }
      }
      try await Task.sleep(for: .milliseconds(300))
    }
  }

  /// Windows of real applications, asked for less than they keep: Chrome, the wider of the
  /// two, on the narrowest share at the left, the document of TextEdit on the other side.
  static func realMinimum(_ scenario: String) async throws {
    guard let documents, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    for index in 0..<documents.count {
      let kept = config.minWidth[index].map { "\($0) points" } ?? "nothing"
      note("\(label): \(letters[index]) keeps \(kept) when asked for 200")
    }
    try await apply(side: .left, share: 30, other: 0, scenario: scenario, on: 1)
    try await command(1, .restore, scenario: scenario)
  }

  /// Two windows of one title in the list: each says where it stands, and the one chosen is the
  /// one that moves.
  static func realSameName(_ scenario: String) async throws {
    guard let flit, let documents, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let before = frames()
    _ = try await openPanel(on: 0, scenario: scenario)
    guard let window = flit.layout?.window, let first = documents.windowNumber(1), let second = documents.windowNumber(2) else {
      try fail("no rows for the two windows of one title")
    }
    let rows = axAll(window, role: "AXButton")
    func rowLabel(_ number: Int) -> String {
      guard let row = rows.first(where: { axIdentifier($0) == "layout.other.\(number)" }) else { return "" }
      return [kAXDescriptionAttribute, kAXTitleAttribute].map { axString(row, $0) }.first { !$0.isEmpty } ?? ""
    }
    let a = rowLabel(first), b = rowLabel(second)
    if a.contains("Flit 验收页"), b.contains("Flit 验收页"), a != b {
      ok("\(label): two windows of one title are told apart by where they stand: '\(a)' and '\(b)'")
    } else { bad("\(label): the rows of two windows of one title are '\(a)' and '\(b)'") }
    try await dismiss("Escape", on: 0, scenario: scenario, still: before)
    try await apply(side: .left, share: 50, other: 2, scenario: scenario, on: 0)
    if frames()[1] == before[1] { ok("\(label): the window of the same title that was not chosen did not move") }
    else { bad("\(label): the window of the same title that was not chosen moved to \(text(frames()[1] ?? .zero))") }
    try await command(0, .restore, scenario: scenario)
  }

  /// A pair laid out by one session, and a session started after it: Flit then remembers
  /// nothing, the window chosen already stands where its side would put it, nothing moves, and
  /// the two are a pair all the same.
  static func realRestart(_ scenario: String) async throws {
    guard let flit, let layout, let config, let app, let documents else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    try await apply(side: .left, share: 50, other: 1, scenario: scenario + "-before")
    let laid = frames()
    flit.quit()
    for _ in 0..<100 where flit.process.isRunning { usleep(100_000) }
    guard !flit.process.isRunning else { try fail("the session did not quit") }
    layout.forget()
    let again = try Flit(
      app: app, out: flit.out, seed: config.seed.merging(hotkeySeed) { ours, _ in ours }, appearance: config.appearance,
      extra: ["FLIT_INSPECTION_SNAP_PIDS": scope.named])
    self.flit = again
    sessions.append(again)
    guard try await wait(25, { !again.settings.isEmpty }) else { try fail("no settings window after the restart") }
    try await Task.sleep(for: .milliseconds(600))
    try await again.closeSettings()
    if frames() == laid { ok("\(label): after the restart the windows are where the last session left them") }
    else { bad("\(label): after the restart a window moved: \(frames().filter { $0.value != laid[$0.key] }.map { "\(letters[$0.key]) \(text($0.value))" })") }
    try await apply(side: .left, share: 50, other: 1, scenario: scenario)
    try await command(0, .swapSides, scenario: scenario)
    try await command(0, .restore, scenario: scenario)
    _ = documents
  }

  /// A window chosen for the other side that is closed, or taken to the Dock, before Return:
  /// a notice, and nothing moves.
  static func chosenGone(_ how: String, _ scenario: String) async throws {
    guard let flit, let documents, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let before = frames()
    let seen = try await openPanel(on: 0, scenario: scenario)
    try await checkPanel(seen, scenario: scenario, via: .launcher, on: 0)
    try await takeProbes()
    _ = try await choose(on: 0, side: .left, share: 50, other: 1)
    // The run's windows are noted while the chosen one is still open: it is one of them, and
    // Return is let at it though it is gone by then.
    noteWindows()
    let reply = try await documents.command("\(how == "closed" ? "close" : "minimize") 1")
    if reply != (how == "closed" ? "closed" : "minimized") { try fail("the application in front did not \(how) window 1: \(reply)") }
    try await Task.sleep(for: .milliseconds(300))
    guard flit.layout != nil else { try fail("the panel closed when \(letters[1]) was \(how)") }
    if flit.layoutFocused { ok("\(label): the panel keeps the keyboard while \(letters[1]) is \(how)") }
    else { bad("\(label): the panel lost the keyboard when \(letters[1]) was \(how)") }
    try await otherOfTheRun(on: 0, before: "Return with \(letters[1]) \(how)")
    try await press(`return`, on: 0, "Return with \(letters[1]) \(how)")
    guard try await wait(6, { flit.layout == nil }) else { try fail("the layout panel did not close after Return") }
    _ = await settled(try documents.element(0))
    let after = frames()
    let notice = flit.notice()
    let intact = after[0] == before[0] && documents.open.keys.allSatisfy { after[$0] == before[$0] }
    if intact, notice == otherGoneNotice { ok("\(label): '\(notice!)', and \(intact ? "no window moved" : "a window moved")") }
    else { bad("\(label): notice '\(notice ?? "none")' (expected '\(otherGoneNotice)'), A at \(text(after[0] ?? .zero)) from \(text(before[0] ?? .zero))") }
    steps.append(Step(
      scenario: scenario, action: "panel 50:50 left, other B \(how) before Return", before: named(before),
      requested: nil, expected: text(before[0]), expectedPartner: nil, noticeExpected: true, actual: text(after[0]),
      partner: nil, othersMoved: !intact, notice: notice, passes: intact && notice == otherGoneNotice))
    _ = try await probesIntact("\(label): after Return")
    if how == "minimized" {
      _ = try await documents.command("unminimize 1")
      _ = try await wait(5) { self.documents?.open[1] != nil }
    }
  }

  /// A window already standing exactly where its side would put it, with Flit remembering
  /// nothing of it: it is not moved, and is of the pair all the same.
  static func inPlace(_ scenario: String) async throws {
    guard let documents, let layout else { try fail("no session") }
    let screen = layout.screens[0]
    let usable = screen.visible
    let standing = screen.anchored(.right, size: CGSize(width: floor(usable.width / 2), height: usable.height), edge: 0)!
    try await documents.place(1, standing)
    try await Task.sleep(for: .milliseconds(300))
    let now = frames()[1]
    if now == standing { ok("\(config!.name)/\(scenario): \(letters[1]) stands at \(text(standing)) before Flit knows it") }
    else { bad("\(config!.name)/\(scenario): \(letters[1]) was put at \(text(standing)) and reads \(text(now ?? .zero))") }
    try await apply(side: .left, share: 50, other: 1, scenario: scenario)
    try await command(0, .swapSides, scenario: scenario)
    try await command(0, .restore, scenario: scenario)
    let back = frames()[1]
    if back == standing { ok("\(config!.name)/\(scenario): after the restore \(letters[1]) is where it stood") }
    else { bad("\(config!.name)/\(scenario): after the restore \(letters[1]) is at \(text(back ?? .zero)), not \(text(standing))") }
  }

  /// The three hotkeys of the session: the launcher's, the one recorded for the layout
  /// command, which opens a panel of its own, and the history's.
  static func hotkeys(_ scenario: String) async throws {
    guard let flit, let documents else { try fail("no session") }
    let label = "\(config!.name)/\(scenario)"
    try await documents.front(0)
    let before = frames()
    try await hotkey(launcherModifiers, key: 0, "the launcher hotkey")
    guard try await wait(8, { flit.focused }) else { try fail("the launcher did not open by its hotkey") }
    ok("\(label): the launcher opened by its hotkey with its search field focused")
    try await key(escape, "Escape in the launcher")
    guard try await wait(5, { flit.panel == nil }) else { try fail("the launcher did not close after its hotkey") }
    if frames() == before { ok("\(label): the launcher's hotkey moved no window") } else { bad("\(label): windows moved while the launcher was opened by its hotkey") }
    try await apply(side: .right, share: 40, other: 1, scenario: scenario, via: .hotkey)
    try await command(0, .restore, scenario: scenario)
    try await launcherWorksAgain(scenario: scenario, on: 0)
    // The third hotkey, on the same key with other modifiers, still opens the history.
    try await hotkey(historyModifiers, key: 0, "the history hotkey")
    guard try await wait(8, { flit.panel != nil }) else { try fail("the history did not open by its hotkey") }
    ok("\(label): the history opened by its hotkey after the panel")
    try await key(escape, "Escape in the panel")
    _ = try await wait(5, { flit.panel == nil })
  }

  /// More documents than the list shows at once: the arrows move the list, a pointer moves it
  /// with its own arrows, and the documents not chosen never move.
  static func longList(_ scenario: String) async throws {
    guard let flit, let documents, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let last = documents.count - 1
    try await apply(side: .left, share: 50, other: last, scenario: scenario)
    try await command(0, .left, scenario: scenario)
    try await command(last, .swapSides, scenario: scenario)
    try await command(0, .restore, scenario: scenario)
    // By the keys: ↓ takes the choice along the list, and the list moves under it. Every other
    // window of the run is in view at some step, though the list shows fewer rows at once than
    // the run has windows. The list has its newest row first; the walk ends where the choice
    // no longer moves.
    let before = frames()
    let keys = try await openPanel(on: 0, scenario: scenario + "-keys")
    try await checkPanel(keys, scenario: scenario + "-keys", via: .launcher, on: 0, documentsRows: documents.count - 1)
    try await takeProbes()
    try await press(down, on: 0, "↓ to the side", still: before)
    try await press(down, on: 0, "↓ past the side", still: before)
    guard flit.observe()?.other == "keep" else { try fail("the choice is not on 'keep' after two steps down: \(flit.observe()?.other ?? "none")") }
    let others = documents.scoped.filter { $0 != 0 }.compactMap { documents.windowNumber($0) }
    guard !others.isEmpty else { try fail("no other window of the run to reach") }
    var inView = Set<Int>()
    var choice: String?
    for _ in 0..<(documents.count + 2) {
      inView.formUnion(flit.observe()?.rows.map(\.window) ?? [])
      guard let now = flit.observe()?.other, now != choice else { break }
      choice = now
      try await press(down, on: 0, "↓ along the list", still: before)
    }
    inView.formUnion(flit.observe()?.rows.map(\.window) ?? [])
    let reached = choice.flatMap { Int($0) }.flatMap { number in documents.scoped.first { documents.windowNumber($0) == number } }
    let paged = keys.final?.pagers == true && Set(others).isSubset(of: inView)
    if paged, let reached {
      ok("\(label)-keys: ↓ took the choice to the end of the list, \(letters[reached]), and on the way \(inView.count) rows were in view, the \(others.count) windows of the run among them")
    } else { bad("\(label)-keys: in view \(inView.sorted()), the windows of the run \(others), the choice on \(choice ?? "none")") }
    try await panelPicture("panel-long-list-keys", scenario: scenario)
    try await dismiss("Escape", on: 0, scenario: scenario + "-keys", still: before)
    // Again by the pointer, with a row that is out of view when the list opens brought into
    // view by the arrow at the head of the list.
    let seen = try await openPanel(on: 0, scenario: scenario + "-pointer")
    try await checkPanel(seen, scenario: scenario + "-pointer", via: .launcher, on: 0, documentsRows: documents.count - 1)
    // A session lists the windows of the run alone. Under the choice to keep the other side the
    // list shows four rows, so five rows for a window the panel is about, as six windows of the
    // run give, leave one for an arrow to move to: measured so on this machine. Fewer than five
    // rows fill nothing to move, and the arrows are not checked.
    let overflows = (documents.count - 1) > listRowsAtOnce - 1
    if seen.final?.pagers == true { ok("\(label)-pointer: with \(documents.open.count) windows the arrows that move the list are shown") }
    else if overflows { bad("\(label)-pointer: no arrows to move a list of \(documents.open.count - 1) windows") }
    else { note("\(label)-pointer: NOT CHECKED, the arrows that move the list: \(documents.open.count - 1) windows of the run fit the \(listRowsAtOnce - 1) rows of the list under the choice to keep the other side; a sixth is needed") }
    try await panelPicture("panel-long-list", scenario: scenario)
    try await takeProbes()
    try await click("layout.ratio.40", on: 0, "the share 40:60")
    try await click("layout.side.right", on: 0, "the right side")
    // The row taken is one out of view when the list opens; where every row is in view, the last.
    let opened = Set(seen.final?.rows.map(\.window) ?? [])
    let far = documents.scoped.first { window in
      window != 0 && documents.open[window] != nil && documents.windowNumber(window).map { !opened.contains($0) } ?? false
    } ?? last
    guard let number = documents.windowNumber(far) else { try fail("no window number for \(letters[far])") }
    if seen.final?.pagers == true {
      ok("\(label)-pointer: with \(documents.count) windows the list has \(seen.final?.rows.count ?? 0) rows in view and arrows for the rest; the row of \(letters[far]) is \(opened.contains(number) ? "in view from the start" : "out of view from the start")")
    } else { bad("\(label)-pointer: with \(documents.count) windows the list shows \(seen.final?.rows.count ?? 0) rows and no arrows") }
    for _ in 0..<8 where flit.observe()?.rows.contains(where: { $0.window == number }) != true {
      try await click("layout.other.down", on: 0, "the arrow that moves the list down")
    }
    try await click("layout.other.\(number)", on: 0, "the row of \(letters[far])")
    let chosen = flit.observe()
    if chosen?.shares == [40], chosen?.side == "right", chosen?.other == String(number) {
      ok("\(label)-pointer: the pointer took the choice to 40:60, the right side and \(letters[far])")
    } else { bad("\(label)-pointer: the pointer left share \(chosen?.shares ?? []), side \(chosen?.side ?? "none"), other \(chosen?.other ?? "none")") }
    try await panelPicture("panel-long-list-chosen", scenario: scenario)
    noteWindows()
    try await otherOfTheRun(on: 0, before: "Apply")
    try await click("layout.apply", on: 0, "the Apply button")
    guard try await wait(6, { flit.layout == nil }) else { try fail("the layout panel did not close after Apply") }
    for (_, element) in documents.open { _ = await settled(element) }
    let after = frames()
    let wanted = layout!.panel(0, side: .right, share: 40, chosen: far, frames: before)
    let rest = documents.scoped.filter { $0 != 0 && $0 != far && documents.open[$0] != nil }
    let untouched = rest.allSatisfy { after[$0] == before[$0] }
    let passes = after[0] == wanted.expected && after[far] == wanted.partnerFrame && untouched && flit.notice() == nil
    steps.append(Step(
      scenario: scenario + "-pointer", action: "panel by pointer 40:60 right, other \(letters[far])", before: named(before),
      requested: text(wanted.requested), expected: text(wanted.expected), expectedPartner: text(wanted.partnerFrame),
      noticeExpected: false, actual: text(after[0]), partner: after[far].map(text), othersMoved: !untouched, notice: nil, passes: passes))
    if passes { ok("\(label)-pointer: Apply by the pointer put \(letters[0]) at \(text(after[0] ?? .zero)) and \(letters[far]) at \(text(after[far] ?? .zero)); the \(rest.count) between never moved") }
    else { bad("\(label)-pointer: \(letters[0]) at \(text(after[0] ?? .zero)) (expected \(text(wanted.expected))), \(letters[far]) at \(text(after[far] ?? .zero)) (expected \(text(wanted.partnerFrame))), the \(rest.count) between \(untouched ? "still" : "moved")") }
    _ = try await probesIntact("\(label)-pointer: after Apply")
  }

  /// Two documents that each keep a minimum wider than half the screen: the panel says so and
  /// moves nothing; with the other side kept, the current window takes its own minimum.
  static func crowded(_ scenario: String) async throws {
    try await apply(side: .left, share: 50, other: 1, scenario: scenario)
    try await apply(side: .left, share: 50, other: nil, scenario: scenario + "-kept")
    try await command(0, .restore, scenario: scenario)
  }

  // MARK: Ways of choosing

  enum Way { case keys, pointer }

  /// The choice made with the pointer and confirmed with its Apply button.
  static func chooseByPointer(on window: Int, side: WindowCommand, share: Int, other: Int?) async throws -> Observation? {
    guard let flit, let documents else { try fail("no session") }
    try await click("layout.ratio.\(share)", on: window, "the share \(share):\(100 - share)")
    if flit.observe()?.shares != [share] { bad("\(config!.name): the click on \(share):\(100 - share) left \(flit.observe()?.shares ?? [])") }
    try await click("layout.side.\(side == .left ? "left" : "right")", on: window, "the \(side == .left ? "left" : "right") side")
    if flit.observe()?.side != (side == .left ? "left" : "right") { bad("\(config!.name): the click on the \(side) side left \(flit.observe()?.side ?? "none")") }
    if let other {
      guard let number = documents.windowNumber(other) else { try fail("no window number for document \(other)") }
      try await click("layout.other.\(number)", on: window, "the row of \(letters[other])")
      if flit.observe()?.other != String(number) { bad("\(config!.name): the click on the row of \(letters[other]) left \(flit.observe()?.other ?? "none")") }
    } else {
      try await click("layout.other.keep", on: window, "'keep'")
      if flit.observe()?.other != "keep" { bad("\(config!.name): the click on 'keep' left \(flit.observe()?.other ?? "none")") }
    }
    _ = try await probesIntact("\(config!.name): after the clicks")
    return flit.observe()
  }

  // MARK: The run

  static func run(
    app: URL, fixture: URL, pages: URL?, out: URL, only: [String], probe: Bool, scenarios: [String], chrome: URL?,
    receipt: URL?
  ) async throws {
    guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary) else {
      try fail("this harness is not trusted for accessibility; no prompt is shown")
    }
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    guard CGPreflightScreenCaptureAccess() else { try fail("this harness may not take pictures") }
    guard !screenLocked, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != 0 else {
      try fail("the screen is locked or no user is at the console")
    }
    // The bundle is read before anything is launched: what it is held to a receipt where one is given.
    for line in try BundleProof.verify(app, receipt: receipt) { note(line) }
    // The desktop is nobody's but this run's for the moment: nobody at the keyboard or the
    // pointer, no other harness, and no inspection session of any bundle, each of which holds
    // the same hotkeys as this run's and takes them from it.
    note(try Desktop.quiet(for: 30))
    let busy = Desktop.busy()
    guard busy.harnesses == 0, busy.sessions == 0 else {
      try fail("\(busy.harnesses) other harness\(busy.harnesses == 1 ? "" : "es") and \(busy.sessions) inspection session\(busy.sessions == 1 ? "" : "s") of Flit run already")
    }
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var notRun: [String] = []
    for config in configs where only.isEmpty || only.contains(config.name) {
      if Halt.stopped { notRun.append(config.name); continue }
      try await run(
        config, app: app, fixture: fixture, pages: pages, out: out, probe: probe, scenarios: scenarios, chrome: chrome)
    }
    if !notRun.isEmpty { note("not run, the sending having stopped: \(notRun.joined(separator: ", "))") }
    // The preference daemon writes a session's last words for up to half a minute after it is
    // gone: sweep more than once before looking for what is left.
    for seconds in [4.0, 16.0, 16.0] {
      try await Task.sleep(for: .seconds(seconds))
      for flit in sessions { flit.purge() }
    }
    let user = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Library/Preferences")) ?? []
    let stray = user.filter { name in sessions.contains { name.contains($0.identifier) } }
    if stray.isEmpty { ok("\(sessions.count) session\(sessions.count == 1 ? "" : "s") left nothing in the user's preferences") }
    else { bad("files of the sessions in the user's preferences: \(stray)") }
    try writeReport(to: out)
    print("\(passed) passed, \(failed) failed; pictures and summary.json under \(out.path)")
  }

  /// How many inspection sessions of the bundle run, whoever started them.
  static func runningSessions(of app: URL) -> Int {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", app.appending(path: "Contents/MacOS/Flit").path + " --inspect-ui"]
    let pipe = Pipe()
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return 0 }
    process.waitUntilExit()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return output.split(separator: "\n").filter { Int($0) != nil }.count
  }

  static func restore(to starts: [Int: CGRect]) async throws {
    guard let documents, let layout, let config else { return }
    for window in documents.scoped {
      guard documents.open[window] != nil else { continue }
      let now = frames()[window]
      if now == starts[window] { continue }
      if layout.undo.contains(window) {
        try await command(window, .restore, scenario: "restore")
      } else if let start = starts[window] {
        try await documents.place(window, start)
        try await Task.sleep(for: .milliseconds(200))
        if frames()[window] == starts[window] { ok("\(config.name): \(letters[window]) put back where it started") }
        else { bad("\(config.name): \(letters[window]) could not be put back: \(text(frames()[window] ?? .zero))") }
      }
    }
  }

  static func run(
    _ input: Config, app: URL, fixture: URL, pages: URL?, out: URL, probe: Bool, scenarios: [String], chrome: URL?
  ) async throws {
    var config = input
    let folder = out.appending(path: config.name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    self.config = config
    self.app = app
    let had = sessions.count
    let documents: any Windows
    let real: RealWindows?
    if config.real {
      guard let chrome else { try fail("no Google Chrome.app for the windows of real applications") }
      let windows = try RealWindows(folder: folder, chromeApp: chrome)
      documents = windows
      real = windows
      self.documents = windows
    } else {
      let windows = try Flock(
        fixture: fixture, pages: pages ?? fixture, folder: folder, groups: config.groups, minWidth: config.minWidth,
        editable: config.editable)
      documents = windows
      real = nil
      self.documents = windows
    }
    // Every session is told whose windows it may act on: only the processes the run started,
    // each by its number and by when it started. Whoever else is on the screen, a page of the
    // session lists no window of it for a side and has none for a place, and no command of the
    // session runs on one; and a process that has one of the numbers since is not the run's.
    scope = RunScope()
    let started = real.map { $0.started } ?? (documents as? Flock)?.named ?? []
    let told = real.map { _ in 2 } ?? (documents as? Flock)?.parts.filter(\.named).count ?? 1
    guard started.count == told else { try fail("could not read when a process of the run started") }
    for process in started { scope.started(process) }
    let extra = ["FLIT_INSPECTION_SNAP_PIDS": scope.named]
    let flit = try Flit(
      app: app, out: folder, seed: config.seed.merging(hotkeySeed) { ours, _ in ours }, appearance: config.appearance,
      extra: extra, trace: folder.appending(path: "trace.log"))
    self.flit = flit
    sessions.append(flit)
    defer {
      // Every session of the configuration goes, the one a restart brought up included: a
      // session left running keeps its hotkeys, and takes the next run's hotkeys with them.
      documents.close()
      for session in sessions.dropFirst(had) { session.quit() }
      for _ in 0..<100 where documents.isRunning || sessions.dropFirst(had).contains(where: { $0.process.isRunning }) {
        usleep(100_000)
      }
      for line in real?.left() ?? [] { bad(line) }
      self.flit = nil
      self.documents = nil
    }
    if let real {
      // The first window of the browser comes up before the second is asked of it.
      _ = try await wait(25, { real.found.count >= 1 })
      try await real.secondWindow()
      guard try await wait(25, { real.found.count == real.count }) else {
        for line in real.shown() { note("real windows: \(line)") }
        try fail("the real applications showed \(real.found.count) of \(real.count) windows")
      }
      try await real.arrange()
      // What each window keeps when asked for less is measured, not assumed.
      config.minWidth = try await real.minimumWidths()
      try await real.arrange()
      self.config = config
      if realProbe {
        for line in real.shown() { note("real windows: \(line)") }
        for index in 0..<real.count {
          note("real minimum: \(letters[index]) keeps \(config.minWidth[index].map { "\($0)" } ?? "nil") points")
        }
        for index in 0..<real.count {
          let frame = try await real.frame(index)
          note("real window \(letters[index]): \(text(frame)), on screen as number \(real.windowNumber(index).map(String.init) ?? "none")")
        }
        return
      }
    }
    guard try await wait(25, { !flit.settings.isEmpty }) else { try fail("no settings window") }
    try await Task.sleep(for: .milliseconds(600))
    // The settings of a session that will be sent hotkeys are read before they close.
    if config.scenarios.contains("hotkeys") { try await checkSettings() }
    try await flit.closeSettings()
    let count = documents.count
    guard try await wait(10, { documents.found.count == count }) else {
      // A dialog of the fixture's own, such as macOS asking to reopen windows after a crash.
      let asked = (ax(documents.application, kAXWindowsAttribute) as? [AXUIElement] ?? [])
        .filter { axString($0, kAXSubroleAttribute) == "AXDialog" }
        .flatMap { ax($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        .compactMap { axString($0, kAXValueAttribute) }
        .joined(separator: " ")
      try fail("the fixture showed no \(count) document windows" + (asked.isEmpty ? "" : "; it shows: \(asked)"))
    }
    starts = frames()
    let layout = Layout(config: config, starts: starts)
    self.layout = layout
    print("Config \(config.name): \(count) documents, edge \(Int(layout.options.edge)), gap \(Int(layout.options.gap)), minimum widths \(config.minWidth.prefix(count).map { $0.map(String.init) ?? "-" }), editable \(config.editable.prefix(count).filter { $0 != 0 }.count), appearance \(config.appearance ?? "the system's"), usable \(layout.screens[0].visible), hotkeys of the session seeded")
    ok("config \(config.name): launched, settings closed, documents at \(starts.sorted { $0.key < $1.key }.map { "\(letters[$0.key]) \(text($0.value))" }.joined(separator: " and "))")
    if probe {
      try await probePanel()
      return
    }
    if hotkeyProbe {
      try await tryHotkeys()
      return
    }

    do {
      for name in config.scenarios where scenarios.isEmpty || scenarios.contains(name) {
        try await scenario(name)
        try await restore(to: starts)
      }
    } catch {
      // What the session showed when the run stopped, read while it still shows it.
      halted(out: out)
      throw error
    }
    // The session's suite is gone, domain and file, and nothing of it is in the user's preferences.
    flit.purge()
    let user = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Library/Preferences")) ?? []
    let stray = user.filter { $0.contains(flit.identifier) }
    if stray.isEmpty { ok("config \(config.name): the session's preference suite is gone") }
    else { bad("files of the session in the user's preferences: \(stray)") }
  }

  /// The settings of the session show the three seeded bindings and no conflict under them:
  /// the hotkeys this harness sends are the session's own, never the installed Flit's.
  static func checkSettings() async throws {
    guard let flit, flit.settings.first != nil else { try fail("no settings window") }
    let window = flit.settings[0]
    // What the settings say under a binding that could not be registered.
    let conflictText = "快捷键已被占用或无法注册"
    // A SwiftUI button keeps its label in whichever of these attributes it chooses.
    func label(_ element: AXUIElement) -> String {
      for attribute in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
        let text = axString(element, attribute)
        if !text.isEmpty { return text }
      }
      return ""
    }
    func keyCaps() -> [String] {
      var found: [String] = []
      func walk(_ element: AXUIElement, _ depth: Int) {
        guard depth > 0 else { return }
        let text = label(element)
        if text.contains("F20") || text.contains(conflictText) || text.contains("Space") {
          found.append(text)
        }
        for child in axChildren(element) { walk(child, depth - 1) }
      }
      walk(window, 22)
      return found
    }
    let expected = ["启动器": "⌃⌥⇧⌘F20", "剪贴板": "⌥⇧⌘F20", "窗口管理": "⌃⇧⌘F20"]
    for (section, cap) in expected {
      guard let button = axAll(window, role: "AXButton").first(where: { label($0) == section }) else {
        bad("settings: no section \(section)")
        continue
      }
      AXUIElementPerformAction(button, kAXPressAction as CFString)
      try await Task.sleep(for: .milliseconds(1100))
      let caps = keyCaps()
      if caps.contains(cap), !caps.contains(where: { $0.contains(conflictText) }), !caps.contains(where: { $0.contains("Space") }) {
        ok("settings, \(section): the binding is \(cap) with no conflict")
      } else {
        bad("settings, \(section): expected \(cap), found \(caps)")
      }
    }
  }

  /// Sends each hotkey of the session once and sees its panel: launcher, history, layout.
  static func tryHotkeys() async throws {
    guard let flit, let documents else { return }
    try await documents.front(0)
    try await hotkey(launcherModifiers, key: 0, "the launcher hotkey")
    note("hotkey probe: the launcher hotkey opened the launcher: \(try await wait(3) { flit.focused })")
    try await key(escape, "Escape in the launcher")
    _ = try await wait(5) { flit.panel == nil }
    try await hotkey(historyModifiers, key: 0, "the history hotkey")
    note("hotkey probe: the history hotkey opened the panel: \(try await wait(3) { flit.panel != nil })")
    if flit.panel != nil { try await key(escape, "Escape in the panel"); _ = try await wait(5) { flit.panel == nil } }
    try await hotkey(layoutModifiers, key: 0, "the layout hotkey")
    note("hotkey probe: the layout hotkey opened the panel: \(try await wait(3) { flit.layout != nil })")
    if flit.layout != nil {
      try await press(escape, on: 0, "Escape in the layout panel")
      _ = try await wait(5) { flit.layout == nil }
    }
  }

  /// Writes down what accessibility shows of the panel, with nothing of another application.
  static func dump(_ element: AXUIElement, _ depth: Int, _ lines: inout [String]) {
    let role = axString(element, kAXRoleAttribute), sub = axString(element, kAXSubroleAttribute), id = axIdentifier(element)
    var names: CFArray?
    AXUIElementCopyAttributeNames(element, &names)
    var values: [String] = []
    for name in (names as? [String] ?? []) where ["AXSelected", "AXEnabled", "AXFocused", "AXRoleDescription"].contains(name) {
      if let value = ax(element, name) { values.append("\(name)=\(value)") }
    }
    var label = ""
    let text = [axString(element, kAXDescriptionAttribute), axString(element, kAXTitleAttribute)].filter { !$0.isEmpty }.joined(separator: " / ")
    // The rows of windows name them: of other applications they are not written down.
    let listed = id == "layout.other" || id.hasPrefix("layout.other.") || id.hasPrefix("layout.draft.")
      || id.hasPrefix("layout.place.")
    if role == "AXButton", listed,
      !(text.hasPrefix("Flit Tile Fixture") || text.hasPrefix("不改动另一侧") || id.hasSuffix(".up") || id.hasSuffix(".down"))
    {
      label = "<a row of another application>"
    } else if id.hasPrefix("layout.") {
      label = text
    } else if role == "AXStaticText" {
      label = knownTexts.contains { text.hasPrefix($0) } ? text : "<text of \(text.count) characters>"
    }
    lines.append(
      "\(String(repeating: "  ", count: depth))\(role) \(sub) id='\(id)' \(rectText(axFrame(element))) \(values.joined(separator: " ")) '\(label)'")
    guard depth < 14 else { return }
    for child in axChildren(element) { dump(child, depth + 1, &lines) }
  }
  static func probePanel() async throws {
    guard let flit, let config else { return }
    let seen = try await openPanel(on: 0, scenario: "probe")
    try await checkPanel(seen, scenario: "probe", via: .launcher, on: 0)
    try await panelPicture("panel-probe", scenario: "probe")
    var lines: [String] = ["Config \(config.name)"]
    for window in flit.windows { dump(window, 0, &lines) }
    if let focused = axElement(flit.application, kAXFocusedUIElementAttribute) { dump(focused, 0, &lines) }
    try lines.joined(separator: "\n").write(to: flit.out.appending(path: "probe-ax.txt"), atomically: true, encoding: .utf8)
    try await Task.sleep(for: .milliseconds(300))
    noteWindows()
    try await otherOfTheRun(on: 0, before: "Return")
    try await press(`return`, on: 0, "Return")
  }
}

let configs: [Config] = [
  Config(
    name: "light", editable: [1, 0], appearance: "NSAppearanceNameAqua", scenarios: [
      "basics", "fill-40-60-left", "fill-40-60-right", "fill-30-70-left", "fill-30-70-right", "mirror-60-40-right",
      "mirror-70-30-left", "fill-by-pointer", "keep-other", "keep-then-unlink", "in-place", "hotkeys", "chosen-minimized",
      "chosen-closed",
    ]),
  Config(
    name: "six", editable: [1, 0, 0, 0, 0, 0], windows: 6, appearance: "NSAppearanceNameAqua", scenarios: ["long-list"]),
  // Eight: a session lists the windows of the run alone. Six windows already leave the list of
  // a window the panel is about one row for its arrows; eight leave it three.
  Config(
    name: "eight", editable: [1, 0, 0, 0, 0, 0, 0, 0], windows: 8, appearance: "NSAppearanceNameAqua",
    scenarios: ["long-list"]),
  Config(
    name: "dark", editable: [1, 0], appearance: "NSAppearanceNameDarkAqua", scenarios: ["dark-basics", "dark-fill-40-60-left"]),
  Config(name: "yield-b-700", minWidth: [nil, 700, nil, nil, nil, nil], scenarios: ["yield-b-700"]),
  Config(name: "yield-a-700", minWidth: [700, nil, nil, nil, nil, nil], scenarios: ["yield-a-700"]),
  Config(name: "crowded", minWidth: [1000, 1000, nil, nil, nil, nil], scenarios: ["crowded"]),
  // The third phase. With the setting off, as it is until it is turned on in the settings; on,
  // with the four edges, a drag away from the edge, Escape, a resize and a drag of text.
  Config(name: "snap-off", editable: [0, 1], snap: true, scenarios: ["snap-off", "snap-setting", "settings-dump"]),
  Config(
    name: "snap", seed: ["snapDragging": true], editable: [0, 1], snap: true,
    scenarios: ["snap-edges", "snap-away", "snap-escape", "snap-resize", "snap-text"]),
  // Layouts by name over three windows of one application: every place is told its window.
  Config(
    name: "presets", windows: 3, scenarios: [
      "preset-save", "preset-place", "preset-restore", "preset-restart", "preset-rollback", "preset-delete",
      "preset-save-again", "preset-missing", "preset-settings", "preset-save-three", "preset-place-three",
      "preset-restore-three", "preset-delete",
    ]),
  // The stand-ins for windows nobody meant to move, every one a window of the fixture: A of one
  // application; B and C two windows of one process of another, as the pages of a run are; D of
  // that application in a process the session is not told of, where a window someone else has
  // open would stand. The second application is the fixture built once more under another name
  // and identifier (--pages).
  Config(
    name: "stands", seed: ["snapDragging": true], processes: [
      Group(windows: 1),
      Group(windows: 2, named: true, pages: true, apart: (40, 0)),
      Group(windows: 1, named: false, pages: true, apart: (80, 70)),
    ],
    snap: true,
    scenarios: [
      "stand-save", "stand-place", "stand-restore", "stand-gone", "stand-rollback", "stand-same-process",
      "stand-only-stranger", "stand-restart", "stand-delete", "stand-snap",
    ]),
  // A session told of no process at all: it moves nothing, whatever is asked of it.
  Config(
    name: "empty", seed: ["snapDragging": true], windows: 2, telling: false, snap: true,
    scenarios: ["empty-command", "empty-restore", "empty-panel", "empty-presets", "empty-snap"]),
  Config(
    name: "real",
    // The text of the document and of the page's field is read around every key, as a stray
    // key would change one of them.
    editable: [1, 1, 1], windows: 3, real: true, scenarios: ["basics", "real-minimum", "real-same-name", "real-fill", "real-restart", "hotkeys"]),
  // Diagnostic only, with --scenarios: the hotkey watched over the Chrome window, and over
  // TextEdit with the launcher hotkey on one modifier, as a person's usually is.
  Config(name: "real-chrome-watch", windows: 3, real: true, scenarios: ["hotkey-watch-chrome"]),
  Config(
    name: "real-snap", seed: ["snapDragging": true], windows: 3, real: true, snap: true,
    scenarios: ["real-snap", "real-presets"]),
  Config(
    name: "real-option-watch",
    seed: [
      "shortcuts": try! JSONSerialization.data(withJSONObject: [
        "launcher": shortcut(testKey, "F20", UInt32(optionKey)),
        "history": shortcut(testKey, "F20", UInt32(shiftKey | cmdKey)),
        "window.splitLayout": shortcut(testKey, "F20", UInt32(controlKey | shiftKey | cmdKey)),
      ])
    ],
    windows: 3, real: true, launcher: UInt32(optionKey), scenarios: ["hotkey-watch"]),
]
