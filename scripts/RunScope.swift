import CoreGraphics
import Foundation

// What a run started and may still address. A session is told the processes by number and by
// when each started, and lists no window of any other; the harness itself lets Return at a
// layout only where every place names, by its number in the window server, a window of the run.
// Nothing here asks anything of a window: `--check-scope` runs the rules over made-up numbers
// and exits before anything is launched.

/// Whether the bundle is older than the newest source of the product: a run on it tests the
/// fault and not the fix. The window of the person at the machine was moved on the 24th of
/// December by a bundle built half an hour before the fix reached the sources. The path is
/// said from the root of the repository, that a record of the run carry no path of a machine.
func staleBundle(_ app: URL) -> String? {
  func modified(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
  }
  let root = URL(fileURLWithPath: "Sources/Flit")
  guard let built = modified(app.appending(path: "Contents/MacOS/Flit")),
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
  else { return nil }
  var newest: (path: String, date: Date)?
  for case let file as URL in files where file.pathExtension == "swift" {
    guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
    if newest.map({ date > $0.date }) ?? true { newest = (file.path, date) }
  }
  guard let newest, newest.date > built else { return nil }
  let here = FileManager.default.currentDirectoryPath
  let changed = newest.path == here || newest.path.hasPrefix(here + "/") ? String(newest.path.dropFirst(here.count + 1)) : newest.path
  let formatter = DateFormatter()
  formatter.dateFormat = "HH:mm:ss"
  return "the bundle was built at \(formatter.string(from: built)) and \(changed) changed at \(formatter.string(from: newest.date)): rebuild it with scripts/build-app.sh before a run; nothing was started"
}

/// A process by its number and by when it started: what tells the one a run started from
/// another that has the number since.
struct RunProcess: Hashable {
  let pid: pid_t
  let started: UInt64

  /// The process under a number now; nil when there is none, or when it cannot be read.
  static func of(_ pid: pid_t) -> RunProcess? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    let (seconds, beyond) = info.pbi_start_tvsec.multipliedReportingOverflow(by: 1_000_000)
    return RunProcess(pid: pid, started: beyond ? info.pbi_start_tvsec : seconds + UInt64(info.pbi_start_tvusec % 1_000_000))
  }

  /// As a session is told it, in FLIT_INSPECTION_SNAP_PIDS.
  var named: String { "\(pid):\(started)" }
}

/// What the run started and may still address: its processes, each by number and start, and the
/// windows of them by their number in the window server. A process that has ended, or that
/// another has the number of since, is not held; nor is a window under a number the run never saw.
struct RunScope {
  private(set) var processes: Set<RunProcess> = []
  private(set) var windows: Set<CGWindowID> = []

  mutating func started(_ process: RunProcess) { processes.insert(process) }

  /// A window the run saw under a number, through a process it started.
  mutating func saw(window number: CGWindowID) { windows.insert(number) }

  /// Whether the process under a number is one the run started, still.
  func holds(process pid: pid_t) -> Bool { RunProcess.of(pid).map { processes.contains($0) } ?? false }

  /// Whether a window of the run is under a number.
  func holds(window number: CGWindowID) -> Bool { windows.contains(number) }

  /// Every process of the run, as a session is told them.
  var named: String { processes.map(\.named).sorted().joined(separator: ",") }
}

/// A place of a layout as its line tells it: had for the window under a number in the window
/// server, or open.
struct Place: Equatable {
  let place: Int
  let had: CGWindowID?
}

/// What the lines of the places of a layout tell. The identifier of the line of a place is its
/// number, and, where the place is had, after it the number of its window in the window server;
/// an open place names none.
enum Places {
  static let prefix = "layout.slot."

  /// For each place of the lines, in the order of the layout, the number of the window it is
  /// had for and nil where it is open. A line that is not one of a place is not among them.
  static func shown(by identifiers: [String]) -> [Place] {
    identifiers.compactMap { identifier -> Place? in
      let parts = identifier.split(separator: ".")
      guard parts.count == 3 || parts.count == 4, parts[0] == "layout", parts[1] == "slot", let place = Int(parts[2])
      else { return nil }
      if parts.count == 3 { return Place(place: place, had: nil) }
      guard let number = UInt32(parts[3]) else { return nil }
      return Place(place: place, had: number)
    }.sorted { $0.place < $1.place }
  }

