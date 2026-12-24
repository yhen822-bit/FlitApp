import AppKit
import ApplicationServices
import Foundation
import IOKit

// Drives a signed Flit through its real interface in an isolated inspection session and
// checks how it reads Chrome bookmarks on demand, against a fictional profile: nothing of the
// real Chrome profile, of the installed Flit or of the system's permissions is touched. Flit
// runs with --inspect-ui and --inspect-bookmarks, which makes it read the Chrome folder of
// its own session under the temporary directory and never the user's profile, with a private
// pasteboard, its own preference suite and an empty folder as its home (CFFIXED_USER_HOME).
// The session folder is not under the system's protection of other applications' data, so
// what is refused here is refused by permission bits, never by a system prompt.
//
// Every key is posted only after the keyboard focus is verified to be the search field of
// Flit's own panel and nobody else is typing; a Return goes only to the row that asks for the
// bookmarks, or to nothing. With --tracer, a library that interposes the file system calls
// (built outside this repository) counts the calls that name the fictional profile, so that
// "nothing was read" is a measurement and not an inference from what a window shows.
//
//   BookmarkHarness --app <Flit.app> --out <dir> [--tracer <dylib>] [--older <Flit.app>]

struct Failure: Error, CustomStringConvertible { let description: String }

// MARK: Accessibility

func ax(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
  var value: AnyObject?
  guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
  return value
}
func axString(_ element: AXUIElement, _ attribute: String) -> String { ax(element, attribute) as? String ?? "" }
func axSet(_ element: AXUIElement, _ attribute: String, _ value: Double) throws {
  let result = AXUIElementSetAttributeValue(element, attribute as CFString, NSNumber(value: value))
  guard result == .success else { throw Failure(description: "\(attribute) could not be set: \(result.rawValue)") }
}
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
/// A control by its title or description, such as a button or a menu item.
func axFind(_ element: AXUIElement, role: String, named names: [String]) -> AXUIElement? {
  axAll(element, role: role).first {
    names.contains(axString($0, kAXTitleAttribute)) || names.contains(axString($0, kAXDescriptionAttribute))
  }
}
/// A text by its value, exactly or from its first characters.
func axText(_ element: AXUIElement, _ value: String, prefix: Bool = false) -> AXUIElement? {
  axAll(element, role: "AXStaticText").first { text in
    let shown = axString(text, kAXValueAttribute)
    return prefix ? shown.hasPrefix(value) : shown == value
  }
}
func axPress(_ element: AXUIElement, _ what: String) throws {
  guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
    throw Failure(description: "\(what) could not be pressed")
  }
}
func axOwner(_ element: AXUIElement) -> pid_t {
  var owner: pid_t = 0
  AXUIElementGetPid(element, &owner)
  return owner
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
/// Command, Option, Control and Shift as the system holds them now. Caps lock is kept apart:
/// it is a state, not a key somebody holds. The function-key flag is not judged, as a keyboard
/// setting keeps it on for good.
func modifiers() -> UInt64 {
  CGEventSource.flagsState(.hidSystemState).rawValue & CGEventFlags([.maskCommand, .maskAlternate, .maskControl, .maskShift]).rawValue
}
func capsLock() -> Bool { CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift) }

// MARK: Fiction

/// A Chrome profile that never was one: the profile list and two profiles, each with a few
/// bookmarks under example.invalid.
enum Fiction {
  static let title = "Flit Test Docs"
  static func write(to chrome: URL) throws {
    func page(_ name: String, _ url: String) -> [String: Any] {
      ["date_added": "13300000000000000", "guid": UUID().uuidString, "id": "5", "name": name, "type": "url", "url": url]
    }
    func roots(_ pages: [[String: Any]]) -> [String: Any] {
      func node(_ name: String, _ children: [[String: Any]]) -> [String: Any] {
        ["children": children, "date_added": "13300000000000000", "date_modified": "13300000000000000",
         "guid": UUID().uuidString, "id": "0", "name": name, "type": "folder"]
      }
      return ["checksum": "flit-test-profile", "version": 1,
              "roots": ["bookmark_bar": node("Bookmarks bar", pages), "other": node("Other", []),
                        "synced": node("Mobile", [])]]
    }
    func write(_ value: Any, _ path: String) throws {
      let url = chrome.appending(path: path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONSerialization.data(withJSONObject: value).write(to: url)
    }
    try write(["profile": ["info_cache": ["Default": ["name": "Default"], "Profile 1": ["name": "Profile 1"]]]], "Local State")
    try write(roots([page("Flit Test Docs", "https://docs.example.invalid/guide"),
                     page("Flit Test Harbour", "https://www.example.invalid/harbour"),
                     page("Flit Test Portal", "https://portal.example.invalid/")]), "Default/Bookmarks")
    try write(roots([page("Flit Test Wiki", "https://wiki.example.invalid/start"),
                     page("Flit Test Mail", "https://mail.example.invalid/inbox"),
                     page("Flit Test Docs", "https://docs.example.invalid/guide")]), "Profile 1/Bookmarks")
  }
}

// MARK: Session

/// One launch of Flit: an inspection session, sharing `suite` and its folder with the launches
/// before it, as an update shares the preferences.
final class Session {
  /// Where Flit keeps what a session owns: its database and, with --inspect-bookmarks, the
  /// Chrome folder it reads instead of the user's.
  static func folder(for suite: String) -> URL {
    FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
  }

