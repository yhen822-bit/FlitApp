import AppKit
import ApplicationServices

// The windows of a run that stand in for the applications of the incident: two processes of
// one application, as the pages a run starts and the window the person at the machine has open
// are of one, and windows of one process. Every window is the fixture with a synthetic text;
// the one that stands for the person's window belongs to a process the session is not told of,
// and is never addressed by the harness, only read through the channel of commands of the
// fixture, to count what was set on its frame.

/// The windows of one process of the fixture, and whether the session is told of the process.
struct Group {
  var windows: Int
  var named = true
  /// Of the second application of the fixture, as the pages of a browser are of another than
  /// a document's.
  var pages = false
  /// Where its windows start beside the first process's, in points.
  var apart: (Double, Double) = (0, 0)
}

/// How many times the frame of a window was set, and by which hand, as the fixture counts it.
/// A window that was moved and put back ends where it was: what it was told to do is counted
/// here, and is not read from where it stands.
struct Writes: Equatable {
  /// By a command of the harness through the fixture.
  var own: Int
  /// While the left button was held: the system carrying the window under the pointer.
  var dragged: Int
  /// By anything else, while nobody held the button: a command of Flit's, a layout, a snap,
  /// a restore.
  var outside: Int
  /// How many times it changed its place or size at all, by whichever hand.
  var changed: Int

  static let none = Writes(own: 0, dragged: 0, outside: 0, changed: 0)

  init(own: Int, dragged: Int, outside: Int, changed: Int) {
    self.own = own
    self.dragged = dragged
    self.outside = outside
    self.changed = changed
  }

  /// As the fixture answers `writes`, "own,dragged,written,moved".
  init?(_ text: String) {
    let parts = text.split(separator: ",").compactMap { Int($0) }
    guard parts.count == 4 else { return nil }
    self.init(own: parts[0], dragged: parts[1], outside: parts[2], changed: parts[3])
  }

  /// What was set since an earlier reading.
  func since(_ before: Writes) -> Writes {
    Writes(own: own - before.own, dragged: dragged - before.dragged, outside: outside - before.outside, changed: changed - before.changed)
  }

  var said: String { "\(own) by the harness, \(dragged) while dragged, \(outside) from outside, \(changed) changes" }
}

/// The windows of the run over processes of the fixture: one, as the split panel was always
/// driven, or more. A window is known by its number in the run; each belongs to a process,
/// and the process is told to the session or is not.
final class Flock: Windows {
  /// One process of the fixture, and the number of its first window in the run.
  let parts: [(windows: Documents, first: Int, named: Bool)]
  private(set) var fronted = 0
  let count: Int

  init(fixture: URL, pages: URL, folder: URL, groups: [Group], minWidth: [Int?], editable: [Int]) throws {
    var parts: [(Documents, Int, Bool)] = []
    var offset = 0
    for (order, group) in groups.enumerated() {
      let windows = try Documents(
        app: group.pages ? pages : fixture, folder: folder, windows: group.windows,
        minWidth: Array(minWidth.dropFirst(offset)), editable: Array(editable.dropFirst(offset)),
        first: offset, exact: true, apart: group.apart, channel: groups.count == 1 ? "commands" : "commands-\(order)")
      parts.append((windows, offset, group.named))
      offset += group.windows
    }
    self.parts = parts
    count = offset
  }

  private func at(_ index: Int) -> (Documents, Int) {
    let order = parts.lastIndex { $0.first <= index } ?? 0
    return (parts[order].windows, index - parts[order].first)
  }
  /// The process of a window.
  func owner(_ index: Int) -> pid_t { at(index).0.pid }
  var pid: pid_t { owner(fronted) }
  var application: AXUIElement { at(fronted).0.application }
  var focused: AXUIElement? { at(fronted).0.focused }
  var isRunning: Bool { parts.contains { $0.windows.isRunning } }
  var found: [AXUIElement] { parts.flatMap(\.windows.found) }
  var open: [Int: AXUIElement] {
    var result: [Int: AXUIElement] = [:]
    for part in parts { for (index, element) in part.windows.open { result[part.first + index] = element } }
    return result
  }
  /// The windows whose process the session was told of.
  var scoped: [Int] {
    parts.flatMap { $0.named ? Array($0.first..<($0.first + $0.windows.count)) : [] }
  }
  /// The processes the session was told of, as the run started them.
  var named: [RunProcess] { parts.filter(\.named).compactMap { RunProcess.of($0.windows.pid) } }
  /// The windows of the processes the session was not told of: read by the harness, never
  /// brought to a page, never named for a place.
  var strangers: [Int] {
    parts.filter { !$0.named }.flatMap { Array($0.first..<($0.first + $0.windows.count)) }
  }

  func element(_ index: Int) throws -> AXUIElement { try at(index).0.element(at(index).1) }
  func windowNumber(_ index: Int) -> Int? { at(index).0.windowNumber(at(index).1) }
  /// Brings a window to the front as the key window of the frontmost application, by every
  /// way there is, up to three times: the process in front, where it is one of the fixture,
  /// gives the front up, as an application has to since macOS 14 for another to be given it;
  /// the window's own process asks and makes the window key; and the harness asks the system
  /// for that process and raises the window as accessibility can. One of them takes, in the
  /// system's own time; what is waited for is the window key in the application in front.
  func front(_ index: Int) async throws {
    fronted = index
    let (windows, local) = at(index)
    let expected = try windows.element(local)
    var reply = ""
    for _ in 0..<3 {
      if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != windows.pid,
        let holding = parts.first(where: { $0.windows.pid == front })?.windows
      {
        _ = try? await holding.command("yield 0 \(windows.pid)")
      }
      reply = try await windows.command("front \(local)")
      NSRunningApplication(processIdentifier: windows.pid)?.activate()
      AXUIElementPerformAction(expected, kAXRaiseAction as CFString)
      AXUIElementSetAttributeValue(expected, kAXMainAttribute as CFString, kCFBooleanTrue)
      if try await wait(4, {
        windows.focused.map { same($0, expected) } == true
          && NSWorkspace.shared.frontmostApplication?.processIdentifier == windows.pid
      }) { return }
    }
    try fail(
      "window \(index) did not become the key window of the frontmost fixture: the fixture answered '\(reply)', the application in front is \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), the fixture processes are \(parts.map { "\(letters[$0.first]): \($0.windows.pid)" }.joined(separator: ", ")); the key window of its process is \(windows.focused.map { axString($0, kAXTitleAttribute) } ?? "none")")
  }
  func frame(_ index: Int) async throws -> CGRect { try await at(index).0.frame(at(index).1) }
  func place(_ index: Int, _ rect: CGRect) async throws { try await at(index).0.place(at(index).1, rect) }
  func probe(_ index: Int) async throws -> (text: String, insertion: String) { try await at(index).0.probe(at(index).1) }
  func writes(_ index: Int) async throws -> Writes? { try await at(index).0.writes(at(index).1) }

  /// A command of the fixture, its window by the number of the run.
  func command(_ text: String) async throws -> String {
    var words = text.split(separator: " ").map(String.init)
    guard words.count >= 2, let index = Int(words[1]), count > index else { return "usage" }
    let (windows, local) = at(index)
    words[1] = String(local)
    return try await windows.command(words.joined(separator: " "))
  }

  func close() {
    for part in parts.reversed() { part.windows.close() }
  }
}