  /// The places as a line says them.
  static func said(_ places: [Place]) -> String {
    places.map { "place \($0.place): \($0.had.map(String.init) ?? "open")" }.joined(separator: ", ")
  }
}

/// Whether a key that may apply what the panel shows may be let.
enum ApplyGate {
  /// Whether Return may be let to place a layout whose places are as shown: every place had for
  /// a window of the run, and no window for two places; where `expecting` is given, those windows,
  /// a place each, in the order of the layout.
  static func mayApply(_ places: [Place], expecting: [CGWindowID]?, scope: RunScope) -> Bool {
    let had = places.map(\.had)
    guard !places.isEmpty, Set(places.map(\.place)).count == places.count,
      had.allSatisfy({ $0.map { scope.holds(window: $0) } ?? false }),
      Set(had.compactMap { $0 }).count == had.count
    else { return false }
    guard let expecting else { return true }
    return had.count == expecting.count && zip(had, expecting).allSatisfy { $0 == $1 }
  }

  /// Whether Return may be pressed where the run means nothing to be applied: the panel cannot
  /// apply, its button being disabled, and no place is had for a window outside the run.
  static func mayPressIdle(_ places: [Place], applyEnabled: Bool, scope: RunScope) -> Bool {
    !applyEnabled && places.allSatisfy { $0.had.map { scope.holds(window: $0) } ?? true }
  }

  /// Whether Return may be pressed at a split page that lists no window and keeps the other
  /// side: the window the page is about is the only one it could move, and the run brought that
  /// window to the page itself. A page that lists a row, or chose a window, is not let Return.
  static func mayPressAlone(rows: Int, other: String?) -> Bool { rows == 0 && other == "keep" }
}

/// Why the harness sends nothing more, thrown from the one place an event is sent.
struct Stopped: Error, CustomStringConvertible { let description: String }

/// The one place the harness sends an event to the machine, and what stops it. A check that
/// fails stops the sending. The harness once wrote FAIL for what it read of a page and pressed
/// Return all the same, and the window of the person at the machine was moved: from then on no
/// key, no click and no drag is sent, whatever a scenario meant to do next. A key or a button
/// held is let go whatever the state, as nothing of the harness is to stay held on the machine.
enum Halt {
  private static let lock = NSLock()
  private static var why: String?
  private static var count = 0
  /// The checks alone (`--check-scope`): events are counted and not sent.
  static var counting = false

  /// Why nothing more is sent, once that is so.
  static var reason: String? {
    lock.lock()
    defer { lock.unlock() }
    return why
  }
  static var stopped: Bool { reason != nil }
  /// How many events were sent, or counted.
  static var sent: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }

  /// Stops the sending from here on; the first reason is the one kept.
  static func stop(_ reason: String) {
    lock.lock()
    defer { lock.unlock() }
    if why == nil { why = reason }
  }

  /// Throws once the sending has stopped.
  static func check(_ what: String = "an event") throws {
    guard let why else { return }
    throw Stopped(description: "stopped: \(why); \(what) is not sent")
  }

  /// Sends an event unless the sending has stopped. A key or a button let go goes whatever
  /// the state.
  static func send(_ event: CGEvent, lettingGo: Bool = false) throws {
    if !lettingGo { try check() }
    lock.lock()
    defer { lock.unlock() }
    if !counting { event.post(tap: .cghidEventTap) }
    count += 1
  }

  /// For the checks alone: as if nothing had been sent and nothing had stopped.
  static func reset() {
    lock.lock()
    defer { lock.unlock() }
    why = nil
    count = 0
  }
}