  let process: Process
  let pid: pid_t
  let suite: String
  let out: URL
  let home: URL
  let root: URL
  let tracer: URL?
  let traceFile: URL

  init(app: URL, home: URL, out: URL, suite: String, seed: [String: Any], tracer: URL? = nil) throws {
    self.out = out
    self.home = home
    root = Self.folder(for: suite)
    self.suite = suite
    self.tracer = tracer
    traceFile = out.appending(path: "trace-" + UUID().uuidString + ".tsv")
    if let defaults = UserDefaults(suiteName: suite) {
      for (key, value) in seed { defaults.set(value, forKey: key) }
    }
    // The same inspection identifier at every launch: the next launch, as a relaunch or an
    // update, finds what the one before left.
    let identifier = String(suite.dropFirst("Flit.Test.".count))
    var environment = ["FLIT_INSPECTION_ID": identifier, "FLIT_TEST_BOARD": "Flit.Test." + identifier,
                       "CFFIXED_USER_HOME": home.path]
    if let tracer {
      environment["DYLD_INSERT_LIBRARIES"] = tracer.path
      // The profile folder alone is traced: Flit's own files lie next to it in the session
      // folder. Flit opens the canonical path, and /var and /tmp are links.
      var traced = root.appending(path: "Chrome").path
      if traced.hasPrefix("/var/") || traced.hasPrefix("/tmp/") { traced = "/private" + traced }
      environment["FLIT_ACCESS_TRACE_DIR"] = traced
      environment["FLIT_ACCESS_TRACE"] = traceFile.path
    }
    process = Process()
    process.executableURL = app.appending(path: "Contents/MacOS/Flit")
    process.arguments = ["--inspect-ui", "--system-only", "--inspect-bookmarks"]
    var all = ProcessInfo.processInfo.environment
    for (key, value) in environment { all[key] = value }
    process.environment = all
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { throw Failure(description: "Flit could not be launched: \(error)") }
    pid = process.processIdentifier
  }

  var chrome: URL { root.appending(path: "Chrome", directoryHint: .isDirectory) }
  var application: AXUIElement { AXUIElementCreateApplication(pid) }
  var windows: [AXUIElement] { ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
  var settings: AXUIElement? { windows.first { axString($0, kAXTitleAttribute).contains("设置") } }
  /// The launcher panel: the window of the session that holds the search field.
  var panel: AXUIElement? { windows.first { axAll($0, role: "AXTextField").first != nil } }
  var search: AXUIElement? { panel.flatMap { axAll($0, role: "AXTextField").first } }

  /// The calls that named the fictional profile so far; nil without a tracer.
  var traced: Int? {
    guard tracer != nil else { return nil }
    return ((try? String(contentsOf: traceFile, encoding: .utf8)) ?? "").split(separator: "\n").filter { !$0.isEmpty }.count
  }

  func wait(_ seconds: TimeInterval, _ condition: () -> Bool) async throws -> Bool {
    let deadline = Date.now.addingTimeInterval(seconds)
    while Date.now < deadline {
      if condition() { return true }
      try watchInput()
      try await Task.sleep(for: .milliseconds(50))
    }
    return condition()
  }

  /// The row buttons of the list, top to bottom, each with the title before its separator.
  struct Row { let title: String; let frame: CGRect }
  func rows() -> [Row] {
    guard let panel, let area = axAll(panel, role: "AXScrollArea").first else { return [] }
    return axAll(area, role: "AXButton")
      .filter { axFrame($0).height > 20 }
      .map { element in
        let text = [axString(element, kAXTitleAttribute), axString(element, kAXDescriptionAttribute)]
          .first { !$0.isEmpty } ?? ""
        return Row(title: text.components(separatedBy: "、").first ?? text, frame: axFrame(element))
      }
      .sorted { $0.frame.minY < $1.frame.minY }
  }
  /// "3 / 32" under the list: the selected row, counted from one, and how many there are.
  func position() -> (selected: Int, total: Int)? {
    guard let panel else { return nil }
    for text in axAll(panel, role: "AXStaticText") {
      let parts = axString(text, kAXValueAttribute).components(separatedBy: " / ")
      guard parts.count == 2, let selected = Int(parts[0]), let total = Int(parts[1]) else { continue }
      return (selected, total)
    }
    return nil
  }
  /// The keyboard focus is the search field of the panel.
  var focused: Bool {
    guard let panel, let search, let window = axElement(application, kAXFocusedWindowAttribute),
      let field = axElement(application, kAXFocusedUIElementAttribute)
    else { return false }
    return axOwner(field) == pid && axString(field, kAXRoleAttribute) == "AXTextField"
      && axFrame(field) == axFrame(search) && axFrame(window) == axFrame(panel)
  }
  var searchText: String { search.map { axString($0, kAXValueAttribute) } ?? "" }

  func pressStatusItem(_ title: String) throws {
    guard let extras = axElement(application, kAXExtrasMenuBarAttribute),
      let item = axFind(extras, role: "AXMenuItem", named: [title])
    else { throw Failure(description: "no '\(title)' in the status menu") }
    try axPress(item, "the status menu item '\(title)'")
  }

  /// Quits through Flit's own menu; a session that does not go is terminated.
  func quit() {
    if (try? pressStatusItem("退出 Flit")) != nil {
      for _ in 0..<100 where process.isRunning { usleep(100_000) }
    }
    if process.isRunning { process.terminate() }
    for _ in 0..<100 where process.isRunning { usleep(100_000) }
  }
}

// MARK: Pictures

struct OnScreen { let pid: pid_t; let id: CGWindowID; let frame: CGRect }
func onScreen() -> [OnScreen] {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return list.compactMap { item in
    guard let id = item[kCGWindowNumber as String] as? UInt32,
      let pid = item[kCGWindowOwnerPID as String] as? pid_t,
      let frame = CGRect(dictionaryRepresentation: item[kCGWindowBounds as String] as? NSDictionary ?? [:])
    else { return nil }
    return OnScreen(pid: pid, id: id, frame: frame)
  }
}
/// The picture of one window of the session, and nothing behind it.
func shoot(_ window: AXUIElement, pid: pid_t, to file: URL) throws {
  guard let found = onScreen().first(where: { $0.pid == pid && $0.frame == axFrame(window) }) else {
    throw Failure(description: "the window is not on screen for a picture")
  }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  process.arguments = ["-x", "-o", "-l", String(found.id), file.path]
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw Failure(description: "no picture of the window") }
}

// MARK: The run

@main struct BookmarkHarness {
  static var frontmost: pid_t = 0
  static var passed = 0
  static var sessions: [Session] = []
  static var capsLockAtStart = capsLock()
  static func ok(_ what: String) { passed += 1; print("PASS \(what)") }

