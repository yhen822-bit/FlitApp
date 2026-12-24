import AppKit
import ApplicationServices
import Carbon
import Foundation
import IOKit

// Drives Flit through its hotkeys as the keyboard would send them, and through its launcher
// for comparison, over windows that show synthetic documents, and writes down what each
// command did: where the window stood before and after, and what the session said, if anything.
// It is for the path a person uses: a key combination of the session's own, posted to the
// machine, taken by Carbon, and run on the window in front.
//
// Run it on an unlocked desktop that nobody is using. It brings the documents to the front and
// posts hotkeys of the session's own preferences, each only after verifying that the process
// of a window is the one the run started (by its number and by when it started), that the
// application in front is that process, that its key window is the window the step is about
// (the element the run first saw for it), that no modifier is held and that nobody else is
// typing; at the first sign of outside input it stops. Nothing is installed or saved for the
// user: Flit runs as an isolated --inspect-ui session with its own preferences under an empty
// folder as its home, told the processes of the run alone (FLIT_INSPECTION_SNAP_PIDS), so it
// lists no window of any other. A bundle older than Sources/Flit is refused, one with a
// receipt beside it is held to it and to HEAD, a key is sent from one place only (Halt), and a
// check that fails stops the sending.
//   HotkeyPathHarness --app <Flit.app> --fixture <FlitTileFixture.app> --out <dir>
//                      [--only config,config] [--receipt <file>] [--chrome <Google Chrome.app>]
//
// Configurations, over the windows of the fixture unless said:
//   single            one window through the left cycle, maximize, restore, the right side,
//                     the center and the width cycle of the center, with the default settings
//   single-settings   the same with an edge margin, a gap, the short animation and the
//                     snapping of drags switched on
//   launcher          the same commands chosen in the launcher by Return, to compare
//   pair              two windows Flit put on the two sides, cycled from each, and put back
//                     together by one restore
//   pair-unmoved      the other window will not move from where Flit left it: the first still
//                     cycles and still goes back, and nothing is refused
//   pair-narrow       the other window is not as wide as its share: as above
//   pair-grid         the other window keeps its frame on a grid of 7 points, as a window that
//                     shows whole columns does: both take their sides
//   across            a window carried to the display after this one, cycled there and carried
//                     back. On a machine with one display the session is told of two
//                     (FLIT_INSPECTION_SCREENS): the left three fifths and the right two fifths
//                     of it. The writes and the readings are real and the displays are not:
//                     nothing is learned of what macOS does when a window crosses from one
//                     display to another, of another scale on it, or of the Dock.
//   across-min        a window that will not go as narrow as the smaller display asks of it
//   late              a window that takes a change asked of it a moment later, as a window of
//                     an application that resizes it on a later turn of its own does: on its
//                     own through the single commands, carried to the other display, and paired
//   refusal           a window that will not move: every command refuses it and it stays
//   real              with --chrome: a TextEdit of the run with a synthetic document and a
//                     Chrome on a profile made for the run, each through the single commands,
//                     and the two of them paired
//
// A step that is not as expected is written as FAIL and the run goes on; a check that fails
// stops the sending. Results, the session's own output and summary.json are left in the folder
// given. The exit status is 0 when every step was as expected, 1 when one was not, 2 when the
// run stopped.

// The two product files name these when a command is shown as a row; the harness never shows
// one, so they are empty here.
struct ResultRow {
  init(id: String, title: String, subtitle: String, symbol: String, group: String, windowCommand: WindowCommand?) {}
}
enum Strings {
  static let commands = "命令"
  static let windowCommands = Array(repeating: ("", ""), count: 64)
}
/// The title of each command in the launcher, as the product has it.
let titles: [WindowCommand: String] = [
  .left: "左半屏", .right: "右半屏", .top: "上半屏", .bottom: "下半屏", .maximize: "最大化", .center: "居中",
  .restore: "恢复", .maxHeight: "最大高度", .maxWidth: "最大宽度", .fullScreen: "切换全屏",
  .previous: "移到上一个显示器", .next: "移到下一个显示器", .reasonable: "合理尺寸", .moveExact: "移动窗口…",
  .resizeExact: "调整窗口…", .minimizeAll: "最小化当前显示器所有窗口", .fixedCenter: "定宽居中",
  .swapSides: "左右互换", .splitLayout: "分屏布局", .saveLayout: "保存布局…", .layoutPresets: "布局预设",
]
struct Failure: Error, CustomStringConvertible { let description: String }
func fail(_ text: String) throws -> Never { throw Failure(description: text) }
func rectText(_ rect: CGRect) -> String {
  String(format: "(%.1f,%.1f,%.1f,%.1f)", rect.minX, rect.minY, rect.width, rect.height)
}

// MARK: Accessibility

func ax(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
  var value: AnyObject?
  guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
  return value
}
func axString(_ element: AXUIElement, _ attribute: String) -> String { ax(element, attribute) as? String ?? "" }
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

// MARK: Processes

func launch(_ executable: URL, _ arguments: [String], _ environment: [String: String], output: URL?) throws -> Process {
  let process = Process()
  process.executableURL = executable
  process.arguments = arguments
  var env = ProcessInfo.processInfo.environment
  for (key, value) in environment { env[key] = value }
  process.environment = env
  if let output {
    let handle = try FileHandle(forWritingTo: output)
    try handle.truncate(atOffset: 0)
    process.standardOutput = handle
    process.standardError = handle
  } else {
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
  }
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

// MARK: Keys

/// The hotkeys of a session, seeded into its own suite, never the user's: F20 with sets of
/// modifiers, none of which macOS or an application acts on, and none with Q in it. F20 alone
/// opens the launcher of the session.
let testKey = CGKeyCode(kVK_F20)
let bindings: [WindowCommand: UInt32] = [
  .left: UInt32(controlKey | optionKey | shiftKey | cmdKey),
  .right: UInt32(optionKey | shiftKey | cmdKey),
  .restore: UInt32(controlKey | shiftKey | cmdKey),
  .maximize: UInt32(controlKey | optionKey | cmdKey),
  .next: UInt32(controlKey | optionKey | shiftKey),
  .previous: UInt32(optionKey | cmdKey),
  .fixedCenter: UInt32(controlKey | cmdKey),
  .center: UInt32(optionKey | shiftKey),
]

enum Keys {
  static let `return`: CGKeyCode = 36, escape: CGKeyCode = 53, down: CGKeyCode = 125
  static let modifierKeys: [(key: CGKeyCode, flag: CGEventFlags, bit: UInt32)] = [
    (56, .maskShift, UInt32(shiftKey)), (58, .maskAlternate, UInt32(optionKey)),
    (59, .maskControl, UInt32(controlKey)), (55, .maskCommand, UInt32(cmdKey)),
  ]

  static func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) throws {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { try fail("no key event") }
    event.flags = flags
    try Halt.send(event, lettingGo: !down)
    lastOwnEvent = .now
    usleep(25_000)
  }

  /// A hotkey of the session, as the keyboard would send it: the modifier keys down as
  /// flags-changed events, the test key down and up, the modifiers up again. Nothing stays
  /// held whatever happens on the way.
  static func hotkey(_ bits: UInt32) async throws {
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    try await Task.sleep(for: .milliseconds(80))
    let keys = modifierKeys.filter { bits & $0.bit != 0 }
    var flags: CGEventFlags = []
    for key in keys { flags.insert(key.flag) }
    defer {
      var left = flags
      for key in keys.reversed() {
        left.remove(key.flag)
        if let event = CGEvent(keyboardEventSource: nil, virtualKey: key.key, keyDown: !left.isEmpty) {
          event.type = .flagsChanged
          event.flags = left
          try? Halt.send(event, lettingGo: true)
        }
      }
    }
    func changed(_ key: CGKeyCode, _ flags: CGEventFlags) throws {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: !flags.isEmpty) else {
        try fail("no flags-changed event")
      }
      event.type = .flagsChanged
      event.flags = flags
      try Halt.send(event, lettingGo: flags.isEmpty)
      lastOwnEvent = .now
      usleep(25_000)
    }
    var down: CGEventFlags = []
    for key in keys {
      down.insert(key.flag)
      try changed(key.key, down)
    }
    try post(testKey, down: true, flags: flags)
    try post(testKey, down: false, flags: flags)
    for key in keys.reversed() {
      down.remove(key.flag)
      try changed(key.key, down)
    }
    if !(try await wait(3) { modifiers() == 0 }) { try fail("a modifier is still held after a hotkey") }
  }
}