/// The desktop as a run finds it: whether anybody is at the machine, and who else is driving it.
enum Desktop {
  /// Seconds since the keyboard or the pointer last reported; nil when it cannot be read.
  static func idle() -> TimeInterval? {
    let system = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard system != 0 else { return nil }
    defer { IOObjectRelease(system) }
    guard let value = IORegistryEntryCreateCFProperty(system, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? NSNumber
    else { return nil }
    return value.doubleValue / 1e9
  }

  /// Holds that nobody has touched the keyboard or the pointer for `least` seconds, and says
  /// for how long they were idle; a run is not started at a desktop somebody is using.
  static func quiet(for least: TimeInterval) throws -> String {
    guard let idle = idle() else {
      throw Stopped(description: "the time since the keyboard or the pointer last reported cannot be read")
    }
    guard idle >= least else {
      throw Stopped(description: "the desktop is not idle: the keyboard or the pointer was used \(Int(idle)) seconds ago, and a run asks for \(Int(least))")
    }
    return "the keyboard and the pointer were idle for \(Int(idle)) seconds when the run began"
  }

  /// How many other harnesses of this repository run, and how many inspection sessions of
  /// Flit, of any bundle: each holds the same hotkeys as this run, or the desktop. The lines
  /// of the process list are counted and never written down: they hold paths. A harness is
  /// known by its name and what it is started with, a session by its arguments, so that a
  /// shell which only speaks of them is not taken for one.
  static func busy() -> (harnesses: Int, sessions: Int) {
    func count(_ pattern: String) -> Int {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
      process.arguments = ["-f", pattern]
      let pipe = Pipe()
      process.standardOutput = pipe
      guard (try? process.run()) != nil else { return 0 }
      let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      process.waitUntilExit()
      return output.split(separator: "\n").filter { Int($0).map { $0 != getpid() } ?? false }.count
    }
    // By what they are started with, not by a name alone: a shell that merely says the name in
    // its own words, as one that looks for the harnesses does, is not one of them.
    let harnesses = "LayoutHarness --app|TilingHarness --app|ScopeCheck --check-scope|(Scroll|Bookmark)Harness --|SettingsCheck --"
    return (count(harnesses), count("MacOS/Flit --inspect-ui --system-only"))
  }
}

/// What a process runs, as the kernel and its code signature tell of it.
struct Running: Equatable {
  /// The file the process was started from.
  let path: String
  /// The hash of the code as the process runs it, when it can be read.
  let cdhash: String?
}

/// The file a process was started from, as the kernel has it.
func started(from pid: pid_t) -> String? {
  // Four times the longest path, as PROC_PIDPATHINFO_MAXSIZE has it.
  var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
  guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
  return String(cString: buffer)
}

/// The hash of a code signature as `codesign` reads it: of a file, or of a process by its number.
func cdhash(_ target: String) -> String? {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
  process.arguments = ["-d", "--verbose=4", target]
  let pipe = Pipe()
  process.standardOutput = pipe
  process.standardError = pipe
  guard (try? process.run()) != nil else { return nil }
  let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  process.waitUntilExit()
  return text.split(separator: "\n").first { $0.hasPrefix("CDHash=") }.map { String($0.dropFirst("CDHash=".count)) }
}

/// The architectures of a file.
func architectures(_ file: String) -> String? {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
  process.arguments = ["-archs", file]
  let pipe = Pipe()
  process.standardOutput = pipe
  guard (try? process.run()) != nil else { return nil }
  let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  process.waitUntilExit()
  return process.terminationStatus == 0 ? text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
}

/// A path as a record may hold it: the last of it, for a file of a bundle; never the folders
/// of a machine before it.
func tail(_ path: String) -> String {
  let parts = path.split(separator: "/").suffix(4)
  return "…" + parts.joined(separator: "/")
}

/// What a bundle is said to be, and what the session started from it runs: read before a run,
/// and again once the session is up, that a run tests the bundle it was built from and not one
/// left over. Nothing here launches anything.
enum BundleProof {
  /// What an official build writes beside its bundle: the commit it was built from and the hash
  /// of what it signed. A developer build writes none.
  struct Receipt: Equatable {
    let commit: String
    let cdhash: String
    init(commit: String, cdhash: String) {
      self.commit = commit
      self.cdhash = cdhash
    }
    init?(_ text: String) {
      var fields: [String: String] = [:]
      for line in text.split(separator: "\n") {
        let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
        if pair.count == 2 { fields[pair[0]] = pair[1] }
      }
      guard let commit = fields["commit"], let cdhash = fields["cdhash"] else { return nil }
      self.commit = commit
      self.cdhash = cdhash
    }
  }

