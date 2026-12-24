import AppKit
import ApplicationServices

/// The windows a run lays out, and what the harness needs of them: the documents of the
/// fixture, or windows of applications started for the run and addressed by their process.
protocol Windows: AnyObject {
  /// The process of the window brought to the front last.
  var pid: pid_t { get }
  var count: Int { get }
  var found: [AXUIElement] { get }
  var open: [Int: AXUIElement] { get }
  /// The accessibility element of the application of the window brought to the front last.
  var application: AXUIElement { get }
  /// The window that has the keyboard in the application of the window brought to the front last.
  var focused: AXUIElement? { get }
  var isRunning: Bool { get }
  func element(_ index: Int) throws -> AXUIElement
  /// The window server's number of a window, by which the layout panel names its row.
  func windowNumber(_ index: Int) -> Int?
  func front(_ index: Int) async throws
  /// The window's frame with its origin at the top left of the main display.
  func frame(_ index: Int) async throws -> CGRect
  /// Puts a window at a frame nothing asked Flit for.
  func place(_ index: Int, _ rect: CGRect) async throws
  /// What a key that went astray would change in a window, and where its insertion point is.
  func probe(_ index: Int) async throws -> (text: String, insertion: String)
  func command(_ text: String) async throws -> String
  /// The windows whose process the session was told of: those a page of the session may list
  /// and a Return may place, and the only ones the harness lets be written.
  var scoped: [Int] { get }
  /// How many times the frame of a window was set, and by which hand; nil where the windows
  /// do not count it.
  func writes(_ index: Int) async throws -> Writes?
  /// The process of a window.
  func owner(_ index: Int) -> pid_t
  func close()
}

extension Windows {
  var scoped: [Int] { Array(0..<count) }
  func writes(_ index: Int) async throws -> Writes? { nil }
  func owner(_ index: Int) -> pid_t { pid }
}

extension Documents: Windows {
  var isRunning: Bool { process.isRunning }
}

/// Windows of two real applications, each started for this run and nowhere else, so that the
/// ones the person using the machine has open are never addressed: a TextEdit of its own with
/// one synthetic document (number 0), and a Chrome with a profile made for the run showing two
/// windows of one synthetic page with the same title (numbers 1 and 2). Each is found again
/// by its process, never by its title.
final class RealWindows: Windows {
  let folder: URL
  let count = 3
  let textEdit: pid_t
  let chrome: Process
  /// The two processes the run started, each by its number and by when it started. A window is
  /// addressed through one only while the process under its number is still that process: one
  /// that ended is not traced by another that has its number since.
  let started: [RunProcess]
  let profile: URL
  let pages: URL
  var elements: [AXUIElement?]
  var fronted = 0
  /// Where the windows start, with the origin at the top left of the main display.
  let starts = [
    CGRect(x: 300, y: 200, width: 800, height: 600),
    CGRect(x: 1000, y: 180, width: 800, height: 660),
    CGRect(x: 760, y: 340, width: 800, height: 660),
  ]