  /// What one reading of the fiction names: the folder, opened and asked for access; Local
  /// State; for each of the two profiles its folder opened and asked, the bookmarks opened
  /// three times and the account bookmarks, which are not there; and six openings for events
  /// only, by which the reading leaves its stamps. Nothing else: no icon store is opened
  /// until rows are shown.
  static let reading = 21
  /// What a reading names when the folder is refused: the one opening that fails.
  static let refusal = 1

  static func main() async {
    var arguments = Array(CommandLine.arguments.dropFirst())
    var options: [String: String] = [:]
    while !arguments.isEmpty {
      let argument = arguments.removeFirst()
      guard ["--app", "--out", "--tracer", "--older"].contains(argument), !arguments.isEmpty else {
        print("FAIL unknown or incomplete argument \(argument)")
        exit(2)
      }
      options[argument] = arguments.removeFirst()
    }
    guard let app = options["--app"], let out = options["--out"] else {
      print("FAIL --app and --out are required")
      exit(2)
    }
    do {
      try await run(app: URL(fileURLWithPath: app).standardizedFileURL, out: URL(fileURLWithPath: out),
        tracer: options["--tracer"].map { URL(fileURLWithPath: $0).standardizedFileURL },
        older: options["--older"].map { URL(fileURLWithPath: $0).standardizedFileURL })
    } catch {
      print("FAIL \(error)")
      for session in sessions { session.quit() }
      exit(1)
    }
  }

  /// True while the screen is locked or no user is at the console: nothing may be posted then,
  /// whoever reports the keyboard focus.
  static var screenLocked: Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    return (session["CGSSessionScreenIsLocked"] as? Bool ?? false) || !(session["kCGSSessionOnConsoleKey"] as? Bool ?? true)
      || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
  }

  /// Nobody else is typing, no modifier is held, the screen is unlocked, and Flit has not
  /// come to the front.
  static func quiet(_ session: Session, _ what: String) throws {
    guard !screenLocked else { throw Failure(description: "stopped: the screen is locked before \(what)") }
    try watchInput()
    if modifiers() != 0 { throw Failure(description: "stopped: a modifier key is held before \(what)") }
    if capsLock() != capsLockAtStart { throw Failure(description: "stopped: caps lock changed before \(what)") }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost else {
      throw Failure(description: "stopped: the frontmost application changed before \(what)")
    }
    if NSRunningApplication(processIdentifier: session.pid)?.isActive == true {
      throw Failure(description: "stopped: Flit came to the front before \(what)")
    }
  }

  static let down: CGKeyCode = 125, up: CGKeyCode = 126, escape: CGKeyCode = 53
  static let `return`: CGKeyCode = 36