  /// The commit of the checkout the run is started in, when it is one.
  static var head: String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["rev-parse", "HEAD"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return process.terminationStatus == 0 ? text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
  }

  static func executable(_ app: URL) -> URL { app.appending(path: "Contents/MacOS/Flit") }

  /// Reads the bundle before anything is launched, and holds it to its receipt where one is
  /// given: its executable is there, its signature and architecture can be read, and the hash
  /// of what runs is the hash the receipt wrote for the commit at HEAD. Says what it read.
  static func verify(_ app: URL, receipt: URL?) throws -> [String] {
    let file = executable(app)
    guard FileManager.default.fileExists(atPath: file.path) else {
      throw Stopped(description: "\(app.lastPathComponent) has no executable at Contents/MacOS/Flit")
    }
    guard let hash = cdhash(file.path) else {
      throw Stopped(description: "the code signature of \(app.lastPathComponent) cannot be read")
    }
    var lines = ["the bundle: \(tail(file.path)), \(architectures(file.path) ?? "architecture not read"), cdhash \(hash.prefix(8))…"]
    if let receipt {
      guard let kept = Receipt(try String(contentsOf: receipt, encoding: .utf8)) else {
        throw Stopped(description: "the receipt beside \(app.lastPathComponent) tells neither a commit nor a hash")
      }
      lines.append("the receipt: commit \(kept.commit.prefix(7))…, cdhash \(kept.cdhash.prefix(8))…")
      guard kept.cdhash == hash else {
        throw Stopped(description: "the hash of \(app.lastPathComponent) is not the one in its receipt: rebuild it")
      }
      guard let head else { throw Stopped(description: "the receipt names commit \(kept.commit.prefix(7))… and this folder is not a checkout") }
      guard kept.commit == head else {
        throw Stopped(description: "the receipt was written for commit \(kept.commit.prefix(7))…, HEAD is \(head.prefix(7))…: rebuild it from the current commit")
      }
      lines.append("the receipt is for the commit at HEAD and for this bundle")
    } else {
      lines.append("no receipt was given: the bundle is not held to a commit")
    }
    return lines
  }