  /// The page both Chrome windows show: a title they share, and a field that holds its focus,
  /// so that a key meant for the panel and sent here shows in it.
  static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>Flit 验收页</title>
    <style>body{font:20px -apple-system;background:#ffefd9;margin:48px;color:#333}
    input{font:28px -apple-system;width:80%;height:48px;margin-top:24px}</style></head>
    <body><h1>Flit 验收页</h1><p>只用于分屏验收的合成页面，不读取任何真实内容。</p>
    <input id="probe" title="probe" aria-label="probe" autofocus></body></html>
    """
  /// The document TextEdit shows, as a file of the run: sentences of a text that never existed.
  static let document: String = {
    var lines = ["合成文稿 T", "Flit 分屏验收用的占位文稿，不含任何真实内容。", ""]
    for number in 1...8 { lines.append("\(number). 这一段文字只用来占位，让窗口里有一点可以辨认的内容。") }
    return lines.joined(separator: "\n")
  }()

  init(folder: URL, chromeApp: URL) throws {
    self.folder = folder
    profile = folder.appending(path: "chrome-profile", directoryHint: .isDirectory)
    pages = folder.appending(path: "pages", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
    let page = pages.appending(path: "page.html")
    try Self.page.write(to: page, atomically: true, encoding: .utf8)
    // A file of the run, not a new document: TextEdit keeps a new document of this Mac in the
    // person's iCloud Drive, a file it keeps where it is. Its own state is not restored at the
    // launch of this instance, and nothing is written to the state of the one the person has
    // open: this process is ended by a signal, not asked to quit.
    let document = folder.appending(path: "Flit 合成文稿.txt")
    try Self.document.write(to: document, atomically: true, encoding: .utf8)
    textEdit = try Self.openNewInstance(
      "com.apple.TextEdit", ["-ApplePersistenceIgnoreState", "YES"], document: document)
    let executable = chromeApp.appending(path: "Contents/MacOS/Google Chrome")
    chrome = try launch(executable, [
      "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "--disable-sync",
      "--disable-background-networking", "--window-position=1000,260", "--window-size=800,672",
      "--new-window", page.absoluteString,
    ], [:])
    guard let editor = RunProcess.of(textEdit), let browser = RunProcess.of(chrome.processIdentifier) else {
      throw Failure(description: "could not read when a process of the run started")
    }
    started = [editor, browser]
    elements = [nil, nil, nil]
  }

  /// The second window is asked of the browser once its first is up: a launch with the same
  /// profile hands its page to the process that is running and ends.
  func secondWindow() async throws {
    let executable = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    let second = try launch(executable, [
      "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check",
      "--new-window", pages.appending(path: "page.html").absoluteString,
    ], [:])
    for _ in 0..<200 where second.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    if second.isRunning { second.terminate() }
  }

  /// What each application shows, by role and subrole only, for a run that cannot find them.
  func shown() -> [String] {
    var lines: [String] = []
    for (name, process) in [("TextEdit", textEdit), ("Chrome", chrome.processIdentifier)] {
      let application = AXUIElementCreateApplication(process)
      let list = ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
      lines.append("\(name) pid \(process) running \(kill(process, 0) == 0): \(list.map { axString($0, kAXRoleAttribute) + "/" + axString($0, kAXSubroleAttribute) + "/" + (axString($0, kAXTitleAttribute) == "Flit 验收页 - Google Chrome" || process == textEdit ? axString($0, kAXTitleAttribute) : "<another title>") })")
    }
    return lines
  }

  /// Each window where the run starts it, apart from the others: two windows of one title at
  /// one place could not be told apart, by Flit any more than by anyone.
  func arrange() async throws {
    for index in 0..<count { try await place(index, starts[index]) }
  }

  func owner(_ index: Int) -> pid_t { index == 0 ? textEdit : chrome.processIdentifier }
  var pid: pid_t { owner(fronted) }
  /// Whether the process under the number of a window is the one the run started for it, still.
  /// The run started two processes, the editor first and the browser second; both windows of
  /// the browser are told by the second.
  func holds(_ index: Int) -> Bool {
    let record = index == 0 ? 0 : 1
    guard started.indices.contains(record), let now = RunProcess.of(owner(index)) else { return false }
    return started[record] == now
  }
  var isRunning: Bool { (0..<count).contains { holds($0) } }
  func app(_ index: Int) -> AXUIElement { AXUIElementCreateApplication(owner(index)) }

  /// Another instance of an application that may be running already, started by LaunchServices
  /// as from the Finder and told from the others by its process number. Started as a bare
  /// executable, TextEdit ends at once.
  static func openNewInstance(_ bundle: String, _ arguments: [String], document: URL? = nil) throws -> pid_t {
    func running() throws -> [pid_t] {
      // Asked of the system each time: the list AppKit keeps for this process does not change.
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle),
        let name = Bundle(url: url)?.executablePath?.split(separator: "/").last else { return [] }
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

  /// The ordinary windows of a process.
  func windows(of process: pid_t) -> [AXUIElement] {
    let application = AXUIElementCreateApplication(process)
    return (ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
      axString($0, kAXSubroleAttribute) == "AXStandardWindow"
    }
  }
  /// The window of a number as it was found, while it still is a window.
  func held(_ index: Int) -> AXUIElement? {
    guard holds(index), elements.indices.contains(index), let element = elements[index],
      axString(element, kAXRoleAttribute) == "AXWindow" else { return nil }
    return element
  }
  /// Finds each window once: the document of TextEdit, then the windows of the page by the
  /// title the page was given. From then on each is kept by its element.
  var found: [AXUIElement] {
    if elements[0] == nil, holds(0) { elements[0] = windows(of: textEdit).first { axString($0, kAXTitleAttribute) != "打开" } }
    // Asked of the process the run started only: under its number there may be another since.
    let browser = holds(1) ? windows(of: chrome.processIdentifier).filter { axString($0, kAXTitleAttribute).contains("Flit 验收页") } : []
    if elements[1] == nil { elements[1] = browser.first }
    // The newest window may come first in the list: the second is the one that is not the first.
    if elements[2] == nil { elements[2] = browser.first { !same($0, elements[1]) } }
    return elements.compactMap { $0 }
  }
  var application: AXUIElement { app(fronted) }
  var open: [Int: AXUIElement] {
    var result: [Int: AXUIElement] = [:]
    for index in 0..<count { if let element = held(index) { result[index] = element } }
    return result
  }
  func element(_ index: Int) throws -> AXUIElement {
    guard count > index else { try fail("no window \(index) was asked for") }
    guard let element = held(index) else { try fail("window \(index) is not open") }
    return element
  }
  func windowNumber(_ index: Int) -> Int? {
    guard let element = try? element(index) else { return nil }
    let frame = axFrame(element), process = owner(index)
    return onScreen().first { $0.pid == process && $0.layer == 0 && $0.frame.isNear(frame) }.map { Int($0.id) }
  }
  var focused: AXUIElement? { axElement(app(fronted), kAXFocusedWindowAttribute) }

  /// Brings a window to the front as the key window of its application.
  func front(_ index: Int) async throws {
    let expected = try element(index)
    fronted = index
    guard let running = NSRunningApplication(processIdentifier: owner(index)) else {
      try fail("no application for window \(index)")
    }
    running.activate()
    AXUIElementPerformAction(expected, kAXRaiseAction as CFString)
    AXUIElementSetAttributeValue(expected, kAXMainAttribute as CFString, kCFBooleanTrue)
    guard try await wait(6, {
      NSWorkspace.shared.frontmostApplication?.processIdentifier == self.owner(index) && same(self.focused, expected)
    }) else {
      try fail("window \(index) did not become the key window of the frontmost application: frontmost \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), key \(self.focused.map { axString($0, kAXTitleAttribute).prefix(20) } ?? "none")")
    }
    // The application is given time to finish coming to the front: a real one settles its
    // windows for a moment after it is activated, and a panel of Flit's shown in that moment
    // is asked for the keyboard back.
    try? await Task.sleep(for: .milliseconds(800))
  }

  func frame(_ index: Int) async throws -> CGRect {
    axFrame(try element(index))
  }
  /// Sets a window's position and size through accessibility, as the product does.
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

  /// The narrowest width each window keeps when asked for less, measured by asking.
  func minimumWidths() async throws -> [Int?] {
    var result: [Int?] = Array(repeating: nil, count: 6)
    for index in 0..<count {
      let element = try self.element(index)
      let before = axFrame(element)
      try await place(index, CGRect(x: before.minX, y: before.minY, width: 200, height: before.height))
      try await Task.sleep(for: .milliseconds(300))
      result[index] = Int(axFrame(element).width.rounded())
      try await place(index, before)
    }
    return result
  }

  func probe(_ index: Int) async throws -> (text: String, insertion: String) {
    let element = try self.element(index)
    let areas = axAll(element, role: "AXTextArea")
    if index == 0, let area = areas.first {
      var range = CFRange(location: 0, length: 0)
      if let value = ax(area, kAXSelectedTextRangeAttribute) {
        AXValueGetValue(value as! AXValue, .cfRange, &range)
      }
      return (axString(area, kAXValueAttribute), "\(range.location),\(range.length)")
    }
    // Chrome: the field of the page that holds the focus, found by the name it was given.
    func named(_ field: AXUIElement) -> Bool {
      [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
        .contains { axString(field, $0) == "probe" }
    }
    let fields = axAll(element, role: "AXTextField") + axAll(element, role: "AXTextArea")
    if let field = fields.first(where: named) { return (axString(field, kAXValueAttribute), "") }
    return ("", "")
  }

  func command(_ text: String) async throws -> String {
    let words = text.split(separator: " ").map(String.init)
    guard words.count >= 2, let index = Int(words[1]), count > index else { return "usage" }
    let element = try self.element(index)
    switch words[0] {
    case "move":
      let parts = words.dropFirst(2).compactMap { Double($0) }
      guard parts.count == 2 else { return "usage" }
      let before = axFrame(element)
      try await place(index, before.offsetBy(dx: parts[0], dy: parts[1]))
      return "moved"
    case "minimize":
      guard axBool(element, kAXMinimizedAttribute) == false else { return "not minimized" }
      for button in axChildren(element) where axString(button, kAXSubroleAttribute) == "AXMinimizeButton" {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
      _ = try await wait(4) { axBool(element, kAXMinimizedAttribute) }
      return axBool(element, kAXMinimizedAttribute) ? "minimized" : "not minimized"
    case "unminimize":
      AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
      _ = try await wait(4) { !axBool(element, kAXMinimizedAttribute) }
      return axBool(element, kAXMinimizedAttribute) ? "still minimized" : "shown"
    case "close":
      for button in axChildren(element) where axString(button, kAXSubroleAttribute) == "AXCloseButton" {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
      _ = try await wait(4) { self.held(index) == nil }
      return held(index) == nil ? "closed" : "open"
    default: return "usage"
    }
  }

  /// What the run leaves behind, to be said at its end: a process still running, a document
  /// still open, a folder still there.
  func left() -> [String] {
    var lines: [String] = []
    if holds(0) { lines.append("the TextEdit started for the run is still running (pid \(textEdit))") }
    if holds(1) { lines.append("the Chrome started for the run is still running (pid \(chrome.processIdentifier))") }
    if held(0) != nil { lines.append("the document of TextEdit is still open") }
    if FileManager.default.fileExists(atPath: profile.path) { lines.append("the profile folder of the run is still there") }
    return lines
  }

  /// Closes the document without keeping it, then ends both processes by a signal: neither is
  /// asked to quit, so neither writes a session state over the one already saved.
  func close() {
    if let document = held(0), let running = NSRunningApplication(processIdentifier: owner(0)) {
      running.activate()
      for button in axChildren(document) where axString(button, kAXSubroleAttribute) == "AXCloseButton" {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
      // A document that was changed asks whether to keep it. The answer is not to.
      let answers: Set<String> = ["不存储", "删除", "Don’t Save", "Don't Save", "Delete", "不保存"]
      for _ in 0..<80 {
        let sheets = (ax(document, "AXSheets") as? [AXUIElement]) ?? []
        let buttons = sheets.flatMap { axAll($0, role: "AXButton") }
        if let answer = buttons.first(where: { answers.contains(axString($0, kAXTitleAttribute)) }) {
          LayoutHarness.note("real windows: TextEdit asked whether to keep the document; offered \(buttons.map { axString($0, kAXTitleAttribute) }), answered \(axString(answer, kAXTitleAttribute))")
          AXUIElementPerformAction(answer, kAXPressAction as CFString)
          break
        }
        usleep(100_000)
      }
      for _ in 0..<50 where held(0) != nil { usleep(100_000) }
    }
    // By its number only while the process under it is the one the run started: the signal
    // would otherwise reach whoever has the number since.
    if holds(0) { kill(textEdit, SIGTERM) }
    chrome.terminate()
    for _ in 0..<200 where isRunning { usleep(100_000) }
    try? FileManager.default.removeItem(at: profile)
    try? FileManager.default.removeItem(at: pages)
  }
}