// MARK: The session

/// One launch of Flit: an inspection session with its own preference suite under an empty
/// home, seeded before the launch, and told the processes of the run.
final class Session {
  let process: Process
  let pid: pid_t
  let identifier: String
  let suite: String
  let home: URL
  let root: URL

  init(app: URL, out: URL, seed: [String: Any], told: [RunProcess], screens: String?) throws {
    identifier = UUID().uuidString
    suite = "Flit.Test." + identifier
    home = FileManager.default.temporaryDirectory.appending(path: "flit-hotkey-home-" + identifier, directoryHint: .isDirectory)
    root = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    // The suite is the session's own: it lives under its unique name among the user's
    // preference files, as with the other inspection sessions, and goes when the session ends.
    if let defaults = UserDefaults(suiteName: suite) {
      for (key, value) in seed { defaults.set(value, forKey: key) }
    }
    var environment = [
      "FLIT_INSPECTION_ID": identifier, "FLIT_TEST_BOARD": "Flit.Test." + identifier,
      "CFFIXED_USER_HOME": home.path, "FLIT_INSPECTION_HOTKEYS": "1",
      "FLIT_INSPECTION_SNAP_PIDS": told.map(\.named).sorted().joined(separator: ","),
    ]
    if let screens { environment["FLIT_INSPECTION_SCREENS"] = screens }
    process = try launch(
      app.appending(path: "Contents/MacOS/Flit"), ["--inspect-ui", "--system-only"], environment,
      output: out.appending(path: "session.log"))
    pid = process.processIdentifier
    for _ in 0..<100 {
      if ax(application, kAXWindowsAttribute) != nil { break }
      usleep(100_000)
    }
    // The session runs the file of the bundle, and the code the bundle was read with.
    guard let hash = cdhash(app.appending(path: "Contents/MacOS/Flit").path) else {
      process.terminate()
      throw Failure(description: "the code signature of the bundle cannot be read")
    }
    do { _ = try BundleProof.running(pid, app: app, cdhash: hash) } catch {
      process.terminate()
      throw Failure(description: "the session started is not the bundle given: \(error)")
    }
  }