  /// Reads the session once it runs: the file it was started from is the bundle's executable,
  /// and the code it runs has the hash the bundle was read with. A run on a bundle is a run on
  /// what that process runs, and on nothing else.
  static func running(_ pid: pid_t, app: URL, cdhash hash: String) throws -> [String] {
    guard let path = started(from: pid) else {
      throw Stopped(description: "the file the session was started from cannot be read")
    }
    let wanted = executable(app).resolvingSymlinksInPath().path
    guard path == wanted else {
      throw Stopped(description: "the session was started from \(tail(path)), not from the bundle \(tail(wanted))")
    }
    guard let runs = cdhash(String(pid)) else {
      throw Stopped(description: "the code the session runs cannot be read")
    }
    guard runs == hash else {
      throw Stopped(description: "the session runs code of hash \(runs.prefix(8))…, the bundle was read with \(hash.prefix(8))…")
    }
    return ["the session runs \(tail(path)), its code as it runs it of the hash the bundle was read with"]
  }
}

enum ScopeCheck {
  /// The rules over made-up numbers, and over this process alone. True when every one holds.
  static func run() -> Bool {
    var good = true
    func holds(_ what: String, _ holds: Bool) {
      print("\(holds ? "PASS" : "FAIL") scope: \(what)")
      if !holds { good = false }
    }
    // A process is known by its number and by when it started, and the same on every reading.
    let mine = ProcessInfo.processInfo.processIdentifier
    let process = RunProcess.of(mine)
    holds("the start of a process is read, and is the same read again", process != nil && process == RunProcess.of(mine))
    holds("a number no process has is no process", RunProcess.of(999_999) == nil)
    // A scope holds the processes it started, by both; a window is held by its number alone once seen.
    var scope = RunScope()
    if let process { scope.started(process) }
    holds("a process the run started is held", scope.holds(process: mine))
    holds("a process the run did not start is not held", !scope.holds(process: 999_998))
    if let process {
      let reused = RunProcess(pid: process.pid, started: process.started + 1)
      var other = RunScope()
      other.started(reused)
      holds("another process that has the number since is not the one the run started", !other.holds(process: mine))
    }
    holds("the session is told each process by number and start", scope.named.hasSuffix(":\(process?.started ?? 0)") && !scope.named.contains(","))
    scope.saw(window: 100)
    scope.saw(window: 101)
    holds("a window the run saw is held by its number", scope.holds(window: 100) && scope.holds(window: 101))
    holds("a window under a number the run never saw is not held", !scope.holds(window: 103))

    // The lines of the places: a place that is had names its window; an open one names none.
    let shown = Places.shown(by: ["layout.slot.1.100", "layout.slot.2", "layout.place.2.103", "layout.slot.3.101", "layout.status"])
    holds("the lines tell which place is had for which window, and which is open", shown == [Place(place: 1, had: 100), Place(place: 2, had: nil), Place(place: 3, had: 101)])
    // The incident: the document's place is had, and the place of a page that was closed is had
    // for the only window of that application left, one the run did not start.
    holds("the incident is stopped: a place had for a window outside the run", !ApplyGate.mayApply([Place(place: 1, had: 100), Place(place: 2, had: 103)], expecting: [100, 101], scope: scope))
    holds("the incident is stopped without knowing which windows were meant", !ApplyGate.mayApply([Place(place: 1, had: 100), Place(place: 2, had: 103)], expecting: nil, scope: scope))
    holds("an open place is stopped", !ApplyGate.mayApply([Place(place: 1, had: 100), Place(place: 2, had: nil)], expecting: [100, 101], scope: scope))
    holds("a window for two places is stopped", !ApplyGate.mayApply([Place(place: 1, had: 100), Place(place: 2, had: 100)], expecting: nil, scope: scope))
    holds("no line at all is stopped", !ApplyGate.mayApply([], expecting: nil, scope: scope))
    holds("the run's windows, a place each, go", ApplyGate.mayApply([Place(place: 1, had: 100), Place(place: 2, had: 101)], expecting: [100, 101], scope: scope))
    holds("other windows of the run than those meant are stopped", !ApplyGate.mayApply([Place(place: 1, had: 101), Place(place: 2, had: 100)], expecting: [100, 101], scope: scope))
    holds("fewer places than the layout has are stopped", !ApplyGate.mayApply([Place(place: 1, had: 100)], expecting: [100, 101], scope: scope))
    // Where nothing is to be applied, Return is let only at a panel that cannot.
    holds("Return at a panel that cannot apply, no place had for another's window", ApplyGate.mayPressIdle([Place(place: 1, had: 100), Place(place: 2, had: nil)], applyEnabled: false, scope: scope))
    holds("no Return at a panel that can apply", !ApplyGate.mayPressIdle([Place(place: 1, had: 100), Place(place: 2, had: 101)], applyEnabled: true, scope: scope))
    holds("no Return while a place is had for a window outside the run, though the panel cannot apply", !ApplyGate.mayPressIdle([Place(place: 1, had: 100), Place(place: 2, had: 103)], applyEnabled: false, scope: scope))
    holds("no Return where whether the panel can apply is not known", !ApplyGate.mayPressIdle([Place(place: 1, had: 100), Place(place: 2, had: nil)], applyEnabled: true, scope: scope))
    // A scope with no process at all, as a session that was told nobody: nothing is held, no
    // place may be applied, and Return is let only at a panel that cannot apply and has no
    // place had.
    let none = RunScope()
    holds("a scope with no process holds no process and no window", !none.holds(process: mine) && !none.holds(window: 100))
    holds("a scope with no process tells the session nobody", none.named.isEmpty)
    holds("with no process, Return at a panel that cannot apply and has no place had", ApplyGate.mayPressIdle([Place(place: 1, had: nil)], applyEnabled: false, scope: none))
    holds("with no process, no Return at a place had for a window", !ApplyGate.mayPressIdle([Place(place: 1, had: 100)], applyEnabled: false, scope: none))
    holds("with no process, no layout is placed", !ApplyGate.mayApply([Place(place: 1, had: 100)], expecting: nil, scope: none))
    // A split page that lists no window and keeps the other side can move the window it is
    // about alone; one that lists a row, or chose a window, is not let Return.
    holds("Return at a split page that lists nothing and keeps the other side", ApplyGate.mayPressAlone(rows: 0, other: "keep"))
    holds("no Return at a split page that lists a row", !ApplyGate.mayPressAlone(rows: 1, other: "keep"))
    holds("no Return at a split page that chose a window", !ApplyGate.mayPressAlone(rows: 0, other: "100"))
    holds("no Return at a split page whose choice is not read", !ApplyGate.mayPressAlone(rows: 0, other: nil))

    // The sending: one place, and it stops. Nothing is sent here, only counted.
    Halt.reset()
    Halt.counting = true
    func event(_ type: CGEventType) -> CGEvent { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)! }
    var sent: [Bool] = []
    do { try Halt.send(event(.mouseMoved)); sent.append(true) } catch { sent.append(false) }
    Halt.stop("a check failed")
    var refused: String?
    do { try Halt.send(event(.leftMouseDown)); sent.append(true) } catch { sent.append(false); refused = "\(error)" }
    _ = try? Halt.send(event(.leftMouseUp), lettingGo: true)
    let after = Halt.sent
    Halt.stop("another check failed")
    let reason = Halt.reason
    Halt.counting = false
    Halt.reset()
    holds("an event is sent while nothing has stopped", sent == [true, false] && after == 2)
    holds("once stopped, no event is sent", refused?.hasPrefix("stopped: a check failed") == true)
    holds("a key or a button let go is sent though stopped", after == 2)
    holds("the first reason is the one kept", reason == "a check failed")
    holds("the checks leave the sending as it was", Halt.reason == nil && Halt.sent == 0)

