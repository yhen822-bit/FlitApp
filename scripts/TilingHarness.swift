import AppKit
import ApplicationServices
import Carbon
import Foundation
import IOKit

// Drives a signed Flit through its real launcher — its status menu, the list, the arrow keys
// and Return — over two windows that show synthetic documents, and measures how the left and
// right cycles meet: the frame Flit asks for, computed by the product's own Geometry.swift and
// WindowWidths.swift as compiled with this harness; the frame each window settles at, read
// through accessibility and from the window itself; and the signed overlap between the two.
// Nothing of the installed Flit, of the user's preferences or of the system's permissions is
// touched: Flit runs as an isolated --inspect-ui session with a preference suite of its own
// that goes when the session ends, an empty folder as its home, a private pasteboard, and no
// hotkey. The fixture counts every frame set on its windows: around each command and each
// restore the harness reads the counts of the windows outside the command and its pair, and
// none may have been set from outside the fixture, Flit or the system by whichever hand.
//
// Run it on an unlocked desktop that nobody is using. It posts arrow keys and Return, each
// only after verifying that the frontmost application is the fixture with the expected key
// window, that the keyboard focus is the search field of Flit's own panel, that no modifier is
// held and that nobody else is typing; at the first sign of outside input it stops.
//   TilingHarness --app <Flit.app> --fixture <FlitTileFixture.app> --out <dir> [--only a,b]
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
// screen is ordered from the front. The Dock's full-screen layer for desktop widgets takes no
// part, as in the other harnesses.
func covering(_ rect: CGRect, of pid: pid_t) -> [OnScreen] {
  var others: [OnScreen] = []
  for window in onScreen() where window.layer == 0 && window.frame.intersects(rect) {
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
func wait(_ seconds: TimeInterval, _ condition: () -> Bool) async throws -> Bool {
  let deadline = Date.now.addingTimeInterval(seconds)
  while Date.now < deadline {
    if condition() { return true }
    try watchInput()
    try await Task.sleep(for: .milliseconds(50))
  }
  return condition()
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

  /// `named` is the process of the run's fixture, as `number:start`: the session acts on the
  /// windows of that process alone.
  init(app: URL, out: URL, seed: [String: Any], named: String) throws {
    self.out = out
    identifier = UUID().uuidString
    suite = "Flit.Test." + identifier
    home = FileManager.default.temporaryDirectory.appending(path: "flit-tiling-home-" + identifier, directoryHint: .isDirectory)
    root = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    // The suite is the session's own: it lives under its unique name among the user's
    // preference files, as with the other inspection sessions, and goes when the session ends.
    if let defaults = UserDefaults(suiteName: suite) {
      for (key, value) in seed { defaults.set(value, forKey: key) }
    }
    process = try launch(app.appending(path: "Contents/MacOS/Flit"), ["--inspect-ui", "--system-only"], [
      "FLIT_INSPECTION_ID": identifier, "FLIT_TEST_BOARD": "Flit.Test." + identifier,
      "CFFIXED_USER_HOME": home.path, "FLIT_INSPECTION_SNAP_PIDS": named,
    ])
    pid = process.processIdentifier
    for _ in 0..<100 {
      if ax(application, kAXWindowsAttribute) != nil { break }
      usleep(100_000)
    }
    // The session runs the file of the bundle, and the code the bundle was read with.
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
    for line in proof { TilingHarness.note("session \(identifier.prefix(8)): \(line)") }
  }

  var application: AXUIElement { AXUIElementCreateApplication(pid) }
  var windows: [AXUIElement] { ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
  var settings: [AXUIElement] { windows.filter { axString($0, kAXTitleAttribute).contains("设置") } }
  /// The launcher panel: the window of the session that holds the search field.
  var panel: AXUIElement? { windows.first { axAll($0, role: "AXTextField").first != nil } }
  var search: AXUIElement? { panel.flatMap { axAll($0, role: "AXTextField").first } }
  /// The keyboard focus is the search field of the panel.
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
  /// The row buttons of the list, top to bottom, each with the title before its separator.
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
  /// The selected row by its own AXSelected attribute. The count under the list cannot name
  /// it: the list is laid out as it scrolls, so fewer rows are readable than it counts.
  func selectedRow() -> Row? { rows().first { axBool($0.element, kAXSelectedAttribute) } }
  /// The text of a notice the session shows, if any: a window of Flit's own, other than the
  /// panel and the settings, that holds a text.
  func notice() -> String? {
    let panel = panel
    for window in windows {
      guard !same(window, panel), axString(window, kAXTitleAttribute).contains("设置") == false else { continue }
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
  func quit() {
    if (try? pressStatusItem("退出 Flit")) != nil {
      for _ in 0..<100 where process.isRunning { usleep(100_000) }
    }
    if process.isRunning { process.terminate() }
    for _ in 0..<100 where process.isRunning { usleep(100_000) }
    for path in [root.path, home.path] {
      _ = chmod(path, 0o700)
      try? FileManager.default.removeItem(atPath: path)
    }
    purge()
  }
  /// The session's preference suite, domain and file: an inspection session keeps it for its
  /// next launch, so the harness takes it away.
  func purge() {
    guard let defaults = UserDefaults(suiteName: suite) else { return }
    defaults.removePersistentDomain(forName: suite)
    defaults.synchronize()
    let file = NSHomeDirectory() + "/Library/Preferences/" + suite + ".plist"
    if let data = try? Data(contentsOf: URL(fileURLWithPath: file)), data.count < 256,
      (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] != nil
    {
      try? FileManager.default.removeItem(atPath: file)
    }
  }
}

/// The document windows of the fixture, "A" first: two, or three with the third one asked for.
final class Documents {
  let process: Process
  let pid: pid_t
  let commands: URL
  /// How many document windows the fixture was asked for.
  let count: Int
  let names = ["Flit Tile Fixture A", "Flit Tile Fixture B", "Flit Tile Fixture C"]
  let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0

  init(app: URL, folder: URL, minWidth: [Int?]) throws {
    commands = folder.appending(path: "commands")
    try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
    var environment = ["FLIT_TILE_COMMANDS": commands.path]
    if minWidth.count > 2 { environment["FLIT_TILE_RECT_C"] = "900,220,760,480" }
    for (index, name) in ["A", "B", "C"].enumerated() where index < minWidth.count {
      // A document starts as wide as its minimum at least, as a real application's window
      // would: one narrower than its own minimum would be a state no application shows.
      let x = 140 + 380 * index, y = 380 - 80 * index
      let width = max(760, minWidth[index] ?? 0)
      environment["FLIT_TILE_RECT_\(name)"] = "\(x),\(y),\(width),480"
      if let minimum = minWidth[index] { environment["FLIT_TILE_MIN_WIDTH_\(name)"] = String(minimum) }
    }
    process = try launch(app.appending(path: "Contents/MacOS/FlitTileFixture"), [], environment)
    pid = process.processIdentifier
    count = minWidth.count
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
  var focused: AXUIElement? { axElement(application, kAXFocusedWindowAttribute) }
  /// Brings a window to the front as the key window of the frontmost fixture.
  func front(_ index: Int) async throws {
    let expected = try element(index)
    _ = try await command("front \(index)")
    guard try await wait(6, { self.focused.map { same($0, expected) } == true && self.focused != nil }),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    else { try fail("window \(index) did not become the key window of the frontmost fixture") }
  }
  /// The window's own frame as AppKit has it, with the origin at the top left of the main display.
  func frame(_ index: Int) async throws -> CGRect {
    let parts = (try await command("frame \(index)")).split(separator: ",").compactMap { Double($0) }
    guard parts.count == 4 else { try fail("no frame from the fixture") }
    let rect = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    return CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
  }
  func shadow(_ index: Int, _ on: Bool) async throws {
    let reply = try await command("shadow \(index) \(on ? 1 : 0)")
    guard reply == (on ? "1" : "0") else { try fail("the shadow of window \(index) was not turned \(on ? "on" : "off")") }
  }
  /// How many times the frame of a window has been set, as the fixture counts it: by a command
  /// of the harness, while the left button was held, by anything else, and at all.
  func writes(_ index: Int) async throws -> (own: Int, dragged: Int, written: Int, moved: Int) {
    let parts = (try await command("writes \(index)")).split(separator: ",").compactMap { Int($0) }
    guard parts.count == 4 else { try fail("no count from the fixture") }
    return (parts[0], parts[1], parts[2], parts[3])
  }
  func command(_ text: String) async throws -> String {
    let reply = commands.appending(path: "reply")
    try? FileManager.default.removeItem(at: reply)
    try text.write(to: commands.appending(path: "cmd"), atomically: true, encoding: .utf8)
    for _ in 0..<200 {
      if let value = try? String(contentsOf: reply, encoding: .utf8) { return value }
      try watchInput()
      try await Task.sleep(for: .milliseconds(50))
    }
    try fail("the fixture did not answer '\(text)'")
  }
  func close() { process.terminate() }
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
/// The picture of one window of the fixture and of nothing behind it.
func shoot(id: CGWindowID, to file: URL) throws {
  try screencapture(["-l", String(id)], file)
}
/// Pixels of a picture as RGBA, 8 bits a channel.
struct Raster {
  let width: Int
  let height: Int
  let bytes: [UInt8]
  init(_ file: URL) throws {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw Failure(description: "cannot read \(file.lastPathComponent)") }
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
  /// How far the picture reaches beyond the fully opaque part, the window itself, on each side.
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
  /// The mean of the three channels of a column over a band of rows, where the picture is opaque.
  func luminance(column: Int, rows: Range<Int>) -> Double {
    var sum = 0.0, count = 0
    for row in rows where row >= 0 && row < height && column >= 0 && column < width {
      let at = (row * width + column) * 4
      guard bytes[at + 3] == 255 else { continue }
      sum += (Double(bytes[at]) + Double(bytes[at + 1]) + Double(bytes[at + 2])) / 3
      count += 1
    }
    return sum / Double(max(1, count))
  }
}

// MARK: The run

struct Config {
  let name: String
  var seed: [String: Any] = [:]
  var minWidth: [Int?] = [nil, nil]
  var scenarios: [String]
  /// Whether the first scenario ends with pictures of the documents and their seam.
  var pictures = false
}
struct Step: Codable {
  let scenario: String
  let action: String
  let requested: String?
  let expected: String?
  let expectedPartner: String?
  let noticeExpected: Bool
  let actual: String?
  let partner: String?
  let othersMoved: Bool
  let notice: String?
  let overlap: Double?
  let passes: Bool
}
struct Seam: Codable {
  let config: String
  let scenario: String
  let usable: String
  let a: String
  let b: String
  let requestedA: String?
  let requestedB: String?
  let overlap: Double?
}
struct Report: Codable {
  let displays: [String]
  let steps: [Step]
  let seams: [Seam]
  let pictures: [String: [String: String]]
}

let titles: [WindowCommand: String] = [.left: "左半屏", .right: "右半屏", .restore: "恢复", .swapSides: "左右互换"]
let names = ["A", "B", "C"]
/// Pairs are linked: a step on either window gives the other the rest of the width.
let links = true

/// What a scenario does, in order.
enum Action: Equatable {
  case command(Int, WindowCommand)
  case moves(Int, dx: CGFloat, dy: CGFloat)
  case closes(Int)
}
func side(_ window: Int, _ command: WindowCommand, _ count: Int) -> [Action] {
  Array(repeating: .command(window, command), count: count)
}
let scenarios: [String: [Action]] = [
  "Lmax-then-Rmin": side(0, .left, 3) + side(1, .right, 2),
  "Rmin-then-Lmax": side(1, .right, 2) + side(0, .left, 3),
  "Lmin-then-Rmax": side(0, .left, 2) + side(1, .right, 3),
  "Rmax-then-Lmin": side(1, .right, 3) + side(0, .left, 2),
  "Lmax-Rmax": side(0, .left, 3) + side(1, .right, 3),
  "Lmin-Rmin": side(0, .left, 2) + side(1, .right, 2),
  "Lhalf-Rhalf": side(0, .left, 1) + side(1, .right, 1),
  "swap-then-one-restore": [.command(0, .left), .command(1, .right), .command(0, .swapSides), .command(1, .restore)],
  "swap-unequal-sides": [
    .command(0, .left), .command(0, .left), .command(1, .right), .command(1, .right), .command(1, .swapSides),
    .command(0, .left), .command(0, .left),
  ],
  "moved-by-hand-unlinks": [
    .command(0, .left), .command(1, .right), .moves(1, dx: 300, dy: 40), .command(0, .left), .command(0, .left),
  ],
  "swap-without-pair": [
    .command(0, .swapSides), .command(0, .left), .command(1, .right), .moves(1, dx: 300, dy: 40),
    .command(0, .swapSides), .command(1, .swapSides),
  ],
  "third-window": [
    .command(0, .left), .command(0, .left), .command(1, .right), .command(2, .right), .command(2, .right),
    .command(0, .left), .command(0, .left),
  ],
  "closed-partner-unlinks": [
    .command(0, .left), .command(1, .right), .closes(1), .command(0, .left), .command(0, .left),
  ],
]
let every = ["Lmax-then-Rmin", "Rmin-then-Lmax", "Lmin-then-Rmax", "Rmax-then-Lmin", "Lmax-Rmax", "Lmin-Rmin", "Lhalf-Rhalf"]
let complementary = ["Lmax-then-Rmin", "Lmin-then-Rmax"]
let configs: [Config] = [
  Config(
    name: "default",
    scenarios: every + ["swap-then-one-restore", "swap-unequal-sides", "swap-without-pair", "moved-by-hand-unlinks"],
    pictures: true),
  Config(name: "third-window", minWidth: [nil, nil, nil], scenarios: ["third-window"]),
  Config(name: "closed-partner", scenarios: ["closed-partner-unlinks"]),
  Config(name: "gap1", seed: ["gap": 1], scenarios: complementary),
  Config(name: "edge1-gap1", seed: ["edge": 1, "gap": 1], scenarios: complementary),
  Config(name: "gap8", seed: ["gap": 8], scenarios: complementary),
  Config(name: "edge3-gap7", seed: ["edge": 3, "gap": 7], scenarios: complementary),
  Config(name: "widths-50-45-60", seed: ["windowSideWidths": "50,45,60"], scenarios: complementary),
  Config(name: "widths-50-40-60", seed: ["windowSideWidths": "50,40,60"], scenarios: complementary),
  Config(name: "yield-right-700-left-first", minWidth: [nil, 700], scenarios: ["Lmax-then-Rmin"], pictures: true),
  Config(name: "yield-right-700-right-first", minWidth: [nil, 700], scenarios: ["Rmin-then-Lmax"]),
  Config(name: "yield-left-700-right-first", minWidth: [700, nil], scenarios: ["Rmax-then-Lmin"]),
  Config(name: "yield-left-700-left-first", minWidth: [700, nil], scenarios: ["Lmin-then-Rmax"], pictures: true),
  Config(name: "crowded-1000-each", minWidth: [1000, 1000], scenarios: ["Lmax-then-Rmin"]),
  Config(name: "wider-than-screen", minWidth: [nil, 2000], scenarios: ["Lmax-then-Rmin"]),
]

func text(_ rect: CGRect?) -> String {
  rect.map { String(format: "(%.1f,%.1f,%.1f,%.1f)", $0.minX, $0.minY, $0.width, $0.height) } ?? "nil"
}

/// What the product is specified to do with the documents, written down apart from its code:
/// Flit remembers each window it put on a side; a window changed since is let go; two windows
/// on opposite sides of a screen share its width, each keeping the width its application
/// insists on; a pair is exchanged by the swap and put back together by one restore.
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
  let starts: [Int: CGRect]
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
    self.starts = starts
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
        plan.saying = "没有和它左右相接的窗口"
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
    // Laid out on a side by Flit before and unchanged since: a restore takes it back to where
    // it was before the first of those, not before this round of the cycle.
    var known = false
    if let own = laid[window] {
      if before.isNear(own.frame) {
        known = true
      } else {
        release(window)
      }
    }
    var seen: Set<CGFloat> = []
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
      if partner != nil, width == before.width, !links || other?.width == available - width {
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
      // The step met and no minimum in the way: the other window keeps its place.
      if partner == nil || (!links && width == asked.width && now.width <= asked.width + 2) {
        if now == before, first > 0 { continue }
        record(window, command, now, asked: asked.width, kept: kept(window, settled: now.width, asked: asked.width), screen: screen)
        settled(at, now)
        return Plan(requested: asked, expected: now, partner: nil, partnerFrame: nil, text: partner == nil ? "alone" : "step met, the other window kept")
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
        plan.saying = "两个窗口的最小宽度加起来超过这一屏，已恢复到调整前"
        plan.text = "crowded"
        return plan
      }
      let anchor = screen.anchored(command.across, size: CGSize(width: share, height: other.height), edge: options.edge)
      if other.width == share, anchor?.origin == other.origin {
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
          // The pair was asked for its share and kept more than it, and the driving window
          // cannot give way: the product lays the two, finds it, and puts both back. The pair
          // was written to as the pair of the command, and is to end where it was.
          plan.partner = otherWindow
          plan.partnerFrame = other
          plan.saying = "两个窗口的最小宽度加起来超过这一屏，已恢复到调整前"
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

@main struct TilingHarness {
  static var flit: Flit?
  static var documents: Documents?
  static var capsLockAtStart = capsLock()
  static var steps: [Step] = []
  static var seams: [Seam] = []
  static var pictures: [String: [String: String]] = [:]
  static var passed = 0
  static var failed = 0
  static var listed = false
  static func ok(_ what: String) { passed += 1; print("PASS \(what)") }
  /// A check that failed. Nothing more is sent from here on.
  static func bad(_ what: String) {
    failed += 1
    print("FAIL \(what)")
    Halt.stop("a check failed: \(what)")
  }
  static func note(_ what: String) { print("note \(what)") }

  static func main() async {
    var arguments = Array(CommandLine.arguments.dropFirst())
    var options: [String: String] = [:]
    var only: [String] = []
    while !arguments.isEmpty {
      let argument = arguments.removeFirst()
      guard ["--app", "--fixture", "--out", "--only", "--receipt"].contains(argument), !arguments.isEmpty else {
        print("FAIL unknown or incomplete argument \(argument)")
        exit(2)
      }
      if argument == "--only" { only = arguments.removeFirst().split(separator: ",").map(String.init) }
      else { options[argument] = arguments.removeFirst() }
    }
    guard let app = options["--app"], let fixture = options["--fixture"], let out = options["--out"] else {
      print("FAIL --app, --fixture and --out are required")
      exit(2)
    }
    // The bundle must be newer than every source of the product: a run on one built before a
    // fix tests the fault and not the fix.
    if let stale = staleBundle(URL(fileURLWithPath: app).standardizedFileURL) {
      print("FAIL \(stale)")
      exit(2)
    }
    do {
      try await run(
        app: URL(fileURLWithPath: app).standardizedFileURL, fixture: URL(fileURLWithPath: fixture).standardizedFileURL,
        out: URL(fileURLWithPath: out).standardizedFileURL, only: only,
        receipt: options["--receipt"].map { URL(fileURLWithPath: $0).standardizedFileURL })
    } catch {
      bad("\(error)")
      documents?.close()
      flit?.quit()
    }
    exit(failed == 0 ? 0 : 1)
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
    guard let documents else { try fail("no fixture") }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == documents.pid else {
      try fail("stopped: the frontmost application is \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none") before \(what)")
    }
    if let flit, NSRunningApplication(processIdentifier: flit.pid)?.isActive == true {
      try fail("stopped: Flit came to the front before \(what)")
    }
    if let window {
      guard let expected = try? documents.element(window), let focused = documents.focused else {
        try fail("stopped: the key window of the fixture is unknown before \(what)")
      }
      guard same(focused, expected) else {
        try fail("stopped: the key window of the fixture is not window \(window) before \(what)")
      }
    }
  }

  static let down: CGKeyCode = 125, up: CGKeyCode = 126, `return`: CGKeyCode = 36

  /// A key of the panel's own, posted only once the keyboard focus is Flit's search field.
  static func key(_ code: CGKeyCode, _ what: String) async throws {
    try quiet(what)
    guard let flit else { try fail("no session") }
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    guard flit.focused else { try fail("stopped: the keyboard focus is not Flit's search field before \(what)") }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { try fail("no key event") }
      event.flags = []
      try Halt.send(event, lettingGo: !down)
      lastOwnEvent = .now
      usleep(20_000)
    }
  }

  /// The frame of a window once it has stopped changing.
  static func settled(_ element: AXUIElement) async -> CGRect {
    var last = axFrame(element), stable = 0
    for _ in 0..<50 {
      try? await Task.sleep(for: .milliseconds(100))
      let now = axFrame(element)
      stable = now == last ? stable + 1 : 0
      last = now
      if stable >= 4 { break }
    }
    return last
  }

  /// Opens the launcher, moves the selection to the row of a command with the arrow keys and
  /// presses Return on it. Before every key the fixture is the frontmost application with the
  /// expected key window, and the keyboard focus is the search field of Flit's own panel.
  static func pressLauncher(_ command: WindowCommand, on window: Int, _ what: String) async throws {
    guard let flit, let title = titles[command] else { try fail("no session") }
    try quiet("opening the launcher for '\(title)'", key: window)
    guard flit.panel == nil else { try fail("the launcher is open before '\(title)'") }
    try flit.pressStatusItem("打开启动器")
    guard try await wait(8, { flit.focused }) else { try fail("the launcher did not open with its search field focused") }
    try quiet("the launcher is open")
    var visited: [String] = []
    var row: Flit.Row?
    for _ in 0..<120 {
      try quiet("an arrow to '\(title)'", key: window)
      guard flit.focused else { try fail("the keyboard focus left the search field on the way to '\(title)'") }
      guard let current = flit.selectedRow() else {
        try fail("no selected row on the way to '\(title)': \(flit.rows().map(\.title))")
      }
      if current.title == title { row = current; break }
      if !visited.contains(current.title) { visited.append(current.title) }
      let rows = flit.rows()
      guard let index = rows.firstIndex(where: { $0.title == title }) else {
        // Not laid out yet: go on down until it shows or the list ends.
        if let last = rows.last, same(last.element, current.element) {
          try fail("'\(title)' is not in the list: \(rows.map(\.title))")
        }
        try await key(down, "an arrow to '\(title)'")
        try await Task.sleep(for: .milliseconds(60))
        continue
      }
      let here = rows.firstIndex(where: { same($0.element, current.element) }) ?? index
      if here == index { try fail("the selection stays on '\(current.title)' instead of '\(title)'") }
      try await key(index > here ? down : up, "an arrow to '\(title)'")
      try await Task.sleep(for: .milliseconds(60))
    }
    guard let row, row.title == title, let panel = flit.panel else { try fail("the selection is not on '\(title)'") }
    // The control the Return goes to is a row of Flit's own panel, laid out inside it.
    let panelFrame = axFrame(panel)
    guard axOwner(row.element) == flit.pid, panelFrame.contains(row.frame), row.frame.height > 20 else {
      try fail("'\(title)' is not a row laid out in Flit's panel: \(row.frame) in \(panelFrame)")
    }
    if what.hasSuffix("/Lmax-then-Rmin"), !listed { listed = true; note("the list with nothing typed, as the arrows passed it: \(visited + [title]); row \(flit.position().map { "\($0.selected) of \($0.total)" } ?? "?")") }
    try quiet("Return on '\(title)'", key: window)
    guard flit.focused, flit.selectedRow().map({ $0.title }) == title else { try fail("the selection left '\(title)'") }
    try await key(`return`, "Return on '\(title)'")
    guard try await wait(5, { flit.panel == nil }) else { try fail("the launcher did not close after '\(title)'") }
  }

  static var screens: [ScreenArea] {
    let primary = NSScreen.screens.first!
    return NSScreen.screens.map {
      ScreenArea.fromAppKit(frame: $0.frame, visible: $0.visibleFrame, primaryTop: primary.frame.maxY)
    }
  }

  static func run(app: URL, fixture: URL, out: URL, only: [String], receipt: URL?) async throws {
    guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary) else {
      try fail("this harness is not trusted for accessibility; no prompt is shown")
    }
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    guard CGPreflightScreenCaptureAccess() else { try fail("this harness may not take pictures") }
    guard !screenLocked, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != 0 else {
      try fail("the screen is locked or no user is at the console")
    }
    // The bundle is read before anything is launched, the desktop is nobody's but this run's,
    // and no other harness or inspection session is at it.
    for line in try BundleProof.verify(app, receipt: receipt) { note(line) }
    note(try Desktop.quiet(for: 30))
    let busy = Desktop.busy()
    guard busy.harnesses == 0, busy.sessions == 0 else {
      try fail("\(busy.harnesses) other harness\(busy.harnesses == 1 ? "" : "es") and \(busy.sessions) inspection session\(busy.sessions == 1 ? "" : "s") of Flit run already")
    }
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for config in configs where only.isEmpty || only.contains(config.name) {
      if Halt.stopped { note("not run, the sending having stopped: \(config.name)"); continue }
      try await run(config, app: app, fixture: fixture, out: out)
    }
    let display = NSScreen.screens.map { "frame \($0.frame) usable \($0.visibleFrame) scale \($0.backingScaleFactor)" }
    let report = Report(displays: display, steps: steps, seams: seams, pictures: pictures)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(report).write(to: out.appending(path: "summary.json"))
    print("\(passed) passed, \(failed) failed; pictures and summary.json under \(out.path)")
  }

  static func frames(_ documents: Documents, _ count: Int) -> [Int: CGRect] {
    documents.open.mapValues(axFrame)
  }
  /// A.maxX - B.minX, signed: positive where the two overlap, negative where they are apart;
  /// nil while one of them is closed.
  static func overlap(_ frames: [Int: CGRect]) -> Double? {
    guard let a = frames[0], let b = frames[1] else { return nil }
    return Double(a.maxX - b.minX)
  }
  /// How many times the frame of each document window still open has been set from outside
  /// the fixture, by Flit or by the system, as the fixture counts it.
  static func written(_ documents: Documents) async throws -> [Int: Int] {
    var result: [Int: Int] = [:]
    for index in documents.open.keys.sorted() { result[index] = try await documents.writes(index).written }
    return result
  }
  /// What was set from outside between two readings on the windows outside a command and the
  /// window paired with it, added to the counts of the scenario; the windows that were, with
  /// how many times, by number. Where a frame ends tells nothing of a window moved and put back.
  static func setFromOutside(_ counts: inout [Int: Int], from before: [Int: Int], to now: [Int: Int], command window: Int, partner: Int?) -> [(window: Int, times: Int)] {
    var set: [(window: Int, times: Int)] = []
    for (other, count) in now where other != window && other != partner {
      let times = count - (before[other] ?? 0)
      counts[other, default: 0] += times
      if times != 0 { set.append((other, times)) }
    }
    return set.sorted { $0.window < $1.window }
  }
  static func told(_ counts: [Int: Int]) -> String {
    counts.isEmpty ? "no window" : counts.sorted { $0.key < $1.key }.map { "\(names[$0.key]) \($0.value)" }.joined(separator: ", ")
  }

  static func run(_ config: Config, app: URL, fixture: URL, out: URL) async throws {
    let folder = out.appending(path: config.name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // The fixture starts first: the session is then told its process, by number and by when it
    // started, and runs a command on the window of no other, whoever is on the screen.
    let documents = try Documents(app: fixture, folder: folder, minWidth: config.minWidth)
    self.documents = documents
    guard let fixtureProcess = RunProcess.of(documents.pid) else {
      documents.close()
      try fail("could not read when the fixture started")
    }
    let flit: Flit
    do { flit = try Flit(app: app, out: folder, seed: config.seed, named: fixtureProcess.named) }
    catch {
      documents.close()
      throw error
    }
    self.flit = flit
    defer {
      documents.close()
      flit.quit()
      for _ in 0..<100 where documents.process.isRunning || flit.process.isRunning { usleep(100_000) }
      self.flit = nil
      self.documents = nil
    }
    guard try await wait(25, { !flit.settings.isEmpty }) else { try fail("no settings window") }
    try await Task.sleep(for: .milliseconds(600))
    try await flit.closeSettings()
    let count = config.minWidth.count
    guard try await wait(10, { documents.found.count == count }) else {
      // A dialog of the fixture's own, such as macOS asking to reopen windows after a crash.
      let asked = (ax(documents.application, kAXWindowsAttribute) as? [AXUIElement] ?? [])
        .filter { axString($0, kAXSubroleAttribute) == "AXDialog" }
        .flatMap { ax($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        .compactMap { axString($0, kAXValueAttribute) }
        .joined(separator: " ")
      try fail("the fixture showed no \(count) document windows" + (asked.isEmpty ? "" : "; it shows: \(asked)"))
    }
    listed = false
    let usable = screens[0].visible
    var start: [Int: CGRect] = [:]
    for window in 0..<count { start[window] = axFrame(try documents.element(window)) }
    let layout = Layout(config: config, starts: start)
    print("Config \(config.name): edge \(Int(layout.options.edge)), gap \(Int(layout.options.gap)), widths \(layout.options.sideWidths.sequence), minimum widths \(config.minWidth.map { $0.map(String.init) ?? "-" }), usable \(usable), available to the sides \(usable.width - layout.options.edge * 2 - layout.options.gap), linked pairs \(links)")
    ok("config \(config.name): launched, settings closed, documents at \(start.sorted { $0.key < $1.key }.map { "\(names[$0.key]) \(text($0.value))" }.joined(separator: " and "))")
    if config.pictures {
      for window in 0..<count {
        if let on = onScreen().first(where: { $0.pid == documents.pid && $0.frame == start[window] }) {
          try await documents.shadow(window, false)
          try await Task.sleep(for: .milliseconds(200))
          try shoot(id: on.id, to: folder.appending(path: "before-\(names[window]).png"))
          try await documents.shadow(window, true)
          pictures["\(config.name)/before", default: [:]][names[window]] = "before-\(names[window]).png"
        }
      }
    }

    for name in config.scenarios {
      guard let sequence = scenarios[name] else { try fail("no scenario \(name)") }
      var press = 0
      var requested: [Int: CGRect?] = [:]
      // Over the scenario, how many times each window outside a command and its pair was set
      // from outside the fixture, as the fixture counts it.
      var outsideCounts: [Int: Int] = [:]
      for action in sequence {
        let label = "\(config.name)/\(name)"
        let before = frames(documents, count)
        switch action {
        case .moves(let window, let dx, let dy):
          let own = try await documents.command("move \(window) \(Int(dx)) \(Int(dy))")
          layout.release(window)
          let after = frames(documents, count)
          let passes = after[window] != before[window] && after.filter { $0.key != window }.allSatisfy { $0.value == before[$0.key] }
          if !passes { bad("\(label) \(names[window]) moved by hand to '\(own)': others changed \(before) → \(after)") }
          steps.append(Step(scenario: name, action: "\(names[window]) moved by hand \(Int(dx)),\(Int(dy))", requested: nil, expected: nil, expectedPartner: nil, noticeExpected: false, actual: text(after[window]), partner: nil, othersMoved: !passes, notice: nil, overlap: nil, passes: passes))
          print("STEP \(label) \(names[window]) moved by hand \(Int(dx)),\(Int(dy)): \(text(before[window])) → \(text(after[window]))")
        case .closes(let window):
          _ = try await documents.command("close \(window)")
          layout.release(window)
          layout.undo.remove(window)
          layout.beforeSplit[window] = nil
          steps.append(Step(scenario: name, action: "\(names[window]) closed", requested: nil, expected: nil, expectedPartner: nil, noticeExpected: false, actual: nil, partner: nil, othersMoved: false, notice: nil, overlap: nil, passes: true))
          print("STEP \(label) \(names[window]) closed")
        case .command(let window, let command):
          try await documents.front(window)
          let element = try documents.element(window)
          let plan = layout.plan(window, command, frames: before)
          if command.isSide { requested[window] = plan.requested }
          let countBefore = try await written(documents)
          try await pressLauncher(command, on: window, label)
          let actual = await settled(element)
          try await Task.sleep(for: .milliseconds(250))
          let notice = flit.notice()
          let own = try? await documents.frame(window)
          let after = frames(documents, count)
          let countAfter = try await written(documents)
          let setOutside = setFromOutside(&outsideCounts, from: countBefore, to: countAfter, command: window, partner: plan.partner)
          // A pair that was put back was written to, as the pair of the command, and is to be
          // where it was: said for the record with how many times, as it is not held to a number.
          if plan.text == "crowded", let pair = plan.partner {
            let times = (countAfter[pair] ?? 0) - (countBefore[pair] ?? 0)
            note("\(label) \(names[window]) \(command) press \(press): \(names[pair]), the pair, was set from outside \(times) time\(times == 1 ? "" : "s") and is back where it was")
          }
          let partner = plan.partner.flatMap { after[$0] }
          let othersMoved = after.contains { $0.key != window && $0.key != plan.partner && $0.value != before[$0.key] }
          // A refused command is announced and leaves the window where it was; anything else
          // is met exactly, with the other window where the plan puts it and no other moved.
          let passes = actual == plan.expected && (notice != nil) == plan.notice
            && (plan.saying == nil || notice == plan.saying)
            && (plan.partner == nil || partner == plan.partnerFrame) && !othersMoved
          steps.append(Step(
            scenario: name, action: "\(names[window]) \(command)", requested: text(plan.requested),
            expected: text(plan.expected), expectedPartner: text(plan.partnerFrame), noticeExpected: plan.notice,
            actual: text(actual), partner: partner.map(text), othersMoved: othersMoved, notice: notice,
            overlap: overlap(after), passes: passes))
          print("STEP \(label) \(names[window]) \(command) press \(press), \(plan.text): requested \(text(plan.requested)) expected \(text(plan.expected))\(plan.partnerFrame.map { " and \(names[plan.partner!]) \($0)" } ?? "") actual \(text(actual)) own \(text(own))\(partner.map { ", \(names[plan.partner!]) \(text($0))" } ?? ""), A.maxX - B.minX \(overlap(after).map { "\($0)" } ?? "-")\(notice.map { ", notice '\($0)'" } ?? "") \(passes ? "matches" : "DIFFERS")")
          if !passes {
            bad("\(label) \(names[window]) \(command) press \(press): expected \(text(plan.expected)) (\(plan.text), notice \(plan.notice ? "expected" : "none")), actual \(text(actual)), notice \(notice ?? "none")\(plan.saying.flatMap { " (expected '\($0)')" } ?? "")\(othersMoved ? ", another window moved" : "")")
          }
          for (other, times) in setOutside {
            bad("\(label) \(names[window]) \(command) press \(press): \(names[other]) was set from outside \(times) time\(times == 1 ? "" : "s"), it being outside the command and its pair")
          }
          press += 1
        }
      }
      let now = frames(documents, count)
      let seam = Seam(
        config: config.name, scenario: name, usable: text(usable), a: text(now[0]), b: text(now[1]),
        requestedA: text(requested[0] ?? nil), requestedB: text(requested[1] ?? nil),
        overlap: overlap(now))
      seams.append(seam)
      print("SEAM \(config.name)/\(name): A \(seam.a) asked \(seam.requestedA ?? "nothing"); B \(seam.b) asked \(seam.requestedB ?? "nothing"); A.maxX - B.minX = \(seam.overlap.map { "\($0)" } ?? "-")")
      if config.pictures, name == config.scenarios.first {
        try await pictures(flit, documents, config: config, scenario: name, count: count)
      }
      // Back to where the documents were, the way a user does it.
      for window in 0..<count {
        guard let element = try? documents.element(window) else { continue }   // closed
        try await documents.front(window)
        let before = axFrame(element)
        if before == start[window] { continue }
        let plan = layout.plan(window, .restore, frames: frames(documents, count))
        let countBefore = try await written(documents)
        try await pressLauncher(.restore, on: window, "\(config.name)/restore")
        let after = await settled(element)
        let notice = flit.notice()
        let partnerBack = plan.partner.map { frames(documents, count)[$0] == plan.partnerFrame } ?? true
        let countAfter = try await written(documents)
        let setOutside = setFromOutside(&outsideCounts, from: countBefore, to: countAfter, command: window, partner: plan.partner)
        let passes = after == plan.expected && (notice != nil) == plan.notice && partnerBack
        if passes { ok("\(config.name)/\(name): \(names[window]) \(plan.notice ? "kept \(text(after)); '\(notice ?? "")'" : plan.text + " to \(text(after))"))") }
        else { bad("\(config.name)/\(name): restore of \(names[window]) left it at \(text(after)), expected \(text(plan.expected)), notice '\(notice ?? "none")'") }
        for (other, times) in setOutside {
          bad("\(config.name)/\(name): restoring \(names[window]) set \(names[other]) from outside \(times) time\(times == 1 ? "" : "s"), it being outside the restore and its pair")
        }
      }
      // A window outside every command of the scenario and its pair was set from outside
      // not once: counted as it happened, not read from where the window ended.
      if outsideCounts.values.allSatisfy({ $0 == 0 }) {
        ok("\(config.name)/\(name): nothing was set from outside on \(told(outsideCounts)), the windows outside each command and its pair")
      } else {
        bad("\(config.name)/\(name): set from outside on a window outside the command and its pair: \(told(outsideCounts))")
      }
    }
    // The session's suite is gone, domain and file, and nothing of it is in the user's preferences.
    flit.purge()
    let user = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Library/Preferences")) ?? []
    let stray = user.filter { $0.contains(flit.identifier) }
    if stray.isEmpty { ok("config \(config.name): the session's preference suite is gone") }
    else { bad("files of the session in the user's preferences: \(stray)") }
  }

  /// Pictures of the two windows and of their seam, and what they say about the shadow.
  static func pictures(
    _ flit: Flit, _ documents: Documents, config: Config, scenario: String, count: Int
  ) async throws {
    try quiet("a picture")
    let folder = flit.out
    var files: [String: String] = [:]
    var frames: [CGRect] = []
    for window in 0..<count { frames.append((try? documents.element(window)).map(axFrame) ?? .zero) }
    for (index, name) in names.prefix(count).enumerated() where frames[index] != .zero {
      guard let on = onScreen().first(where: { $0.pid == documents.pid && $0.frame == frames[index] }) else {
        note("\(scenario): window \(name) is not on screen for a picture"); continue
      }
      for shadow in [false, true] {
        let file = "\(scenario)-\(name)\(shadow ? "-shadow" : "").png"
        try await documents.shadow(index, shadow)
        try await Task.sleep(for: .milliseconds(250))
        try shoot(id: on.id, to: folder.appending(path: file))
        files["\(name)\(shadow ? "-shadow" : "")"] = file
        let raster = try Raster(folder.appending(path: file))
        let beyond = raster.beyond
        let opaque = CGSize(width: Double(raster.width) / scale - beyond.left - beyond.right, height: Double(raster.height) / scale - beyond.top - beyond.bottom)
        note(String(format: "%@: %@, %@: the window in the picture %.0f×%.0f pt (its frame %.0f×%.0f); the picture reaches %.0f pt left, %.0f right, %.0f above and %.0f below it", scenario, name, shadow ? "shadow on" : "shadow off", opaque.width, opaque.height, frames[index].width, frames[index].height, beyond.left, beyond.right, beyond.top, beyond.bottom))
      }
      try await documents.shadow(index, true)
    }
    // The seam as it is seen: a strip around where the two windows meet, over their plain
    // lower part, and only when nothing but the two documents is in front there.
    let a = frames[0], b = frames[1]
    let seamX = (max(a.minX, b.minX) + min(a.maxX, b.maxX)) / 2
    let strip = CGRect(x: seamX - 160, y: a.minY + a.height * 0.8 - 60, width: 320, height: 120)
    let others = covering(strip, of: documents.pid)
    if others.isEmpty {
      let file = "\(scenario)-seam.png"
      try screencapture(["-R", "\(Int(strip.minX)),\(Int(strip.minY)),\(Int(strip.width)),\(Int(strip.height))"], folder.appending(path: file))
      files["seam"] = file
      let raster = try Raster(folder.appending(path: file))
      let rows = Int(Double(raster.height) * 0.35)..<Int(Double(raster.height) * 0.65)
      let columns = (0..<raster.width).map { raster.luminance(column: $0, rows: rows) }
      let left = columns.prefix(20).reduce(0, +) / 20, right = columns.suffix(20).reduce(0, +) / 20
      let middle = Int(Double(raster.width) * Double((seamX - strip.minX) / strip.width))
      // How far from the seam a column stays darker than its own side is far from it.
      func darkened(_ from: Int, _ step: Int, _ base: Double) -> Int {
        var count = 0
        var column = from
        while column >= 0 && column < raster.width && columns[column] < base - 6 { count += 1; column += step }
        return count
      }
      note(String(format: "%@: seam at x %.0f, strip %.0f×%.0f pt; mean level far left %.1f and far right %.1f on a 0–255 scale; darker than its own far side by more than 6 for %.1f pt to the left of the seam and %.1f pt to the right", scenario, seamX, strip.width, strip.height, left, right, Double(darkened(middle - 1, -1, left)) / scale, Double(darkened(middle, 1, right)) / scale))
    } else {
      note("\(scenario): the seam strip is covered by \(others.map { "pid \($0.pid)" }), no picture of it")
    }
    pictures["\(config.name)/\(scenario)"] = files
  }
}