  var application: AXUIElement { AXUIElementCreateApplication(pid) }
  var windows: [AXUIElement] { ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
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
  struct Row { let element: AXUIElement; let title: String; let frame: CGRect }
  /// The row buttons of the launcher list, top to bottom, each by the text it shows before
  /// its separator.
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
  /// The row chosen in the launcher, by the text it shows.
  var chosen: String? { rows().first { ax($0.element, kAXSelectedAttribute) != nil }?.title }
  /// The text of a notice the session shows, if any: a window of Flit's own, other than the
  /// panels and the settings, that holds a text.
  func notice() -> String? {
    let known = [panel].compactMap { $0 }
    for window in windows {
      guard !known.contains(where: { same(window, $0) }), axString(window, kAXTitleAttribute).contains("设置") == false
      else { continue }
      let texts = axAll(window, role: "AXStaticText").map { axString($0, kAXValueAttribute) }.filter { !$0.isEmpty }
      if !texts.isEmpty { return texts.joined(separator: " | ") }
    }
    return nil
  }
  /// The settings window the session opens at its start, closed by its own close button.
  func closeSettings() async throws {
    for window in windows where axString(window, kAXTitleAttribute).contains("设置") {
      for button in axChildren(window) where axString(button, kAXSubroleAttribute) == "AXCloseButton" {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
    }
    _ = try await wait(5) { !self.windows.contains { axString($0, kAXTitleAttribute).contains("设置") } }
  }
  /// Quits through Flit's own status menu item, addressed to this session by its process; a
  /// session that does not go is terminated. What the session wrote goes with it.
  func quit() {
    let item = axElement(application, kAXMenuBarAttribute).flatMap {
      axAll($0, role: "AXMenuBarItem").first { axString($0, kAXTitleAttribute).contains("退出") }
    }
    if let item { AXUIElementPerformAction(item, kAXPressAction as CFString) }
    for _ in 0..<100 where process.isRunning { usleep(100_000) }
    if process.isRunning { process.terminate() }
    for _ in 0..<100 where process.isRunning { usleep(100_000) }
    for path in [root.path, home.path] {
      _ = chmod(path, 0o700)
      try? FileManager.default.removeItem(atPath: path)
    }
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

// MARK: Windows

/// The windows a run drives, by number: those of the fixture, or of applications started for
/// the run and nowhere else, so that the ones the person using the machine has open are never
/// addressed. Each is kept by the element the run first saw for it.
protocol Windows: AnyObject {
  var count: Int { get }
  /// The process of a window.
  func owner(_ index: Int) -> pid_t
  /// Whether the process under the number of a window is the one the run started for it.
  func holds(_ index: Int) -> Bool
  func application(_ index: Int) -> AXUIElement
  /// The window that has the keyboard in the application of a window.
  func focused(_ index: Int) -> AXUIElement?
  func element(_ index: Int) throws -> AXUIElement
  /// The window server's number of a window, where it lists it.
  func windowNumber(_ index: Int) -> Int?
  func frame(_ index: Int) -> CGRect
  /// Brings a window to the front as the key window of the frontmost application.
  func front(_ index: Int) async throws
  /// Puts a window at a frame nothing asked Flit for, with the origin at the top left.
  func place(_ index: Int, _ rect: CGRect) async throws
  /// How many times the frame of a window was set from outside its application; nil where it
  /// is not counted.
  func outsideWrites(_ index: Int) async throws -> Int?
  func close()
}

extension Windows {
  func outsideWrites(_ index: Int) async throws -> Int? { nil }
}


/// A window the fixture shows: how large its content starts, and what it will not do.
struct Spec {
  var size: CGSize
  var minWidth: Int? = nil
  var maxWidth: Int? = nil
  var grid: Double? = nil
  /// Keeps its top left: a size asked of it takes, a place does not.
  var pinned = false
  /// How long a change asked from outside waits before it takes.
  var lag: Double? = nil
  init(
    width: CGFloat, height: CGFloat, minWidth: Int? = nil, maxWidth: Int? = nil, grid: Double? = nil, pinned: Bool = false,
    lag: Double? = nil
  ) {
    size = CGSize(width: width, height: height)
    self.minWidth = minWidth
    self.maxWidth = maxWidth
    self.grid = grid
    self.pinned = pinned
    self.lag = lag
  }
}

/// One process of the fixture and the document windows it was asked for, "A" first, by number.
final class Fixture: Windows {
  let process: Process
  let pid: pid_t
  let commands: URL
  let count: Int
  let titles: [String]
  private var first: [Int: AXUIElement] = [:]
  /// The process as the run started it: it is ended by its number only while it is still that process.
  let identity: RunProcess?
  let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0

  /// Each window starts at a place of its own, in AppKit coordinates, none of them past the
  /// edges of the main display.
  init(app: URL, folder: URL, specs: [Spec], top: CGFloat = 200, left: CGFloat = 300) throws {
    count = specs.count
    commands = folder.appending(path: "commands")
    try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
    var environment = ["FLIT_TILE_COMMANDS": commands.path, "FLIT_TILE_EXACT": "1"]
    titles = specs.indices.map { "Flit Tile Fixture " + Self.letter($0) }
    for (index, spec) in specs.enumerated() {
      let key = Self.letter(index)
      // The content rectangle lies under the title bar of the window.
      let y = primaryTop - top - 60 * CGFloat(index) - spec.size.height - 28
      environment["FLIT_TILE_RECT_\(key)"] = String(
        format: "%.0f,%.0f,%.0f,%.0f", left + 560 * CGFloat(index), y, spec.size.width, spec.size.height)
      environment["FLIT_TILE_MIN_WIDTH_\(key)"] = String(spec.minWidth ?? 160)
      if let widest = spec.maxWidth { environment["FLIT_TILE_MAX_WIDTH_\(key)"] = String(widest) }
      if let grid = spec.grid { environment["FLIT_TILE_GRID_\(key)"] = String(grid) }
      if spec.pinned { environment["FLIT_TILE_PINNED_\(key)"] = "1" }
      if let lag = spec.lag { environment["FLIT_TILE_LAG_\(key)"] = String(lag) }
    }
    process = try launch(app.appending(path: "Contents/MacOS/FlitTileFixture"), [], environment, output: nil)
    pid = process.processIdentifier
    identity = RunProcess.of(pid)
  }

  static func letter(_ index: Int) -> String { String(UnicodeScalar(UnicodeScalar("A").value + UInt32(index))!) }

  func owner(_ index: Int) -> pid_t { pid }
  func holds(_ index: Int) -> Bool { RunProcess.of(pid) == identity }
  func application(_ index: Int) -> AXUIElement { AXUIElementCreateApplication(pid) }
  func focused(_ index: Int) -> AXUIElement? { axElement(application(index), kAXFocusedWindowAttribute) }
  /// The windows of the fixture by their titles, each as the run first saw it.
  private func found() -> [Int: AXUIElement] {
    let windows = ax(application(0), kAXWindowsAttribute) as? [AXUIElement] ?? []
    var result: [Int: AXUIElement] = [:]
    for (index, title) in titles.enumerated() {
      if let window = windows.first(where: { axString($0, kAXTitleAttribute) == title }) { result[index] = window }
    }
    return result
  }
  /// The element of a window: the one the run first saw under its title, still open.
  func element(_ index: Int) throws -> AXUIElement {
    guard titles.indices.contains(index) else { try fail("no window \(index) was asked for") }
    if let seen = first[index] {
      guard found()[index].map({ same($0, seen) }) == true else {
        try fail("window \(index) is not the window the run first saw")
      }
      return seen
    }
    guard let element = found()[index] else { try fail("window \(index) of the fixture is not open") }
    first[index] = element
    return element
  }
  func windowNumber(_ index: Int) -> Int? {
    guard let element = try? element(index) else { return nil }
    let frame = axFrame(element)
    return onScreen().first { $0.pid == pid && $0.layer == 0 && $0.frame.isNear(frame) }.map { Int($0.id) }
  }
  func frame(_ index: Int) -> CGRect { (try? element(index)).map(axFrame) ?? .zero }
  func front(_ index: Int) async throws {
    let expected = try element(index)
    var reply = ""
    for _ in 0..<3 {
      reply = try await command("front \(index)")
      if try await wait(4, {
        self.focused(index).map { same($0, expected) } == true
          && NSWorkspace.shared.frontmostApplication?.processIdentifier == self.pid
      }) { return }
    }
    try fail("window \(index) did not become the key window of the frontmost fixture: '\(reply)', the application in front is \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) and the fixture is \(pid)")
  }
  func command(_ text: String) async throws -> String {
    let reply = commands.appending(path: "reply")
    try? FileManager.default.removeItem(at: reply)
    try text.write(to: commands.appending(path: "cmd"), atomically: true, encoding: .utf8)
    for _ in 0..<200 {
      if let value = try? String(contentsOf: reply, encoding: .utf8) { return value }
      try watchInput()
      try await Task.sleep(for: .milliseconds(40))
    }
    try fail("the fixture did not answer '\(text)'")
  }
  func outsideWrites(_ index: Int) async throws -> Int? {
    let parts = (try await command("writes \(index)")).split(separator: ",").compactMap { Int($0) }
    guard parts.count == 4 else { try fail("no count from the fixture") }
    return parts[2]
  }
  func place(_ index: Int, _ rect: CGRect) async throws {
    let top = primaryTop - rect.maxY
    let reply = try await command(String(format: "place %d %.0f,%.0f,%.0f,%.0f", index, rect.minX, top, rect.width, rect.height))
    guard reply == "placed" else { try fail("the fixture did not place window \(index): \(reply)") }
  }
  /// Asked to end first, by a command of its own: ended by a signal, it leaves a prompt of
  /// macOS on the desktop that says it quit unexpectedly.
  func close() {
    try? "quit all".write(to: commands.appending(path: "cmd"), atomically: true, encoding: .utf8)
    for _ in 0..<50 where process.isRunning { usleep(20_000) }
    if process.isRunning, RunProcess.of(pid) == identity { process.terminate() }
    for _ in 0..<100 where process.isRunning { usleep(20_000) }
  }
}

/// Windows of two real applications, each started for this run and nowhere else: a TextEdit of
/// its own with one synthetic document (number 0), and a Chrome with a profile made for the run
/// showing two windows of one synthetic page (numbers 1 and 2). Each is found again by its
/// process, never by its title.
final class Real: Windows {
  let count = 3
  let textEdit: pid_t
  let chrome: Process
  let chromeApp: URL
  /// The two processes the run started, the editor first and the browser second.
  var started: [RunProcess] = []
  let profile: URL
  let pages: URL
  private var first: [Int: AXUIElement] = [:]

  /// The page both Chrome windows show: a title they share, and a field that holds its focus.
  static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>Flit 热键验收页</title>
    <style>body{font:20px -apple-system;background:#ffefd9;margin:48px;color:#333}
    input{font:28px -apple-system;width:80%;height:48px;margin-top:24px}</style></head>
    <body><h1>Flit 热键验收页</h1><p>只用于快捷键验收的合成页面，不读取任何真实内容。</p>
    <input title="probe" aria-label="probe" autofocus></body></html>
    """
  /// The document TextEdit shows, as a file of the run: sentences of a text that never existed.
  static let document: String = {
    var lines = ["合成文稿 T", "Flit 快捷键验收用的占位文稿，不含任何真实内容。", ""]
    for number in 1...8 { lines.append("\(number). 这一段文字只用来占位，让窗口里有一点可以辨认的内容。") }
    return lines.joined(separator: "\n")
  }()

  init(folder: URL, chromeApp: URL) throws {
    self.chromeApp = chromeApp
    profile = folder.appending(path: "chrome-profile", directoryHint: .isDirectory)
    pages = folder.appending(path: "pages", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
    let page = pages.appending(path: "page.html")
    try Self.page.write(to: page, atomically: true, encoding: .utf8)
    // A file of the run, not a new document: TextEdit keeps a new document of this Mac in the
    // person's iCloud Drive. The state of the person's own TextEdit is not restored here.
    let document = folder.appending(path: "Flit 热键合成文稿.txt")
    try Self.document.write(to: document, atomically: true, encoding: .utf8)
    textEdit = try Self.openNewInstance("com.apple.TextEdit", ["-ApplePersistenceIgnoreState", "YES"], document: document)
    chrome = try launch(chromeApp.appending(path: "Contents/MacOS/Google Chrome"), [
      "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "--disable-sync",
      "--disable-background-networking", "--window-position=1000,180", "--window-size=800,660",
      "--new-window", page.absoluteString,
    ], [:], output: nil)
    guard let editor = RunProcess.of(textEdit), let browser = RunProcess.of(chrome.processIdentifier) else {
      throw Failure(description: "could not read when a process of the run started")
    }
    started = [editor, browser]
  }

  /// The second window is asked of the browser once its first is up: a launch with the same
  /// profile hands its page to the process that is running and ends.
  func secondWindow() async throws {
    let second = try launch(chromeApp.appending(path: "Contents/MacOS/Google Chrome"), [
      "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check",
      "--window-position=760,340", "--window-size=800,660",
      "--new-window", pages.appending(path: "page.html").absoluteString,
    ], [:], output: nil)
    for _ in 0..<200 where second.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    if second.isRunning { second.terminate() }
  }

  /// Another instance of an application that may be running already, started by LaunchServices
  /// as from the Finder and told from the others by its process number.
  static func openNewInstance(_ bundle: String, _ arguments: [String], document: URL? = nil) throws -> pid_t {
    func running() throws -> [pid_t] {
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle),
        let name = Bundle(url: url)?.executablePath?.split(separator: "/").last
      else { return [] }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
      process.arguments = ["-x", String(name)]
      let pipe = Pipe()
      process.standardOutput = pipe
      try process.run()
      process.waitUntilExit()
      let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
      return text.split(separator: "\n").compactMap { pid_t($0) }
    }
    let before = Set(try running())
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-n", "-b", bundle] + (document.map { [$0.path] } ?? []) + ["--args"] + arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { try fail("could not start another instance of \(bundle)") }
    for _ in 0..<100 {
      if let started = try running().first(where: { !before.contains($0) }) { return started }
      usleep(50_000)
    }
    try fail("no new process of \(bundle)")
  }

  func owner(_ index: Int) -> pid_t { index == 0 ? textEdit : chrome.processIdentifier }
  func holds(_ index: Int) -> Bool {
    guard let record = index == 0 ? started.first : started.last, let now = RunProcess.of(owner(index)) else { return false }
    return record == now
  }
  func application(_ index: Int) -> AXUIElement { AXUIElementCreateApplication(owner(index)) }
  func focused(_ index: Int) -> AXUIElement? { axElement(application(index), kAXFocusedWindowAttribute) }
  /// The ordinary windows of the process of a window.
  private func ordinary(_ index: Int) -> [AXUIElement] {
    (ax(application(index), kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
      axString($0, kAXSubroleAttribute) == "AXStandardWindow"
    }
  }
  private func found(_ index: Int) -> AXUIElement? {
    // Asked of the process the run started only: under its number there may be another since.
    guard holds(index) else { return nil }
    if index == 0 { return ordinary(0).first { axString($0, kAXTitleAttribute) != "打开" } }
    let shown = ordinary(index).filter { axString($0, kAXTitleAttribute).contains("Flit 热键验收页") }
    // The newest window may come first in the list: the second is the one that is not the first.
    return index == 1 ? shown.first : shown.first { !same($0, first[1]) }
  }
  func element(_ index: Int) throws -> AXUIElement {
    guard count > index else { try fail("no window \(index) was asked for") }
    if let seen = first[index] {
      guard axString(seen, kAXRoleAttribute) == "AXWindow" else { try fail("window \(index) is no longer a window") }
      return seen
    }
    guard let element = found(index) else { try fail("window \(index) of the applications of the run is not open") }
    first[index] = element
    return element
  }
  /// What the process of a window shows, by role and subrole only, for a run that cannot
  /// find the window: never a title, which may be the person's own.
  private func shown(_ index: Int) -> String {
    let list = ax(application(index), kAXWindowsAttribute) as? [AXUIElement] ?? []
    var lines: [String] = []
    for window in list {
      let title = axString(window, kAXTitleAttribute)
      let named = index == 0 || title.contains("Flit 热键验收页") ? title : "<another title>"
      lines.append(axString(window, kAXRoleAttribute) + "/" + axString(window, kAXSubroleAttribute) + "/" + named)
    }
    return lines.joined(separator: "; ")
  }
  func windowNumber(_ index: Int) -> Int? {
    guard let element = try? element(index) else { return nil }
    let frame = axFrame(element), process = owner(index)
    return onScreen().first { $0.pid == process && $0.layer == 0 && $0.frame.isNear(frame) }.map { Int($0.id) }
  }
  func frame(_ index: Int) -> CGRect { (try? element(index)).map(axFrame) ?? .zero }

  func front(_ index: Int) async throws {
    // A real application takes a moment to show the window it was started for.
    guard try await wait(20, { (try? self.element(index)) != nil }) else {
      try fail("window \(index) of the applications of the run is not open: \(shown(index))")
    }
    let expected = try element(index)
    guard let running = NSRunningApplication(processIdentifier: owner(index)) else {
      try fail("no application for window \(index)")
    }
    running.activate()
    AXUIElementPerformAction(expected, kAXRaiseAction as CFString)
    AXUIElementSetAttributeValue(expected, kAXMainAttribute as CFString, kCFBooleanTrue)
    guard try await wait(6, {
      NSWorkspace.shared.frontmostApplication?.processIdentifier == self.owner(index) && same(self.focused(index), expected)
    }) else {
      try fail("window \(index) did not become the key window of the frontmost application: frontmost \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), key \(self.focused(index).map { axString($0, kAXRoleAttribute) } ?? "none")")
    }
    // A real application settles its windows for a moment after it comes to the front.
    try await Task.sleep(for: .milliseconds(800))
  }
  /// Sets a window's frame through accessibility, as the product does.
  func place(_ index: Int, _ rect: CGRect) async throws {
    let element = try self.element(index)
    var origin = CGPoint(x: rect.minX, y: rect.minY), size = rect.size
    guard let point = AXValueCreate(.cgPoint, &origin), let dimensions = AXValueCreate(.cgSize, &size) else {
      try fail("no value for a frame")
    }
    AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, point)
    AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions)
    _ = try await wait(4) { axFrame(element).isNear(rect) }
  }

  /// Closes the document without keeping it, then ends both processes by a signal: neither is
  /// asked to quit, so neither writes a session state over the one already saved.
  func close() {
    if let document = try? element(0), let running = NSRunningApplication(processIdentifier: textEdit), holds(0) {
      running.activate()
      for button in axChildren(document) where axString(button, kAXSubroleAttribute) == "AXCloseButton" {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
      // A document that was changed asks whether to keep it. The answer is not to.
      let answers: Set<String> = ["不存储", "删除", "Don’t Save", "Don't Save", "Delete", "不保存"]
      for _ in 0..<80 {
        let buttons = ((ax(document, "AXSheets") as? [AXUIElement]) ?? []).flatMap { axAll($0, role: "AXButton") }
        if let answer = buttons.first(where: { answers.contains(axString($0, kAXTitleAttribute)) }) {
          AXUIElementPerformAction(answer, kAXPressAction as CFString)
          break
        }
        usleep(100_000)
      }
      for _ in 0..<50 where axString(document, kAXRoleAttribute) == "AXWindow" { usleep(100_000) }
    }
    // By its number only while the process under it is the one the run started.
    if holds(0) { kill(textEdit, SIGTERM) }
    if holds(1) { chrome.terminate() }
    for _ in 0..<200 where (0..<count).contains(where: { holds($0) && kill(owner($0), 0) == 0 }) { usleep(100_000) }
    try? FileManager.default.removeItem(at: profile)
    try? FileManager.default.removeItem(at: pages)
  }
}

// MARK: Steps

enum Route: String { case hotkey, launcher }

struct Record: Codable {
  let config: String
  let step: Int
  let window: Int
  let command: String
  let route: String
  let before: [Double]
  let after: [Double]
  let notice: String?
  let expected: String
  let passed: Bool
  let said: String
}

/// What a step is to end with: a frame (and where the other windows are to stand), a frame
/// with another window taking the rest of the width, the frame it began with, or a notice.
enum Expectation {
  case frame(CGRect, others: [Int: CGRect] = [:], within: CGFloat = 2)
  case sharing(CGRect, other: Int, rest: (CGFloat) -> CGRect, within: CGFloat = 2)
  case stays
  case notice(String)

  var said: String {
    switch self {
    case .frame(let rect, let others, _):
      return "at \(rectText(rect))" + (others.isEmpty ? "" : ", the other \(others.sorted { $0.key < $1.key }.map { "\(rectText($0.value))" }.joined(separator: " "))")
    case .sharing(let rect, let other, _, _): return "at \(rectText(rect)), window \(other) the rest of the width"
    case .stays: return "where it was, nothing said"
    case .notice(let text): return "the notice \(text)"
    }
  }

  /// Nil when the windows are as expected, else what is wrong.
  func judge(before: CGRect, after: CGRect, notice: String?, windows: Windows) -> String? {
    func near(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat) -> Bool {
      abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
        && abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
    }
    switch self {
    case .frame(let rect, let others, let tolerance):
      if let notice { return "said \(notice)" }
      if !near(after, rect, tolerance) { return "at \(rectText(after))" }
      for (index, other) in others.sorted(by: { $0.key < $1.key }) {
        let frame = windows.frame(index)
        if !near(frame, other, tolerance) { return "window \(index) at \(rectText(frame))" }
      }
      return nil
    case .sharing(let rect, let other, let rest, let tolerance):
      if let notice { return "said \(notice)" }
      if !near(after, rect, tolerance) { return "at \(rectText(after))" }
      let frame = windows.frame(other)
      return near(frame, rest(after.width), tolerance) ? nil : "window \(other) at \(rectText(frame))"
    case .stays:
      if let notice { return "said \(notice)" }
      return after == before ? nil : "moved to \(rectText(after))"
    case .notice(let text):
      if after != before { return "moved to \(rectText(after))" }
      return notice?.hasPrefix(text) == true ? nil : "said \(notice ?? "nothing")"
    }
  }
}

final class Run {
  let app: URL
  let out: URL
  let only: [String]
  let chrome: URL?
  var scope = RunScope()
  var session: Session!
  var records: [Record] = []
  var failures = 0
  var steps = 0
  var log: FileHandle?
  /// What the run started and has not ended, newest last: a session over the windows it was
  /// told of. Ended when a configuration is done, and when the run stops, however it stops.
  var opened: [() -> Void] = []

  init(app: URL, out: URL, only: [String], chrome: URL?) {
    self.app = app
    self.out = out
    self.only = only
    self.chrome = chrome
  }

  func wanted(_ config: String) -> Bool { only.isEmpty || only.contains(config) }

  /// Ends what was started last: the session of the configuration that is done.
  func done() { if !opened.isEmpty { opened.removeLast()() } }
  /// Ends everything the run started, newest first.
  func cleanup() { while !opened.isEmpty { opened.removeLast()() } }

  func note(_ text: String) {
    print(text)
    fflush(stdout)
    if let data = text.data(using: .utf8) { log?.write(data); log?.write("\n".data(using: .utf8)!) }
  }

  /// Starts a session for a configuration: seeded with its settings and told the processes of
  /// its windows, with its settings window closed.
  func start(_ config: String, windows: Windows, settings: [String: Any], screens: String?) async throws {
    var told: [RunProcess] = []
    for index in 0..<windows.count {
      guard windows.holds(index), let process = RunProcess.of(windows.owner(index)) else {
        try fail("the process of window \(index) is not the one the run started")
      }
      scope.started(process)
      told.append(process)
    }
    let session = try Session(app: app, out: out, seed: seed(settings), told: told, screens: screens)
    self.session = session
    opened.append { session.quit() }
    try await session.closeSettings()
    note("scenario \(config): session \(session.pid), told of \(told.map { String($0.pid) }.joined(separator: ","))")
  }

  /// Sends a command to a window by a route, after the checks that go before every key, and
  /// writes down what it did. A step that is not as expected is written as FAIL; the run goes
  /// on. A check that fails stops the sending.
  func step(
    _ config: String, _ windows: Windows, window: Int, _ command: WindowCommand, route: Route = .hotkey,
    expectation: (CGRect) -> Expectation
  ) async throws {
    try await windows.front(window)
    let element = try windows.element(window)
    // The process is the one the run started; the application in front is that process and the
    // window the step is about is its key window; no modifier is held and nobody else is typing.
    guard scope.holds(process: windows.owner(window)), windows.holds(window) else {
      try fail("stopped: the process under \(windows.owner(window)) is not the one the run started")
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == windows.owner(window),
      let key = windows.focused(window), same(key, element)
    else {
      try fail("stopped: the application in front is \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), and the key window of the process \(windows.owner(window)) is not window \(window)")
    }
    // Its number in the window server is one the run saw, where the server lists it.
    if let number = windows.windowNumber(window) { scope.saw(window: UInt32(number)) }
    guard modifiers() == 0 else { try fail("stopped: a modifier is held") }
    try watchInput()
    _ = try await wait(5) { self.session.notice() == nil }
    let before = axFrame(element)
    let want = expectation(before)
    let writes = try? await windows.outsideWrites(window)
    if route == .hotkey {
      try await Keys.hotkey(bindings[command] ?? 0)
    } else {
      try await launcher(command)
    }
    // What the session said, if anything, and where the window came to rest.
    var notice: String?
    for _ in 0..<30 {
      if notice == nil, let shown = session.notice() { notice = shown }
      try watchInput()
      try await Task.sleep(for: .milliseconds(40))
    }
    var last = axFrame(element), stable = 0
    for _ in 0..<50 {
      try watchInput()
      try await Task.sleep(for: .milliseconds(80))
      if notice == nil, let shown = session.notice() { notice = shown }
      let now = axFrame(element)
      stable = now == last ? stable + 1 : 0
      last = now
      if stable >= 3 { break }
    }
    let after = axFrame(element)
    let wrong = want.judge(before: before, after: after, notice: notice, windows: windows)
    let passed = wrong == nil
    if !passed { failures += 1 }
    steps += 1
    var text = "\(passed ? "PASS" : "FAIL") \(config) \(command.id) by \(route.rawValue), window \(window): \(rectText(before)) → \(rectText(after))"
    if let notice { text += ", said \(notice)" }
    if let writes, let again = try? await windows.outsideWrites(window) { text += "; set from outside \(again - writes)" }
    note(text + "; expected \(want.said): \(passed ? "as expected" : "FAIL, \(wrong ?? "")")")
    records.append(
      Record(
        config: config, step: steps, window: window, command: command.id, route: route.rawValue,
        before: [before.minX, before.minY, before.width, before.height],
        after: [after.minX, after.minY, after.width, after.height], notice: notice, expected: want.said,
        passed: passed, said: passed ? "as expected" : (wrong ?? "")))
  }

  /// A command by the launcher: opened by its own hotkey, reached with the down arrow, one row
  /// at a time and read each time, and let to Return only where the row chosen is that
  /// command's. Nothing is typed: an input method of the machine would take the letters.
  private func launcher(_ command: WindowCommand) async throws {
    try await Keys.hotkey(0)
    guard try await wait(2, { self.session.focused }) else {
      try fail("stopped: the keyboard focus is not Flit's search field")
    }
    let title = titles[command] ?? ""
    for _ in 0..<40 {
      try watchInput()
      if session.chosen == title {
        try Keys.post(Keys.return, down: true)
        try Keys.post(Keys.return, down: false)
        _ = try await wait(3) { self.session.panel == nil }
        return
      }
      // A row of an application is passed by; Return is let only at the command's own row.
      guard session.focused else { break }
      try Keys.post(Keys.down, down: true)
      try Keys.post(Keys.down, down: false)
      try await Task.sleep(for: .milliseconds(120))
    }
    try Keys.post(Keys.escape, down: true)
    try Keys.post(Keys.escape, down: false)
    try fail("stopped: the launcher does not come to '\(title)' by its arrows: chosen \(session.chosen ?? "nothing")")
  }
}

// MARK: Configurations

extension ScreenArea {
  /// The screens the machine has, as window management sees them.
  static func now() -> [ScreenArea] {
    guard let primary = NSScreen.screens.first else { return [] }
    return NSScreen.screens.map {
      ScreenArea.fromAppKit(frame: $0.frame, visible: $0.visibleFrame, primaryTop: primary.frame.maxY)
    }
  }
}

/// The seed of a session from the settings a configuration asks for.
func seed(_ settings: [String: Any]) -> [String: Any] {
  var shortcuts: [String: Any] = ["launcher": ["code": Int(testKey), "modifiers": 0, "label": "F20"]]
  for (command, bits) in bindings {
    shortcuts[command.id] = ["code": Int(testKey), "modifiers": Int(bits), "label": "F20"]
  }
  var seed: [String: Any] = [
    "shortcuts": try! JSONSerialization.data(withJSONObject: shortcuts),
    "historyShortcutInstalled": try! JSONEncoder().encode(true),
  ]
  for (key, value) in settings { seed[key] = value }
  return seed
}

let unsupported = "当前窗口不支持此调整"
let margins: [String: Any] = ["edge": 8, "gap": 12, "animate": true, "snapDragging": true]

extension Run {
  func options(_ settings: [String: Any]) -> WindowOptions {
    var options = WindowOptions(
      edge: CGFloat(settings["edge"] as? Int ?? 0), gap: CGFloat(settings["gap"] as? Int ?? 0),
      animate: settings["animate"] as? Bool ?? false)
    options.loadWidths(UserDefaults(suiteName: session.suite) ?? .standard)
    return options
  }
  func side(_ screen: ScreenArea, _ command: WindowCommand, width: CGFloat, options: WindowOptions) -> CGRect {
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    return screen.anchored(command, size: CGSize(width: width, height: region.height), edge: options.edge)!
  }
  func width(_ available: CGFloat, _ command: WindowCommand, step: Int, options: WindowOptions) -> CGFloat {
    options.sideWidths.width(available, step: step, command: command)
  }

  /// One window through the left cycle four times round, restored after each command that
  /// moved it, the right side, the center and the width cycle of the center.
  func single(_ config: String, _ windows: Windows, window: Int, screens: [ScreenArea], options: WindowOptions, route: Route = .hotkey) async throws {
    let screen = screens[0]
    let original = windows.frame(window)
    func target(_ command: WindowCommand, _ before: CGRect, step: Int = 0) -> CGRect {
      screen.target(
        command, original: before, edge: options.edge, gap: options.gap, step: step,
        widths: command == .fixedCenter ? options.centerWidths : options.sideWidths)!
    }
    for index in 0..<4 {
      try await step(config, windows, window: window, .left, route: route) { before in .frame(target(.left, before, step: index)) }
    }
    try await step(config, windows, window: window, .restore, route: route) { _ in .frame(original) }
    try await step(config, windows, window: window, .maximize, route: route) { before in .frame(target(.maximize, before)) }
    try await step(config, windows, window: window, .restore, route: route) { _ in .frame(original) }
    try await step(config, windows, window: window, .right, route: route) { before in .frame(target(.right, before)) }
    try await step(config, windows, window: window, .center, route: route) { before in .frame(target(.center, before)) }
    try await step(config, windows, window: window, .restore, route: route) { before in .frame(target(.right, before)) }
    for index in 0..<3 {
      try await step(config, windows, window: window, .fixedCenter, route: route) { before in
        .frame(target(.fixedCenter, before, step: index))
      }
    }
    try await step(config, windows, window: window, .restore, route: route) { before in .frame(target(.right, before)) }
  }

  /// Two windows put on the two sides by Flit, so that they are a pair. `secondWidth` is how
  /// wide the second one keeps when asked for its side.
  func paired(
    _ config: String, _ windows: Windows, first: Int, second: Int, screens: [ScreenArea], options: WindowOptions,
    secondWidth: (CGFloat) -> CGFloat = { $0 }, within: CGFloat = 2
  ) async throws {
    let screen = screens[0]
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let available = region.width - options.gap
    let left = side(screen, .left, width: width(available, .left, step: 0, options: options), options: options)
    try await step(config, windows, window: first, .left) { _ in .frame(left) }
    let asked = width(available, .right, step: 0, options: options)
    try await step(config, windows, window: second, .right) {
      _ in .frame(self.side(screen, .right, width: secondWidth(asked), options: options), others: [first: left], within: within)
    }
  }

  func pair(_ config: String, _ windows: Windows, screens: [ScreenArea], options: WindowOptions) async throws {
    let screen = screens[0]
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let available = region.width - options.gap
    let original = [windows.frame(0), windows.frame(1)]
    try await paired(config, windows, first: 0, second: 1, screens: screens, options: options)
    // The step that is the layout already there moves nothing.
    try await step(config, windows, window: 0, .left) { _ in .stays }
    let third = width(available, .left, step: 1, options: options)
    try await step(config, windows, window: 0, .left) { _ in
      .frame(self.side(screen, .left, width: third, options: options),
        others: [1: self.side(screen, .right, width: available - third, options: options)])
    }
    let two = width(available, .left, step: 2, options: options)
    try await step(config, windows, window: 0, .left) { _ in
      .frame(self.side(screen, .left, width: two, options: options),
        others: [1: self.side(screen, .right, width: available - two, options: options)])
    }
    // From the other window: its own cycle starts at its first step, the first window taking
    // the rest, and goes on from there.
    let half = width(available, .right, step: 0, options: options)
    try await step(config, windows, window: 1, .right) {
      _ in .sharing(
        self.side(screen, .right, width: half, options: options), other: 0,
        rest: { kept in self.side(screen, .left, width: available - kept, options: options) })
    }
    let thirdRight = width(available, .right, step: 1, options: options)
    try await step(config, windows, window: 1, .right) { _ in
      .frame(self.side(screen, .right, width: thirdRight, options: options),
        others: [0: self.side(screen, .left, width: available - thirdRight, options: options)])
    }
    try await step(config, windows, window: 0, .restore) { _ in .frame(original[0], others: [1: original[1]]) }
  }

  /// A pair whose second window keeps a width of its own: no wider than `widest` where that is
  /// more than nothing, and on a grid of `grid` where it has one. It takes what it can of the
  /// rest at its edge, the first cycles on, nothing is refused, and one restore puts both back.
  func pairKeeps(
    _ config: String, _ windows: Windows, screens: [ScreenArea], options: WindowOptions,
    widest: CGFloat, grid: CGFloat
  ) async throws {
    let screen = screens[0]
    let within: CGFloat = grid > 0 ? grid : 2
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let available = region.width - options.gap
    let original = [windows.frame(0), windows.frame(1)]
    // What the fixture keeps of a share asked for on the right.
    func kept(_ share: CGFloat) -> CGRect {
      var frame = side(screen, .right, width: widest > 0 ? min(share, widest) : share, options: options)
      if grid > 0 {
        func snap(_ value: CGFloat) -> CGFloat { (value / grid).rounded() * grid }
        frame = CGRect(x: snap(frame.minX), y: snap(frame.minY), width: snap(frame.width), height: snap(frame.height))
      }
      return frame
    }
    try await paired(config, windows, first: 0, second: 1, screens: screens, options: options, within: within)
    // The step that is the layout already there moves nothing.
    try await step(config, windows, window: 0, .left) { _ in .stays }
    for index in 1...2 {
      let mine = width(available, .left, step: index, options: options)
      try await step(config, windows, window: 0, .left) { _ in
        .frame(self.side(screen, .left, width: mine, options: options),
          others: [1: kept(available - mine)], within: within)
      }
    }
    // From the other window: its own cycle starts at its first step, the first window taking
    // the rest of what it keeps.
    try await step(config, windows, window: 1, .right) {
      _ in .sharing(
        kept(width(available, .right, step: 0, options: options)), other: 0,
        rest: { keptWidth in self.side(screen, .left, width: available - keptWidth, options: options) },
        within: within)
    }
    try await step(config, windows, window: 0, .restore) { _ in
      .frame(original[0], others: [1: original[1]], within: within)
    }
  }

  /// A pair whose second window cannot follow the first: the first cycles on its own, the
  /// second stays where Flit left it, and nothing is refused. `before`: what is done to the
  /// second window once it is placed. `together`: whether one restore puts both back.
  func pairOther(
    _ config: String, _ windows: Windows, screens: [ScreenArea], options: WindowOptions, within: CGFloat = 2,
    before: () async throws -> Void = {}, together: Bool
  ) async throws {
    let screen = screens[0]
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    let available = region.width - options.gap
    let original = [windows.frame(0), windows.frame(1)]
    try await paired(config, windows, first: 0, second: 1, screens: screens, options: options, within: within)
    let right = windows.frame(1)
    try await before()
    try await step(config, windows, window: 0, .left) { _ in .stays }
    let third = width(available, .left, step: 1, options: options)
    try await step(config, windows, window: 0, .left) { _ in
      .frame(self.side(screen, .left, width: third, options: options), others: [1: right], within: within)
    }
    let two = width(available, .left, step: 2, options: options)
    try await step(config, windows, window: 0, .left) { _ in
      .frame(self.side(screen, .left, width: two, options: options), others: [1: right], within: within)
    }
    // The second window takes its first step again, and the first gives it the rest of the width.
    let asked = width(available, .right, step: 0, options: options)
    try await step(config, windows, window: 1, .right) {
      _ in .sharing(
        self.side(screen, .right, width: asked, options: options), other: 0,
        rest: { kept in self.side(screen, .left, width: available - kept, options: options) }, within: within)
    }
    let back: Expectation = together ? .frame(original[0], others: [1: original[1]]) : .frame(original[0], others: [1: right])
    try await step(config, windows, window: 0, .restore) { _ in back }
  }

  /// A window carried to the display after this one, cycled there, and carried back; from
  /// there, carried on to the first again. `kept`: the width it keeps when that display asks
  /// for less, if it will not go as small as that.
  func across(_ config: String, _ windows: Windows, screens: [ScreenArea], options: WindowOptions, kept: CGFloat? = nil) async throws {
    guard screens.count > 1 else { try fail("the session was not told of a second display") }
    let here = screens[0], there = screens[1]
    let original = windows.frame(0)
    let asked = here.move(original, to: there, edge: options.edge)
    let carried = kept.map { here.move(original, to: there, edge: options.edge, size: CGSize(width: $0, height: asked.height)) } ?? asked
    note("scenario \(config): window 0 starts at \(rectText(original)); told of \(rectText(here.frame)) and \(rectText(there.frame))")
    try await step(config, windows, window: 0, .next) { _ in .frame(carried) }
    let region = there.visible.insetBy(dx: options.edge, dy: options.edge)
    func side(_ index: Int) -> CGRect {
      let width = width(region.width - options.gap, .left, step: index, options: options)
      return there.anchored(
        .left, size: CGSize(width: max(kept ?? 0, width), height: region.height), edge: options.edge)!
    }
    try await step(config, windows, window: 0, .left) { _ in .frame(side(0)) }
    try await step(config, windows, window: 0, .left) { _ in .frame(side(1)) }
    try await step(config, windows, window: 0, .restore) { _ in .frame(carried) }
    let back = there.move(carried, to: here, edge: options.edge)
    try await step(config, windows, window: 0, .previous) { _ in .frame(back) }
    try await step(config, windows, window: 0, .restore) { _ in .frame(carried) }
    // Carried on from the second display to the first: the size it has is one that display
    // has room for, so it keeps it.
    try await step(config, windows, window: 0, .next) { _ in .frame(back) }
    try await windows.place(0, original)
  }

  /// A window that will not move: every command refuses it, says so, and it stays where it
  /// was and as it was; with one display, the one that would carry it elsewhere says there is
  /// none. Let to move again, the next command places it.
  func refusal(_ config: String, _ windows: Windows, screens: [ScreenArea], options: WindowOptions) async throws {
    for command in [WindowCommand.left, .maximize, .right] {
      try await step(config, windows, window: 0, command) { _ in .notice(unsupported) }
    }
    try await step(config, windows, window: 0, .next) { _ in .notice(screens.count > 1 ? unsupported : "未检测到其他显示器") }
    guard let fixture = windows as? Fixture, try await fixture.command("pinned 0 0") == "free" else {
      try fail("the window would not be let to move again")
    }
    let region = screens[0].visible.insetBy(dx: options.edge, dy: options.edge)
    try await step(config, windows, window: 0, .left) { _ in
      .frame(self.side(screens[0], .left, width: width(region.width - options.gap, .left, step: 0, options: options), options: options))
    }
  }
}

@main struct HotkeyPathHarness {
  /// The run, that whatever it started is ended when it stops.
  static var current: Run?

  static func main() async {
    do { try await run() } catch {
      current?.cleanup()
      finish(2, "\(error)")
    }
  }

  static func finish(_ status: Int, _ why: String) -> Never {
    if !why.isEmpty { print("FAIL: \(why)") }
    exit(Int32(status))
  }

  /// The two displays the session is told of, in place of the one the machine has: its left
  /// three fifths and its right two fifths, each with the usable area the machine has there, so
  /// that a window written to either is on the display the machine has, where it can be read.
  static func told(_ screen: ScreenArea) -> (text: String, areas: [ScreenArea]) {
    func text(_ rect: CGRect) -> String {
      String(format: "%.0f,%.0f,%.0f,%.0f", rect.minX, rect.minY, rect.width, rect.height)
    }
    let wide = (screen.frame.width * 3 / 5).rounded(.down)
    let first = ScreenArea(
      frame: CGRect(x: screen.frame.minX, y: screen.frame.minY, width: wide, height: screen.frame.height),
      visible: CGRect(x: screen.visible.minX, y: screen.visible.minY, width: wide, height: screen.visible.height))
    let second = ScreenArea(
      frame: CGRect(x: screen.frame.minX + wide, y: screen.frame.minY, width: screen.frame.width - wide, height: screen.frame.height),
      visible: CGRect(x: screen.frame.minX + wide, y: screen.visible.minY, width: screen.frame.width - wide, height: screen.visible.height))
    return (
      text(first.frame) + ":" + text(first.visible) + ";" + text(second.frame) + ":" + text(second.visible),
      [first, second])
  }

  static func run() async throws {
    let arguments = CommandLine.arguments
    func value(_ flag: String) -> String? {
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
      return arguments[index + 1]
    }
    guard let appPath = value("--app"), let fixturePath = value("--fixture"), let outPath = value("--out") else {
      try fail("usage: HotkeyPathHarness --app <Flit.app> --fixture <FlitTileFixture.app> --out <dir> [--only a,b] [--receipt <file>] [--chrome <app>]")
    }
    let app = URL(fileURLWithPath: appPath), fixtureApp = URL(fileURLWithPath: fixturePath)
    let out = URL(fileURLWithPath: outPath)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: out.appending(path: "log.txt").path, contents: nil)
    FileManager.default.createFile(atPath: out.appending(path: "session.log").path, contents: nil)
    let only = (value("--only") ?? "").split(separator: ",").map(String.init)
    let run = Run(app: app, out: out, only: only, chrome: value("--chrome").map { URL(fileURLWithPath: $0) })
    current = run
    let log = try FileHandle(forWritingTo: out.appending(path: "log.txt"))
    run.log = log
    defer { try? log.close() }
    if let stale = staleBundle(app) { try fail(stale) }
    for line in try BundleProof.verify(app, receipt: value("--receipt").map { URL(fileURLWithPath: $0) }) {
      run.note("bundle: \(line)")
    }
    let busy = Desktop.busy()
    guard busy.harnesses == 0, busy.sessions == 0 else {
      try fail("another harness or an inspection session of Flit runs: nothing is started")
    }
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events: nothing is started") }
    run.note(try Desktop.quiet(for: 30))

    let screens = ScreenArea.now()
    guard screens.count == 1 else {
      try fail(screens.isEmpty ? "no display" : "this machine has \(screens.count) displays: the ones told of are for a machine with one")
    }
    let plain: [String: Any] = [:]
    let work = out.appending(path: "work", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    func fixture(_ specs: [Spec], top: CGFloat = 200, left: CGFloat = 300) throws -> Fixture {
      try Fixture(app: fixtureApp, folder: work.appending(path: UUID().uuidString), specs: specs, top: top, left: left)
    }
    let told = Self.told(screens[0])

    if run.wanted("single") || run.wanted("single-settings") || run.wanted("launcher") {
      let windows = try fixture([Spec(width: 760, height: 480)])
      run.opened.append { windows.close() }
      for (config, settings, route) in [("single", plain, Route.hotkey), ("single-settings", margins, Route.hotkey), ("launcher", plain, Route.launcher)] {
        guard run.wanted(config) else { continue }
        try await run.start(config, windows: windows, settings: settings, screens: nil)
        try await run.single(config, windows, window: 0, screens: screens, options: run.options(settings), route: route)
        run.done()
      }
      run.cleanup()
    }
    if run.wanted("pair") {
      let windows = try fixture([Spec(width: 760, height: 480), Spec(width: 760, height: 480)])
      run.opened.append { windows.close() }
      try await run.start("pair", windows: windows, settings: margins, screens: nil)
      try await run.pair("pair", windows, screens: screens, options: run.options(margins))
      run.done()
      run.cleanup()
    }
    if run.wanted("pair-unmoved") {
      let windows = try fixture([Spec(width: 760, height: 480), Spec(width: 760, height: 480)])
      run.opened.append { windows.close() }
      try await run.start("pair-unmoved", windows: windows, settings: plain, screens: nil)
      // The window that will not move is let to move while Flit places it, and is not after.
      try await run.pairOther(
        "pair-unmoved", windows, screens: screens, options: run.options(plain),
        before: {
          guard try await windows.command("pinned 1 1") == "pinned" else {
            try fail("the second window would not keep its place")
          }
        }, together: false)
      run.done()
      run.cleanup()
    }
    let keeps: [(String, CGFloat, CGFloat)] = [("pair-narrow", 1000, 0), ("pair-grid", 0, 7)]
    for (config, widest, grid) in keeps where run.wanted(config) {
      let windows = try fixture([
        Spec(width: 760, height: 480),
        Spec(width: 760, height: 480, maxWidth: widest > 0 ? Int(widest) : nil, grid: grid > 0 ? Double(grid) : nil),
      ])
      run.opened.append { windows.close() }
      try await run.start(config, windows: windows, settings: plain, screens: nil)
      try await run.pairKeeps(
        config, windows, screens: screens, options: run.options(plain), widest: widest, grid: grid)
      run.done()
      run.cleanup()
    }
    if run.wanted("across") {
      let windows = try fixture([Spec(width: 760, height: 480)])
      run.opened.append { windows.close() }
      try await run.start("across", windows: windows, settings: plain, screens: told.text)
      try await run.across("across", windows, screens: told.areas, options: run.options(plain))
      run.done()
      run.cleanup()
    }
    if run.wanted("across-min") {
      let windows = try fixture([Spec(width: 1000, height: 876, minWidth: 700)], top: 56, left: 60)
      run.opened.append { windows.close() }
      try await run.start("across-min", windows: windows, settings: plain, screens: told.text)
      try await run.across("across-min", windows, screens: told.areas, options: run.options(plain), kept: 700)
      run.done()
      run.cleanup()
    }
    if run.wanted("late") {
      // A change takes a twentieth of a second: past the time a reading follows a write.
      let windows = try fixture([Spec(width: 760, height: 480, lag: 0.05), Spec(width: 760, height: 480, lag: 0.05)], left: 200)
      run.opened.append { windows.close() }
      try await run.start("late", windows: windows, settings: plain, screens: told.text)
      let options = run.options(plain)
      try await run.single("late", windows, window: 0, screens: told.areas, options: options)
      try await run.across("late", windows, screens: told.areas, options: options)
      // Both on the first display, one over the other, to be paired there.
      try await windows.place(0, CGRect(x: 200, y: 196, width: 760, height: 512))
      try await windows.place(1, CGRect(x: 330, y: 330, width: 760, height: 512))
      try await run.pair("late", windows, screens: told.areas, options: options)
      run.done()
      run.cleanup()
    }
    if run.wanted("refusal") {
      // At the top of the usable area, where it has room to be made as large as it is asked.
      let windows = try fixture([Spec(width: 760, height: 480, pinned: true)], top: 30)
      run.opened.append { windows.close() }
      try await run.start("refusal", windows: windows, settings: plain, screens: nil)
      try await run.refusal("refusal", windows, screens: screens, options: run.options(plain))
      run.done()
      run.cleanup()
    }
    if run.wanted("real"), let chrome = run.chrome {
      let windows = try Real(folder: work.appending(path: "real", directoryHint: .isDirectory), chromeApp: chrome)
      run.opened.append { windows.close() }
      try await windows.front(0)
      try await windows.place(0, CGRect(x: 300, y: 200, width: 800, height: 600))
      try await windows.secondWindow()
      try await windows.front(1)
      try await windows.place(1, CGRect(x: 1000, y: 180, width: 800, height: 660))
      try await windows.front(2)
      try await windows.place(2, CGRect(x: 760, y: 340, width: 800, height: 660))
      try await run.start("real", windows: windows, settings: plain, screens: nil)
      let options = run.options(plain)
      try await run.single("real", windows, window: 0, screens: screens, options: options)
      try await run.single("real", windows, window: 1, screens: screens, options: options)
      let original = [windows.frame(0), windows.frame(2)]
      try await run.paired("real", windows, first: 0, second: 2, screens: screens, options: options)
      try await run.step("real", windows, window: 0, .left) { _ in .stays }
      try await run.step("real", windows, window: 0, .restore) { _ in .frame(original[0], others: [2: original[1]]) }
      run.done()
      run.cleanup()
    }

    run.cleanup()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(run.records).write(to: out.appending(path: "summary.json"))
    run.note("\(run.steps - run.failures) of \(run.steps) steps as expected, \(run.failures) not")
    finish(run.failures == 0 ? 0 : 1, "")
  }
}