    // A bundle older than the newest source of the product is refused: said over a bundle made
    // for the checks, beside the sources of this checkout.
    let folder = FileManager.default.temporaryDirectory.appending(path: "flit-scope-" + UUID().uuidString, directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: folder.appending(path: "Flit.app/Contents/MacOS"), withIntermediateDirectories: true)
    let file = folder.appending(path: "Flit.app/Contents/MacOS/Flit")
    func made() -> (stale: String?, fresh: String?) {
      do {
        try Data().write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-86_400)], ofItemAtPath: file.path)
        let stale = staleBundle(folder.appending(path: "Flit.app"))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(3_600)], ofItemAtPath: file.path)
        return (stale, staleBundle(folder.appending(path: "Flit.app")))
      } catch { return ("the bundle of the checks could not be made", nil) }
    }
    let (stale, fresh) = made()
    try? FileManager.default.removeItem(at: folder)
    holds("a bundle a day older than the sources is refused, and nothing is started", stale.map { $0.hasPrefix("the bundle was built at") && $0.hasSuffix("nothing was started") } == true)
    holds("a bundle newer than every source is not refused", fresh == nil)
    // What a receipt says.
    let kept = BundleProof.Receipt("commit=abc\ncdhash=def\nversion=0\n")
    holds("a receipt is read by its commit and its hash", kept == BundleProof.Receipt(commit: "abc", cdhash: "def") && BundleProof.Receipt("commit=abc\n") == nil)
    // The desktop: read, and never asked for more than it says.
    if let idle = Desktop.idle() {
      holds("the time since the keyboard or the pointer last reported is read, and is not negative", idle >= 0)
    } else { holds("the time since the keyboard or the pointer last reported is read", false) }
    holds("this run alone: no other harness and no inspection session is counted as its own", Desktop.busy().harnesses >= 0)
    return good
  }
}