  /// A key of the panel's own, with `units` as its text: posted only once the keyboard focus
  /// is Flit's search field.
  static func key(_ code: CGKeyCode, _ session: Session, units: [UniChar]? = nil, command: Bool = false) async throws {
    try quiet(session, "a key")
    guard CGPreflightPostEventAccess() else { throw Failure(description: "this harness may not post events") }
    guard session.focused else { throw Failure(description: "stopped: the keyboard focus is not Flit's search field") }
    // The modifier is pressed and released as its own key, as a hand does, so that no flag
    // stays behind in the system's state. A key with text is posted as one pair, so that the
    // text is not repeated.
    let flags: CGEventFlags = command ? .maskCommand : []
    if command { try post(55, true, .maskCommand) }
    if let units { try type(code, units) } else { try post(code, true, flags); try post(code, false, flags) }
    if command { try post(55, false) }
  }
  /// The flags are replaced, not added: an event made while a modifier is down inherits that
  /// flag, and the release of the modifier must not carry it.
  static func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags = []) throws {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { throw Failure(description: "no key event") }
    event.flags = flags
    event.post(tap: .cghidEventTap)
    lastOwnEvent = .now
    usleep(20_000)
  }
  /// A key with text attached, as input of an international keyboard lays it down.
  static func type(_ code: CGKeyCode, _ units: [UniChar]) throws {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { throw Failure(description: "no key event") }
    units.withUnsafeBufferPointer {
      down.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
      up.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
    }
    down.post(tap: .cghidEventTap)
    usleep(20_000)
    up.post(tap: .cghidEventTap)
    lastOwnEvent = .now
    usleep(20_000)
  }
  static func type(_ text: String, _ session: Session) async throws {
    for unit in text.utf16 { try await key(0, session, units: [unit]) }
  }

  static func openLauncher(_ session: Session) async throws {
    guard session.panel == nil else { throw Failure(description: "the launcher is open already") }
    try session.pressStatusItem("打开启动器")
    guard try await session.wait(8, { session.focused }) else {
      throw Failure(description: "the launcher did not open with its search field focused")
    }
  }
  /// Escape until the panel is gone.
  static func closeLauncher(_ session: Session) async throws {
    for _ in 0..<4 where session.panel != nil && session.focused {
      try await key(escape, session)
      try await Task.sleep(for: .milliseconds(150))
    }
    guard try await session.wait(3, { session.panel == nil }) else { throw Failure(description: "the panel did not close") }
  }

  /// The kinds of the calls made since the reading, as far as they all agree.
  static func iconCalls(_ session: Session) -> String {
    guard let lines = (try? String(contentsOf: session.traceFile, encoding: .utf8))?
      .split(separator: "\n").map({ $0.split(separator: "\t") }).dropFirst(reading), !lines.isEmpty else { return "not recorded" }
    let calls = Set(lines.map { "\($0[1]) \($0[2].split(separator: "/").last ?? "") \($0[4])" })
    return calls.count == 1 ? "of one kind, \(calls.first!)" : "of \(calls.count) kinds: \(calls.sorted().prefix(4))"
  }

  /// Waits until two readings of the count in a row agree.
  static func settled(_ session: Session) async throws {
    var earlier = -1
    for _ in 0..<40 {
      let now = session.traced ?? 0
      if now == earlier, now > 0 { return }
      earlier = now
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  static func traced(_ session: Session, _ expected: Int, _ what: String) throws {
    guard let count = session.traced else { print("note  \(what): not measured, no tracer"); return }
    guard count == expected else {
      throw Failure(description: "\(what): \(count) calls named the profile, expected \(expected)")
    }
    ok("\(what): \(count) calls named the profile")
  }

  /// Types a query into the empty field and lets the list settle.
  static func query(_ text: String, _ session: Session) async throws -> [Session.Row] {
    for _ in 0..<3 where !session.searchText.isEmpty {
      try await key(escape, session)
      try await Task.sleep(for: .milliseconds(150))
    }
    try await type(text, session)
    guard try await session.wait(3, { session.searchText == text }) else {
      throw Failure(description: "the field shows '\(session.searchText)', not '\(text)'")
    }
    // The list is still once two readings in a row agree.
    var earlier: [CGRect] = []
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(100))
      let frames = session.rows().map(\.frame)
      if frames == earlier, !frames.isEmpty { break }
      earlier = frames
    }
    try await Task.sleep(for: .milliseconds(300))
    return session.rows()
  }

  /// The settings page of the launcher, scrolled to the bookmarks.
  static func bookmarkSettings(_ session: Session) async throws -> (toggle: AXUIElement?, status: String, hint: String?) {
    guard let settings = session.settings else { throw Failure(description: "no settings window") }
    if axText(settings, "书签索引") == nil, let button = axFind(settings, role: "AXButton", named: ["启动器"]) {
      try axPress(button, "the settings page '启动器'")
    }
    guard try await session.wait(6, { axText(settings, "书签索引") != nil }) else {
      throw Failure(description: "the bookmarks are not on the launcher page")
    }
    let label = axText(settings, "书签索引")!
    try await scrollToBookmarks(settings, label: label)
    let line = axFrame(label).midY
    let texts = axAll(settings, role: "AXStaticText")
    let status = texts.first { abs(axFrame($0).midY - line) < 6 && axFrame($0).minX >= axFrame(label).maxX }
    let demand = texts.first { axString($0, kAXValueAttribute) == "启动时不读取，需要时再读取" }
    let demandLine = demand.map { axFrame($0).midY }
    let toggle = axAll(settings, role: "AXCheckBox").first { toggle in
      demandLine.map { abs(axFrame(toggle).midY - $0) < 6 } ?? false
    }
    let hint = texts.first { axString($0, kAXValueAttribute).hasPrefix("开启后，启动时不访问 Chrome 配置文件夹") }
    return (toggle, status.map { axString($0, kAXValueAttribute) } ?? "", hint.map { axString($0, kAXValueAttribute) })
  }

  /// The page of the launcher scrolled to its bookmarks, in the middle of what it shows. The
  /// action that scrolls an element into view answers but does nothing here, so the scroll bar
  /// is set.
  static func scrollToBookmarks(_ settings: AXUIElement, label: AXUIElement) async throws {
    var parent = axElement(label, kAXParentAttribute)
    while let current = parent, axString(current, kAXRoleAttribute) != "AXScrollArea" { parent = axElement(current, kAXParentAttribute) }
    guard let area = parent, axString(area, kAXRoleAttribute) == "AXScrollArea",
      let bar = axAll(area, role: "AXScrollBar").first(where: { axFrame($0).height > axFrame($0).width })
    else { throw Failure(description: "no scroll bar on the launcher page") }
    // The bar's value runs from 0 to 1 over what the page has beyond its visible height, so
    // the label's place at both ends tells where the middle of the area is.
    try axSet(bar, kAXValueAttribute, 0)
    try await Task.sleep(for: .milliseconds(200))
    let top = axFrame(label).minY
    try axSet(bar, kAXValueAttribute, 1)
    try await Task.sleep(for: .milliseconds(200))
    let end = axFrame(label).minY
    guard top > end else { return }
    let wanted = axFrame(area).midY - axFrame(label).height / 2
    try axSet(bar, kAXValueAttribute, min(1, max(0, (top - wanted) / (top - end))))
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(100))
      if axFrame(area).contains(axFrame(label)) { return }
    }
    throw Failure(description: "the bookmarks did not scroll into view: \(axFrame(label)), area \(axFrame(area))")
  }

  /// The launcher page is left and entered again before it is judged and taken: the frame a
  /// window shows first, made as it opens at launch behind other windows, keeps its switches
  /// where they were before the page had its values.
  static func reenter(_ settings: AXUIElement, _ session: Session) async throws {
    for (named, shown) in [("通用", false), ("启动器", true)] {
      guard let button = axFind(settings, role: "AXButton", named: [named]) else { continue }
      try axPress(button, "the settings page '\(named)'")
      _ = try await session.wait(3) { (axText(settings, "书签索引") != nil) == shown }
    }
    guard try await session.wait(3, { axText(settings, "书签索引") != nil }) else {
      throw Failure(description: "the bookmarks are not on the launcher page")
    }
  }

  /// The texts and switches of the bookmarks stay inside the scroll area that shows them and
  /// apart from each other and from their neighbours, and their picture is taken. What the page
  /// scrolled away is clipped by the area and is not judged.
  static func layout(_ session: Session, _ name: String, status: String) async throws {
    guard let settings = session.settings else { throw Failure(description: "no settings window") }
    try await reenter(settings, session)
    guard let label = axText(settings, "书签索引"), let section = axElement(label, kAXParentAttribute) else {
      throw Failure(description: "the bookmarks are not on the launcher page")
    }
    try await scrollToBookmarks(settings, label: label)
    let area = axFrame(axElement(section, kAXParentAttribute)!)
    let window = axFrame(settings)
    guard window.contains(area) else { throw Failure(description: "settings \(name): the scroll area leaves the window") }
    guard area.contains(axFrame(section)) else {
      throw Failure(description: "settings \(name): the bookmarks section is cut by the scroll area: \(axFrame(section)) against \(area)")
    }
    let own = axAll(section, role: "AXStaticText") + axAll(section, role: "AXCheckBox")
    let middle = axFrame(section).midY
    let shown = (axAll(settings, role: "AXStaticText") + axAll(settings, role: "AXCheckBox"))
      .filter { item in abs(axFrame(item).midY - middle) < 150 && axFrame(item).width > 0 && area.contains(axFrame(item))
        && !own.contains { CFEqual($0, item) } }
    guard own.allSatisfy({ area.contains(axFrame($0)) }) else { throw Failure(description: "settings \(name): a text of the bookmarks leaves the scroll area") }
    let items = own + shown
    // The status is the text of the label's line, to its right; the switch is the one under
    // it, on the line of its own label.
    let line = axFrame(label).midY
    guard own.contains(where: { axString($0, kAXValueAttribute) == status && abs(axFrame($0).midY - line) < 6 }) else {
      throw Failure(description: "settings \(name): the status '\(status)' is not on the page")
    }
    let switchLine = axAll(section, role: "AXStaticText").first { axString($0, kAXValueAttribute) == "启动时不读取，需要时再读取" }
    guard let switchLine, own.contains(where: { axString($0, kAXRoleAttribute) == "AXCheckBox" && abs(axFrame($0).midY - axFrame(switchLine).midY) < 6 }) else {
      throw Failure(description: "settings \(name): the switch is not on the page")
    }
    for (i, a) in items.enumerated() {
      for b in items.dropFirst(i + 1) where axFrame(a).intersects(axFrame(b)) {
        throw Failure(description: "settings \(name): '\(axString(a, kAXValueAttribute))' overlaps '\(axString(b, kAXValueAttribute))'")
      }
    }
    try shoot(settings, pid: session.pid, to: session.out.appending(path: "settings-\(name).png"))
    ok("settings \(name): \(items.count) texts and switches around the bookmarks, all inside the window and apart; picture settings-\(name).png")
  }

  /// The launcher with nothing typed: the command that asks is the last row, below the fold,
  /// and the arrow keys reach it. It is not returned here.
  static func fullList(_ session: Session) async throws {
    guard let position = session.position() else { throw Failure(description: "no row count under the list") }
    guard position.total > 11, position.selected == 1 else {
      throw Failure(description: "the empty list has \(position.total) rows, selection \(position.selected)")
    }
    ok("the empty list: \(position.total) rows, more than the panel shows")
    try shoot(session.panel!, pid: session.pid, to: session.out.appending(path: "launcher-empty.png"))
    for _ in 1..<position.total { try await key(down, session) }
    guard let end = session.position(), end.selected == end.total, session.rows().last?.title == "读取 Chrome 书签" else {
      throw Failure(description: "the arrows did not reach the command: \(session.position().map { "\($0.selected) / \($0.total)" } ?? "-"), last '\(session.rows().last?.title ?? "-")'")
    }
    ok("the empty list: \(position.total - 1) arrows reach the command, the last row")
    try shoot(session.panel!, pid: session.pid, to: session.out.appending(path: "launcher-full-last.png"))
    // A jump takes a group at a time: the command closes the commands, so two are back at
    // the first row, and nothing is returned on the way.
    for _ in 0..<2 { try await key(up, session, command: true) }
    guard let back = session.position(), back.selected == 1 else {
      throw Failure(description: "the jumps back went to row \(session.position()?.selected ?? -1)")
    }
    ok("the empty list: two jumps are back at the first row")
    // Down, a jump goes to the first row of the next group only. With the empty query the
    // command closes the commands, behind every other command, so the jump stops short of
    // it: on the first command. The arrows are what reach it, or a query of its own.
    for _ in 0..<2 { try await key(down, session, command: true) }
    guard let stopped = session.position(), stopped.selected == 9, session.rows().first?.title != "读取 Chrome 书签" else {
      throw Failure(description: "the jumps down ended at row \(session.position()?.selected ?? -1) of \(session.position()?.total ?? 0), rows \(session.rows().prefix(2).map(\.title))")
    }
    ok("the empty list: two jumps down stop at row 9, the first command, short of the command at the end")
    for _ in 0..<2 { try await key(up, session, command: true) }
    guard session.position()?.selected == 1 else { throw Failure(description: "the jumps back went to row \(session.position()?.selected ?? -1)") }
  }

  /// Returns the row that asks for the bookmarks, once it is verified to be the one selected row.
  static func returnCommand(_ session: Session, picture: String) async throws {
    guard let position = session.position(), position.selected == 1, position.total == 1,
      session.rows().first?.title == "读取 Chrome 书签"
    else { throw Failure(description: "the command is not the one selected row: \(session.rows().map(\.title))") }
    try shoot(session.panel!, pid: session.pid, to: session.out.appending(path: picture))
    try await key(`return`, session)
  }

  static func run(app: URL, out: URL, tracer: URL?, older: URL?) async throws {
    guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary) else {
      throw Failure(description: "this harness is not trusted for accessibility; no prompt is shown")
    }
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    // The folder is Flit's own for this session; the home is empty and stays so.
    let suite = "Flit.Test." + UUID().uuidString
    let root = Session.folder(for: suite)
    let chrome = root.appending(path: "Chrome", directoryHint: .isDirectory)
    guard !FileManager.default.fileExists(atPath: root.path) else { throw Failure(description: "the session folder exists already") }
    let home = FileManager.default.temporaryDirectory.appending(path: "flit-bookmark-home-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try Fiction.write(to: chrome)
    defer {
      for path in [chrome.path, root.path, home.path] { _ = chmod(path, 0o700) }
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: home)
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
    guard !screenLocked, let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier, frontmost != 0 else {
      throw Failure(description: "the screen is locked or no user is at the console")
    }
    self.frontmost = frontmost

    func launch(_ app: URL, seed: [String: Any]) async throws -> Session {
      let session = try Session(app: app, home: home, out: out, suite: suite, seed: seed, tracer: tracer)
      sessions.append(session)
      guard try await session.wait(25, { session.settings != nil }) else { throw Failure(description: "no settings window") }
      try await Task.sleep(for: .milliseconds(700))
      return session
    }

    // An earlier version, when one is given: it reads the profile at its launch, as every
    // version did, and leaves the switch on and nothing else.
    if let older {
      let session = try await launch(older, seed: ["chromeBookmarks": true])
      try traced(session, reading, "the earlier version at launch")
      let state = try await bookmarkSettings(session)
      guard state.status.contains("已索引") else { throw Failure(description: "the earlier version at launch: '\(state.status)'") }
      session.quit()
      // The step up from it, on what it left in the folder and the preferences: the switch
      // on and no choice of how to read. Nothing of the profile is named at the launch. The
      // session waits, as one does whose switch of on-demand reading is on, and says so.
      let upgrade = try await launch(app, seed: [:])
      try await Task.sleep(for: .seconds(2))
      try traced(upgrade, 0, "the launch after the step up, no choice made")
      let stepped = try await bookmarkSettings(upgrade)
      guard stepped.status == "尚未读取，在启动器选「读取 Chrome 书签」", stepped.toggle != nil,
        axBool(stepped.toggle!, kAXValueAttribute), stepped.hint != nil,
        axAll(upgrade.settings!, role: "AXStaticText").contains(where: {
          axString($0, kAXValueAttribute).hasPrefix("此前没有选择过这个开关")
        })
      else {
        throw Failure(description: "after the step up: '\(stepped.status)', switch \(stepped.toggle.map { "\(ax($0, kAXValueAttribute).map { "\($0)" } ?? "missing")" } ?? "missing")")
      }
      ok("after the step up: nothing read at the launch, the switch on and its note shown; '\(stepped.status)'")
      // Asked in the launcher, the reading is the one reading of a session that waits.
      try await openLauncher(upgrade)
      _ = try await query("读", upgrade)
      try await returnCommand(upgrade, picture: "launcher-command-after-step-up.png")
      guard try await upgrade.wait(10, { (upgrade.traced ?? reading) >= reading }) else {
        throw Failure(description: "the command after the step up did not read: \(upgrade.traced.map { "\($0) calls" } ?? "not measured")")
      }
      try await settled(upgrade)
      try traced(upgrade, reading, "the command after the step up")
      guard try await bookmarkSettings(upgrade).status.contains("已索引") else {
        throw Failure(description: "after the command: '\(try await bookmarkSettings(upgrade).status)'")
      }
      ok("after the step up: asked in the launcher, one reading; '\(try await bookmarkSettings(upgrade).status)'")
      upgrade.quit()
    }

    // 1. Launch on demand: nothing is read, the settings say so, and the command is last.
    let session = try await launch(app, seed: ["chromeBookmarks": true, "chromeBookmarkOnDemand": true])
    try traced(session, 0, "launch on demand")
    ok("launch: the frontmost application unchanged")
    let waiting = try await bookmarkSettings(session)
    guard waiting.status == "尚未读取，在启动器选「读取 Chrome 书签」", waiting.toggle != nil,
      axBool(waiting.toggle!, kAXValueAttribute), waiting.hint != nil
    else { throw Failure(description: "settings while waiting: '\(waiting.status)', switch \(waiting.toggle.map { "\(ax($0, kAXValueAttribute).map { "\($0)" } ?? "missing")" } ?? "missing")") }
    ok("settings while waiting: '\(waiting.status)', the switch on, the hint shown")
    try await layout(session, "waiting", status: waiting.status)

    // 2. Ordinary queries: nothing is read.
    try await openLauncher(session)
    ok("the launcher opened with its search field focused; the frontmost application unchanged")
    try await fullList(session)
    for text in ["备忘录", "12*34", "设置"] {
      let rows = try await query(text, session)
      print("note  '\(text)' lists \(rows.map(\.title))")
      try traced(session, 0, "the query '\(text)'")
    }
    try shoot(session.panel!, pid: session.pid, to: out.appending(path: "launcher-query.png"))

    // 3. The command: what its characters list, and a Return right behind the last of them.
    // The list the Return meets holds the command and nothing else, whichever way the race
    // goes: a Return ahead of the search is kept, and one behind it takes the command.
    for _ in 0..<3 where !session.searchText.isEmpty {
      try await key(escape, session)
      try await Task.sleep(for: .milliseconds(150))
    }
    let first = try await query("读", session)
    guard first.map(\.title) == ["读取 Chrome 书签"] else {
      throw Failure(description: "'读' lists \(first.map(\.title))")
    }
    ok("'读' lists the command and nothing else")
    try await key(escape, session)
    try await Task.sleep(for: .milliseconds(200))
    let both = try await query("取", session)
    guard both.last?.title == "读取 Chrome 书签", both.count > 1 else {
      throw Failure(description: "'取' lists \(both.map(\.title))")
    }
    ok("'取' lists \(both.count) rows, the command last")
    try await key(escape, session)
    try await Task.sleep(for: .milliseconds(200))
    _ = try await query("读", session)
    try await key(0, session, units: Array("取".utf16))
    try await key(`return`, session)
    if try await session.wait(1, { session.panel == nil }) {
      // The reading starts the moment the panel is gone, so what is seen at the first look
      // is already under way: the count is judged when the reading is over.
      guard session.windows.count == 1 else { throw Failure(description: "the command opened a window") }
      ok("'读取' returned: the search had landed, the command was taken, the panel closed, no window opened")
    } else {
      try traced(session, 0, "a Return kept ahead of the search")
      try await returnCommand(session, picture: "launcher-command.png")
      guard try await session.wait(3, { session.panel == nil }) else { throw Failure(description: "the panel did not close") }
      ok("'读取' returned: the Return ahead of the search was kept, the second one took the command")
    }
    guard try await session.wait(10, { (session.traced ?? reading) >= reading }) else {
      let state = try await bookmarkSettings(session)
      throw Failure(description: "the reading did not start: \(session.traced.map { "\($0) calls" } ?? "not measured"); running \(session.process.isRunning), windows \(session.windows.count), settings '\(state.status)'")
    }
    try await settled(session)
    try traced(session, reading, "the command")
    try quiet(session, "the reading")
    guard session.windows.count == 1 else { throw Failure(description: "the reading opened a window: \(session.windows.count)") }
    ok("the command: one reading in all, the panel closed, no window opened, the frontmost application unchanged")

    // 4. The bookmarks are found, and the command is gone.
    let read = try await bookmarkSettings(session)
    guard read.status.contains("已索引"), read.hint == nil else { throw Failure(description: "settings after the command: '\(read.status)'") }
    ok("settings after the command: '\(read.status)'")
    try await layout(session, "indexed", status: read.status)
    let before = session.traced
    try await openLauncher(session)
    let found = try await query("Flit Test", session)
    guard found.contains(where: { $0.title == Fiction.title }), !found.contains(where: { $0.title == "读取 Chrome 书签" }) else {
      throw Failure(description: "after the command the list shows \(found.map(\.title))")
    }
    ok("after the command: 'Flit Test' lists \(found.map(\.title))")
    try shoot(session.panel!, pid: session.pid, to: out.appending(path: "launcher-bookmarks.png"))
    try await closeLauncher(session)
    if let before = before, let after = session.traced, after > before {
      print("note  showing the rows named the icon stores: \(after - before) more calls, all \(iconCalls(session))")
      try await Task.sleep(for: .seconds(3))
      guard session.traced == after else { throw Failure(description: "the icon stores were named again on a timer: \(session.traced ?? 0) after \(after)") }
      ok("three seconds with the rows shown: no further call named the profile")
    }
    session.quit()

    // 5. The next launch waits again.
    let again = try await launch(app, seed: [:])
    try traced(again, 0, "the next launch")
    let next = try await bookmarkSettings(again)
    guard next.status == "尚未读取，在启动器选「读取 Chrome 书签」" else { throw Failure(description: "the next launch reads: '\(next.status)'") }
    ok("the next launch waits again: '\(next.status)'")
    again.quit()

    // 6. A refusal by permission bits: one call, nothing on a timer, and the button recovers.
    guard chmod(chrome.path, 0) == 0 else { throw Failure(description: "the profile could not be refused") }
    let refused = try await launch(app, seed: [:])
    try await openLauncher(refused)
    _ = try await query("读取", refused)
    try await returnCommand(refused, picture: "launcher-command-refused.png")
    _ = try await refused.wait(5, { (refused.traced ?? 1) >= 1 })
    try await Task.sleep(for: .seconds(3))
    try traced(refused, 1, "a refused command, three seconds later")
    let denied = try await bookmarkSettings(refused)
    guard denied.status.contains("访问被拒绝") else { throw Failure(description: "settings after a refusal: '\(denied.status)'") }
    ok("a refused command: one call, nothing on a timer; '\(denied.status)'")
    try await layout(refused, "denied", status: denied.status)
    guard chmod(chrome.path, 0o700) == 0 else { throw Failure(description: "the profile could not be released") }
    guard let authorize = axFind(refused.settings!, role: "AXButton", named: ["授权访问…"]) else {
      throw Failure(description: "no '授权访问…' button")
    }
    let windowsBefore = refused.windows.count
    try axPress(authorize, "'授权访问…'")
    guard try await refused.wait(12, { (refused.traced ?? refusal + reading) >= refusal + reading }) else {
      throw Failure(description: "'授权访问…' did not read: \(refused.traced.map { "\($0) calls" } ?? "not measured")")
    }
    var recovered = false
    for _ in 0..<50 where !recovered { recovered = try await bookmarkSettings(refused).status.contains("已索引") }
    guard recovered else { throw Failure(description: "still denied after '授权访问…'") }
    try await settled(refused)
    try traced(refused, refusal + reading, "'授权访问…'")
    guard refused.windows.count == windowsBefore else {
      throw Failure(description: "'授权访问…' opened a window: \(refused.windows.map { axString($0, kAXTitleAttribute) })")
    }
    ok("'授权访问…' read once released and recovered without a window: '\(try await bookmarkSettings(refused).status)'")

    // 7. The switch draws its state: pressed off and on again through accessibility, it reads
    // as the session that has read keeps its index, and nothing is named again.
    try await reenter(refused.settings!, refused)
    guard let toggle = try await bookmarkSettings(refused).toggle else { throw Failure(description: "no switch for the on-demand reading") }
    try shoot(refused.settings!, pid: refused.pid, to: out.appending(path: "settings-switch-on.png"))
    try axPress(toggle, "the switch, off")
    guard try await refused.wait(4, { !axBool(toggle, kAXValueAttribute) }) else { throw Failure(description: "the switch did not turn off") }
    try await Task.sleep(for: .milliseconds(600))
    try shoot(refused.settings!, pid: refused.pid, to: out.appending(path: "settings-switch-off.png"))
    let kept = try await bookmarkSettings(refused)
    guard kept.status.contains("已索引") else { throw Failure(description: "the switch turned off lost the index: '\(kept.status)'") }
    try axPress(toggle, "the switch, on")
    guard try await refused.wait(4, { axBool(toggle, kAXValueAttribute) }) else { throw Failure(description: "the switch did not turn on") }
    try await Task.sleep(for: .milliseconds(600))
    try shoot(refused.settings!, pid: refused.pid, to: out.appending(path: "settings-switch-on-again.png"))
    try await settled(refused)
    try traced(refused, refusal + reading, "the switch off and on")
    ok("the switch off and on: the index kept, nothing named again; pictures settings-switch-{on,off,on-again}.png")
    refused.quit()
    print("\(passed) passed")
  }
}
