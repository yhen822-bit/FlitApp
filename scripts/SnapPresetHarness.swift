import AppKit
import ApplicationServices

// The scenarios of the third phase, driven with the rest of the layout harness: a window
// dragged to an edge of its screen, and layouts saved, placed and removed by name. As
// everywhere in the harness, what is expected is worked out here from the screen and from the
// frames read back, never from the code of the product. Nothing is sent before it is read
// that the frontmost application is the one the run started, that its key window is the one
// the step is about, that the point of a drag is on that window and that nobody else is at
// the keyboard. The pointer is let go at the end of a drag whatever happens on the way.

// MARK: The screen

/// The places a dragged window can be taken to, as the screen has them: the two halves of its
/// usable area, the whole of it, and its upper quarters.
enum Zones {
  static var usable: CGRect {
    guard let screen = NSScreen.screens.first else { return .zero }
    let visible = screen.visibleFrame
    return CGRect(x: visible.minX, y: screen.frame.maxY - visible.maxY, width: visible.width, height: visible.height)
  }
  private static var half: CGFloat { (usable.width / 2).rounded() }
  static var left: CGRect { CGRect(x: usable.minX, y: usable.minY, width: half, height: usable.height) }
  static var right: CGRect { CGRect(x: usable.minX + half, y: usable.minY, width: usable.width - half, height: usable.height) }
  static var whole: CGRect { usable }
  static var upperLeft: CGRect {
    CGRect(x: usable.minX, y: usable.minY, width: half, height: floor(usable.height / 2))
  }
  /// A frame as shares of the usable area, counted from its top left corner.
  static func shares(_ frame: CGRect) -> [Double] {
    [Double(frame.minX - usable.minX) / Double(usable.width), Double(frame.minY - usable.minY) / Double(usable.height),
     Double(frame.width) / Double(usable.width), Double(frame.height) / Double(usable.height)]
  }
  /// A point of the pointer in a zone, just inside the edge it is named by. Above the usable
  /// area is the bar of the menus: the pointer goes there, the window waits below it.
  static func point(_ edge: String) -> CGPoint {
    let middle = CGPoint(x: usable.minX + usable.width / 2, y: usable.minY + usable.height / 2)
    switch edge {
    case "left": return CGPoint(x: usable.minX + 2, y: middle.y)
    case "right": return CGPoint(x: usable.minX + usable.width - 2, y: middle.y)
    case "top": return CGPoint(x: middle.x, y: usable.minY - 12)
    case "top left": return CGPoint(x: usable.minX + 2, y: usable.minY - 12)
    default: return middle
    }
  }
}

/// Whether two frames are the same place to within a point or two.
func near(_ one: CGRect, _ other: CGRect, within tolerance: CGFloat = 2) -> Bool {
  abs(one.minX - other.minX) <= tolerance && abs(one.minY - other.minY) <= tolerance
    && abs(one.width - other.width) <= tolerance && abs(one.height - other.height) <= tolerance
}

extension CGRect {
  func rounded() -> CGRect {
    CGRect(x: minX.rounded(), y: minY.rounded(), width: width.rounded(), height: height.rounded())
  }
}

// MARK: The pointer

extension LayoutHarness {
  private static func pointer(_ type: CGEventType, at point: CGPoint) throws {
    guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
      try fail("no mouse event")
    }
    event.setIntegerValueField(.mouseEventClickState, value: type == .mouseMoved ? 0 : 1)
    try Halt.send(event, lettingGo: type == .leftMouseUp)
    lastOwnEvent = .now
    usleep(12_000)
  }

  /// A point where a window can be taken by its bar and carried: away from its buttons, and in
  /// a browser away from its tabs and its other controls, which is the empty end of its tab
  /// strip. What is under the point belongs to the window, is nothing that can be pressed,
  /// and nothing covers it.
  static func carried(_ window: Int) throws -> (element: AXUIElement, point: CGPoint, frame: CGRect) {
    guard let documents, let config else { try fail("no document windows") }
    let element = try documents.element(window)
    let frame = axFrame(element)
    let tries = config.real && window != 0
      ? stride(from: frame.maxX - 150, to: frame.minX + 320, by: -24).map { CGPoint(x: $0, y: frame.minY + 12) }
      : [CGPoint(x: frame.minX + 140, y: frame.minY + 14)]
    for point in tries {
      guard (try? aim(point, at: element)) == true else { continue }
      var hit: AXUIElement?
      guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
        let hit
      else { continue }
      // A tab, a button or a field of the page takes a press; the strip it lies in does not.
      // The strip of tabs of a browser lies six groups under its window.
      var chain: AXUIElement? = hit
      for _ in 0..<8 {
        guard let current = chain else { break }
        if same(current, element) { return (element, point, frame) }
        var actions: CFArray?
        AXUIElementCopyActionNames(current, &actions)
        if (actions as? [String] ?? []).contains(kAXPressAction as String) { break }
        chain = axElement(current, kAXParentAttribute)
      }
    }
    // Said for the record: what is under the first point, and what stands in front of it.
    var under = "nothing"
    if let point = tries.first {
      var hit: AXUIElement?
      AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
      if let hit {
        var owner: pid_t = 0
        AXUIElementGetPid(hit, &owner)
        under = "\(axString(hit, kAXRoleAttribute))/\(axString(hit, kAXSubroleAttribute)) of \(owner), the window's own bar reached by walking up: \((try? aim(point, at: element)) == true)"
      }
      under += "; in front: \(inFront(CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: documents.pid).map { "pid \($0.pid) layer \($0.layer) at \(rectText($0.frame))" })"
    }
    try fail(
      "no point of the bar of window \(window) can be taken among \(tries.map { "(\(Int($0.x)),\(Int($0.y)))" }.joined(separator: " ")) in \(frame); under the first: \(under)")
  }

  /// Takes a window at a point of its bar and holds the button while `during` runs, with the
  /// point of the pointer as it moves. Nothing in between waits on the run loop: from the
  /// moment the button goes down to the moment it is let go, this is one unbroken stretch of
  /// code, and the button is let go at its end whatever happened on the way.
  static func holding(_ window: Int, at point: CGPoint, _ what: String, _ during: (inout CGPoint) throws -> Void) async throws {
    try quiet(what, key: window)
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    guard let documents, let element = try? documents.element(window), try aim(point, at: element) else {
      try fail("stopped: the point of '\(what)' is not on window \(window)")
    }
    try await Task.sleep(for: .milliseconds(80))
    var now = point
    defer {
      // Whatever happened on the way, the button is not left held.
      if CGEventSource.buttonState(.hidSystemState, button: .left) { try? pointer(.leftMouseUp, at: now) }
    }
    try pointer(.mouseMoved, at: point)
    try pointer(.leftMouseDown, at: point)
    heldSince = .now
    usleep(60_000)
    try during(&now)
  }

  /// When the button went down, and whether the watchdog has had to let it go.
  static var heldSince: Date?
  static var letGoByWatchdog = false

  /// Waits for a condition or for a time to pass, without leaving the code that holds the
  /// button; outside input ends the wait as everywhere.
  static func pause(_ seconds: TimeInterval, until condition: () -> Bool = { false }) throws {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
      try watchInput()
      if condition() { return }
      usleep(20_000)
    }
  }

  /// Moves the pointer, with the button held, to a point in small steps, as a hand would.
  static func carry(_ point: inout CGPoint, to end: CGPoint, steps: Int = 30) throws {
    let start = point
    for step in 1...steps {
      let share = CGFloat(step) / CGFloat(steps)
      point = CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
      try watchInput()
      try pointer(.leftMouseDragged, at: point)
      usleep(18_000)
    }
  }

  /// Lets the button go where the pointer is.
  static func letGo(at point: CGPoint) {
    usleep(150_000)
    heldSince = nil
    try? pointer(.leftMouseUp, at: point)
  }

  /// The frame of a window once it has stopped moving.
  static func still(_ window: Int) async throws -> CGRect {
    guard let documents else { try fail("no document windows") }
    return await settled(try documents.element(window))
  }

  /// Whether a window let go stayed where the drag had left it: there, of the same size, and
  /// not at any of the places a snap would have taken it. A window dragged by posted events
  /// does not stop exactly under the pointer, above all near an edge of the screen: where it
  /// stopped is read while the button is still held.
  static func stayed(_ after: CGRect, _ held: CGRect, _ before: CGRect) -> Bool {
    guard near(after, held), held.size == before.size, held.origin != before.origin else { return false }
    return ![Zones.left, Zones.right, Zones.whole, Zones.upperLeft].contains { near(after, $0, within: 6) }
  }

  /// Whether a window other than these moved between two readings.
  static func othersMoved(_ before: [Int: CGRect], apartFrom windows: [Int]) -> Bool {
    let now = frames()
    return now.contains { !windows.contains($0.key) && $0.value != before[$0.key] }
  }
}

extension Flit {
  /// The preview of a snap while it is shown: the frame it is drawn in and what it says.
  var snapPreview: (frame: CGRect, saying: String)? {
    for window in windows {
      func walk(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
        if axIdentifier(element) == "snap.preview" { return element }
        guard depth > 0 else { return nil }
        for child in axChildren(element) { if let found = walk(child, depth - 1) { return found } }
        return nil
      }
      guard let shape = walk(window, 6) else { continue }
      let saying = [kAXDescriptionAttribute, kAXTitleAttribute].map { axString(shape, $0) }.first { !$0.isEmpty } ?? ""
      return (axFrame(window), saying)
    }
    return nil
  }
}

// MARK: Dragging a window to an edge

extension LayoutHarness {
  /// Where the trace of the session was left at the start of a drag.
  private static var traceMark = 0

  /// Drags a window by its bar to a point, waits there for `waiting` seconds, and lets it go. Tells what was shown
  /// before the button was let go, what the trace says of it, and where the window ended.
  static func dragged(
    _ window: Int, to end: CGPoint, scenario: String, waiting: TimeInterval = 0.7,
    during it: ((inout CGPoint) throws -> Void)? = nil
  ) async throws -> (bar: CGPoint, before: CGRect, held: CGRect, after: CGRect, preview: (frame: CGRect, saying: String)?, trace: [String], others: Bool) {
    guard let flit else { try fail("no session") }
    try await documents?.front(window)
    let (_, bar, before) = try carried(window)
    let beforeAll = frames()
    var preview: (frame: CGRect, saying: String)?
    var held = before
    traceMark = flit.traced(from: 0).count
    let element = try documents?.element(window)
    try await holding(window, at: bar, "dragging \(letters[window]) from (\(Int(bar.x)),\(Int(bar.y)))") { point in
      try carry(&point, to: end)
      if let it { try it(&point) } else { try pause(waiting) }
      try pause(0.2)
      preview = flit.snapPreview
      if let element { held = axFrame(element) }
      letGo(at: point)
    }
    try await Task.sleep(for: .milliseconds(250))
    let after = try await still(window)
    // The pointer leaves the bar of the window: left over a button of it once it is moved or
    // put back, it would open the menu that hovering a button of the title shows, and the
    // application would be held in that menu. The middle of a window is its content.
    park(at: CGPoint(x: after.midX, y: after.midY))
    return (bar, before, held, after, preview, flit.traced(from: traceMark), othersMoved(beforeAll, apartFrom: [window]))
  }

  /// The words of a trace line after its stamp.
  static func said(_ lines: [String]) -> [String] {
    lines.filter { !$0.isEmpty }.map { $0.split(separator: " ", maxSplits: 1).last.map(String.init) ?? $0 }
  }

  /// Runs the restore command of the launcher on a window and holds that it is back where it
  /// stood.
  @discardableResult
  static func restored(_ window: Int, to frame: CGRect, scenario: String) async throws -> Bool {
    guard let flit, let config else { try fail("no session") }
    try await documents?.front(window)
    try await selectLauncherRow(titles[.restore]!, on: window)
    try await key(`return`, "Return on '\(titles[.restore]!)'")
    guard try await wait(5, { flit.panel == nil }) else { try fail("the launcher did not close after '\(titles[.restore]!)'") }
    let now = try await still(window)
    if near(now, frame) { ok("\(config.name)/\(scenario): '恢复' put \(letters[window]) back at \(text(now))") }
    else { bad("\(config.name)/\(scenario): '恢复' left \(letters[window]) at \(text(now)), not at \(text(frame))") }
    return near(now, frame)
  }

  /// What a drag that showed nothing ends as: the window where the pointer left it.
  static func followed(
    _ seen: (bar: CGPoint, before: CGRect, held: CGRect, after: CGRect, preview: (frame: CGRect, saying: String)?, trace: [String], others: Bool),
    on window: Int, label: String, what: String, scenario: String, action: String, previewOnTheWay: Bool = false
  ) async throws {
    if seen.preview == nil { ok("\(label): \(what), nothing was shown") }
    else { bad("\(label): \(what), a preview was shown at \(seen.preview.map { text($0.frame) } ?? "")") }
    if stayed(seen.after, seen.held, seen.before) {
      ok("\(label): let go, the window stays where the drag left it, at \(text(seen.after)), not at an edge")
    } else {
      bad("\(label): let go, the window at \(text(seen.after)), where the drag held it \(text(seen.held)) from \(text(seen.before))")
    }
    let lines = said(seen.trace)
    let wrong = lines.contains { $0.contains("applied") } || (!previewOnTheWay && lines.contains { $0.contains("preview") })
    if wrong { bad("\(label): the trace tells of a preview that was not to be shown or of something applied: \(lines)") }
    else { note("\(label): trace \(lines.joined(separator: " → "))") }
    if seen.others { bad("\(label): another window moved during the drag") }
    let passes = seen.preview == nil && stayed(seen.after, seen.held, seen.before) && !seen.others && !wrong
    steps.append(Step(
      scenario: scenario, action: action, before: [letters[window]: text(seen.before)], requested: nil, expected: text(seen.held),
      expectedPartner: nil, noticeExpected: false, actual: text(seen.after), partner: nil, othersMoved: seen.others, notice: nil,
      passes: passes))
  }

  /// One edge: dragged there, the window shows where it would go, goes there when let go, and
  /// the restore command brings it back. Nothing else moves.
  static func snapEdge(_ window: Int, to edge: String, expected: CGRect, command: String, title: String, scenario: String) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let written = try await whatWasWritten()
    let seen = try await dragged(window, to: Zones.point(edge), scenario: scenario)
    _ = try await bystanders(apartFrom: [window], since: written, "a drag of \(letters[window]) to the \(edge): the other windows")
    var good = true
    if let preview = seen.preview, near(preview.frame, expected), preview.saying == "松开鼠标：" + title {
      ok("\(label): \(letters[window]) dragged to the \(edge) showed '\(preview.saying)' at \(text(preview.frame))")
    } else {
      bad("\(label): \(letters[window]) dragged to the \(edge) showed \(seen.preview.map { "\(text($0.frame)) '\($0.saying)'" } ?? "nothing"), expected \(text(expected))")
      good = false
    }
    if near(seen.after, expected) { ok("\(label): let go on the \(edge), \(letters[window]) at \(text(seen.after))") }
    else { bad("\(label): let go on the \(edge), \(letters[window]) at \(text(seen.after)), expected \(text(expected))"); good = false }
    if flit.snapPreview != nil { bad("\(label): the preview is still shown after the window was let go"); good = false }
    let lines = said(seen.trace).filter { $0.contains("preview ") || $0.contains("let go") || $0.contains("applied") || $0.contains("refused") }
    let previewed = lines.contains { $0.hasPrefix("preview window.\(command)") }
    let letGo = lines.contains { $0 == "let go on window.\(command)" }
    // Who put the window there: Flit, by its command, or the system by its own tiling of
    // windows dragged to an edge, which Flit leaves alone where it finds it.
    let applied = lines.contains { $0.hasPrefix("applied window.\(command)") }
    let deferred = lines.contains { $0.hasPrefix("left alone: the window moved by itself") }
    let refused = lines.contains { $0.hasPrefix("refused") }
    var back = true
    if previewed, letGo, applied {
      note("\(label): trace \(lines.joined(separator: " → "))")
      back = try await restored(window, to: seen.held, scenario: scenario)
    } else if previewed, letGo, deferred {
      note("\(label): at the \(edge) the system tiled the window by its own setting once it was let go, and Flit left it alone: trace \(lines.joined(separator: " → "))")
    } else {
      bad("\(label): the trace \(lines), expected a preview, the letting go and then either Flit applying window.\(command) or the system tiling by itself")
      good = false
      if refused { good = false }
    }
    if seen.others { bad("\(label): another window moved during the drag"); good = false }
    steps.append(Step(
      scenario: scenario, action: "drag \(letters[window]) to the \(edge), let go", before: [letters[window]: text(seen.held)],
      requested: applied ? "Flit: window.\(command)" : (deferred ? "the system's own tiling, Flit deferring" : "none"),
      expected: text(expected), expectedPartner: nil, noticeExpected: false, actual: text(seen.after), partner: nil,
      othersMoved: seen.others, notice: lines.last, passes: good && back))
  }

  /// With the setting off, as it is by default: a window dragged to an edge shows nothing and
  /// goes where the pointer takes it.
  static func snapOff(_ scenario: String) async throws {
    guard let config else { try fail("no config") }
    let seen = try await dragged(0, to: Zones.point("left"), scenario: scenario)
    try await followed(seen, on: 0, label: "\(config.name)/\(scenario)", what: "with the setting off, at the left edge",
      scenario: scenario, action: "drag A to the left edge with the setting off")
  }

  /// The edges of a screen: left, right, the whole of it from the top, and its upper left
  /// quarter from the corner.
  static func snapEdges(_ scenario: String, on windows: [Int] = [0, 1, 0, 1]) async throws {
    try await snapEdge(windows[0], to: "left", expected: Zones.left, command: "left", title: "左半屏", scenario: scenario)
    try await snapEdge(windows[1], to: "right", expected: Zones.right, command: "right", title: "右半屏", scenario: scenario)
    try await snapEdge(windows[2], to: "top", expected: Zones.whole, command: "maximize", title: "最大化", scenario: scenario)
    try await snapEdge(windows[3], to: "top left", expected: Zones.upperLeft, command: "topLeft", title: "左上四分之一", scenario: scenario)
  }

  /// Taken into an edge and out again before the button is let go: the preview goes with it,
  /// and the window stays where it is let go.
  static func snapAway(_ scenario: String) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let out = CGPoint(x: Zones.usable.minX + Zones.usable.width / 2, y: Zones.usable.minY + Zones.usable.height / 2)
    let seen = try await dragged(0, to: out, scenario: scenario, during: { point in
      try carry(&point, to: Zones.point("left"))
      try pause(3, until: { flit.snapPreview != nil })
      if let atEdge = flit.snapPreview { ok("\(label): on the way, at the left edge, '\(atEdge.saying)' at \(text(atEdge.frame))") }
      try pause(0.2)
      try carry(&point, to: out)
      try pause(0.5)
    })
    try await followed(seen, on: 0, label: label, what: "taken into the left edge and out again", scenario: scenario,
      action: "drag A to the left edge and away again", previewOnTheWay: true)
    if said(seen.trace).contains("off the edges"), said(seen.trace).contains("let go: off the edges") {
      ok("\(label): the trace says 'off the edges', then 'let go: off the edges'")
    } else { bad("\(label): the trace \(said(seen.trace))") }
  }

  /// Escape while the button is held: the preview goes, and nothing is done when it is let go.
  static func snapEscape(_ scenario: String, on window: Int = 0) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    var atEdge: (frame: CGRect, saying: String)?
    let seen = try await dragged(window, to: Zones.point("left"), scenario: scenario, during: { point in
      try carry(&point, to: Zones.point("left"))
      try pause(3, until: { flit.snapPreview != nil })
      atEdge = flit.snapPreview
      try pause(0.2)
      try quiet("Escape while the button is held", key: window)
      try post(escape, down: true)
      try post(escape, down: false)
      try pause(0.3)
    })
    if let atEdge { ok("\(label): before Escape '\(atEdge.saying)' was shown at \(text(atEdge.frame))") }
    else { bad("\(label): no preview at the left edge before Escape") }
    try await followed(seen, on: window, label: label, what: "after Escape, let go at the left edge", scenario: scenario,
      action: "drag \(letters[window]) to the left edge, Escape, let go", previewOnTheWay: true)
    if said(seen.trace).contains("cancelled by escape while following"), said(seen.trace).contains("let go: cancelled") {
      ok("\(label): the trace says 'cancelled by escape while following', then 'let go: cancelled'")
    } else { bad("\(label): the trace \(said(seen.trace))") }
  }

  /// A corner of a window taken to an edge: the window changes size and nothing is shown, as
  /// it is not being moved.
  static func snapResize(_ scenario: String) async throws {
    guard let flit, let config, let documents else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    try await documents.front(0)
    let before = frames()[0] ?? .zero
    let corner = CGPoint(x: before.maxX - 3, y: before.maxY - 3)
    traceMark = flit.traced(from: 0).count
    var shown = false
    try await holding(0, at: corner, "taking the lower right corner of A") { point in
      try carry(&point, to: CGPoint(x: Zones.usable.maxX - 2, y: point.y + 60))
      try pause(0.7)
      shown = flit.snapPreview != nil
      letGo(at: point)
    }
    let after = try await still(0)
    let trace = said(flit.traced(from: traceMark))
    var good = true
    if !shown { ok("\(label): while the window was resized nothing was shown") }
    else { bad("\(label): a preview was shown while the window was resized"); good = false }
    if abs(after.minX - before.minX) <= 2, abs(after.minY - before.minY) <= 2, after.width > before.width {
      ok("\(label): resized from \(text(before)) to \(text(after)), its place kept")
    } else { bad("\(label): the resize ended at \(text(after)) from \(text(before))"); good = false }
    if trace.contains(where: { $0.contains("preview") || $0.contains("applied") }) { bad("\(label): the trace \(trace)"); good = false }
    else { note("\(label): trace \(trace.joined(separator: " → "))") }
    try await documents.place(0, before)
    good = good && !shown && abs(after.minX - before.minX) <= 2 && abs(after.minY - before.minY) <= 2
      && !trace.contains { $0.contains("preview") || $0.contains("applied") }
    steps.append(Step(
      scenario: scenario, action: "resize A at the right edge", before: [letters[0]: text(before)], requested: nil,
      expected: "larger, in place", expectedPartner: nil, noticeExpected: false, actual: text(after), partner: nil,
      othersMoved: false, notice: nil, passes: good))
  }

  /// Text dragged inside an editable document, to the edge of its screen and of its window:
  /// the window does not move, so nothing is shown and nothing is done. The text is let go
  /// inside its own window, where it stays in the document: nothing is dropped elsewhere.
  static func snapText(_ scenario: String, on window: Int = 1) async throws {
    guard let flit, let config, let documents else { try fail("no session") }
    guard config.editable[window] == 1 else { try fail("window \(window) is not editable in this configuration") }
    let label = "\(config.name)/\(scenario)"
    // With its left edge at the edge of the screen, a point just inside the window is in the zone of the edge.
    let frame = CGRect(x: Zones.usable.minX, y: Zones.usable.minY + 320, width: 760, height: 480)
    try await documents.place(window, frame)
    try await documents.front(window)
    // The first numbered line of the document, across its text.
    let line = CGPoint(x: frame.minX + 60, y: frame.minY + 156)
    // First a stretch of the line is selected, by dragging across it.
    try await holding(window, at: line, "selecting a line of \(letters[window])") { point in
      try carry(&point, to: CGPoint(x: frame.minX + 420, y: line.y), steps: 12)
      letGo(at: point)
    }
    let selection = try await documents.probe(window).insertion
    if selection.hasSuffix(",0") || selection == "0,0" {
      note("\(label): nothing is selected in \(letters[window]) (\(selection)); the text cannot be dragged there")
    } else { note("\(label): \(letters[window]) has a selection of \(selection.split(separator: ",").last ?? "?") characters") }
    traceMark = flit.traced(from: 0).count
    var shown = false
    try await holding(window, at: CGPoint(x: frame.minX + 200, y: line.y), "dragging the selected text of \(letters[window]) to the edge") { point in
      try carry(&point, to: CGPoint(x: frame.minX + 4, y: line.y), steps: 16)
      try pause(0.7)
      shown = flit.snapPreview != nil
      letGo(at: point)
    }
    let after = try await still(window)
    let trace = said(flit.traced(from: traceMark))
    var good = true
    if near(after, frame) { ok("\(label): the text was dragged to the edge and \(letters[window]) stayed at \(text(after))") }
    else { bad("\(label): the window moved to \(text(after)) while its text was dragged"); good = false }
    if !shown { ok("\(label): nothing was shown while text was dragged") }
    else { bad("\(label): a preview was shown while text was dragged"); good = false }
    if trace.contains(where: { $0.contains("preview") || $0.contains("applied") }) { bad("\(label): the trace \(trace)"); good = false }
    else { note("\(label): trace \(trace.joined(separator: " → "))") }
    good = good && !shown && !trace.contains { $0.contains("preview") || $0.contains("applied") }
    steps.append(Step(
      scenario: scenario, action: "drag the selected text of \(letters[window]) to the left edge", before: [letters[window]: text(frame)],
      requested: nil, expected: text(frame), expectedPartner: nil, noticeExpected: false, actual: text(after), partner: nil,
      othersMoved: false, notice: nil, passes: good))
  }

  /// The setting as it is changed in the settings of the session: on, a drag snaps; off
  /// again, nothing; all without the session starting again.
  static func snapSetting(_ scenario: String) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    var good = true
    for on in [true, false] {
      try flit.pressStatusItem("设置…")
      try await openSettings(section: "窗口管理")
      guard let toggle = setting("settings.snap") else { try fail("no switch for the setting in the settings") }
      let was = (ax(toggle, kAXValueAttribute) as? NSNumber)?.boolValue ?? false
      AXUIElementPerformAction(toggle, kAXPressAction as CFString)
      try await Task.sleep(for: .milliseconds(400))
      let now = (ax(toggle, kAXValueAttribute) as? NSNumber)?.boolValue ?? false
      if now == !was, now == on { ok("\(label): the switch went from \(was ? "on" : "off") to \(now ? "on" : "off")") }
      else { bad("\(label): the switch went from \(was) to \(now), expected \(on)"); good = false }
      try await flit.closeSettings()
      try await Task.sleep(for: .milliseconds(400))
      if on {
        try await snapEdge(0, to: "left", expected: Zones.left, command: "left", title: "左半屏", scenario: scenario + "-on")
      } else {
        let seen = try await dragged(0, to: Zones.point("left"), scenario: scenario + "-off")
        try await followed(seen, on: 0, label: label, what: "with the switch off again, at the left edge",
          scenario: scenario, action: "drag A to the left edge with the switch off again")
        good = good && seen.preview == nil && stayed(seen.after, seen.held, seen.before)
      }
    }
    if good { ok("\(label): the setting took effect as it was changed, with no restart") }
  }

  /// Opens the section of the settings named so, as a person clicking it in its sidebar.
  static func openSettings(section: String) async throws {
    guard let flit else { try fail("no session") }
    guard try await wait(8, { !flit.settings.isEmpty }) else { try fail("no settings window") }
    func label(_ element: AXUIElement) -> String {
      for attribute in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
        let text = axString(element, attribute)
        if !text.isEmpty { return text }
      }
      return ""
    }
    guard let button = axAll(flit.settings[0], role: "AXButton").first(where: { label($0) == section }) else {
      try fail("no section '\(section)' in the settings")
    }
    AXUIElementPerformAction(button, kAXPressAction as CFString)
    try await Task.sleep(for: .milliseconds(900))
  }

  /// An element of the settings window of the session by its identifier.
  static func setting(_ identifier: String) -> AXUIElement? {
    for window in flit?.settings ?? [] {
      func walk(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
        if axIdentifier(element) == identifier { return element }
        guard depth > 0 else { return nil }
        for child in axChildren(element) { if let found = walk(child, depth - 1) { return found } }
        return nil
      }
      if let found = walk(window, 24) { return found }
    }
    return nil
  }
}

// MARK: Layouts by name

extension LayoutHarness {
  /// The name the run saves a layout under.
  static let layoutName = "Desk"
  static let saveRow = "保存布局…", savePage = "保存布局", presetsRow = "布局预设"
  static let savedNotice = "已保存布局「\(layoutName)」", deletedNotice = "已删除布局「\(layoutName)」"
  static let failedNotice = "有窗口放不到布局的位置，所有窗口已恢复到调整前"
  static let ready = "回车把各个窗口放到它的位置"

  /// What each window is kept as in a layout: the application it belongs to.
  static func applications(_ windows: [Int]) -> [String] {
    guard let config, let documents else { return [] }
    if config.real { return windows.map { $0 == 0 ? "com.apple.TextEdit" : "com.google.Chrome" } }
    // Each window by the process it belongs to: the run may have more than one application.
    return windows.map { NSRunningApplication(processIdentifier: documents.owner($0))?.bundleIdentifier ?? "" }
  }

  /// An element of the layout panel by its identifier.
  static func inPanel(_ identifier: String) -> AXUIElement? {
    func walk(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
      if axIdentifier(element) == identifier { return element }
      guard depth > 0 else { return nil }
      for child in axChildren(element) { if let found = walk(child, depth - 1) { return found } }
      return nil
    }
    guard let (window, _) = flit?.layout else { return nil }
    return walk(window, 12)
  }

  /// The lines of the panel whose identifier begins so, top to bottom.
  static func rows(_ prefix: String) -> [(id: String, element: AXUIElement, frame: CGRect, label: String)] {
    guard let (window, _) = flit?.layout else { return [] }
    return axAll(window, role: "AXButton").compactMap { element in
      let id = axIdentifier(element)
      guard id.hasPrefix(prefix) else { return nil }
      let label = [kAXDescriptionAttribute, kAXTitleAttribute].map { axString(element, $0) }.first { !$0.isEmpty } ?? ""
      return (id, element, axFrame(element), label)
    }.sorted { $0.frame.minY < $1.frame.minY }
  }

  /// The words at the foot of the panel.
  static var statusText: String? {
    guard let text = inPanel("layout.status") else { return nil }
    return [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute].map { axString(text, $0) }.first { !$0.isEmpty }
  }

  /// The identifier of the line of a window on a page: by the number of the window in the
  /// window server.
  static func line(_ prefix: String, of window: Int) throws -> String {
    guard let number = documents?.windowNumber(window) else { try fail("no number in the window server for window \(window)") }
    return "\(prefix).\(number)"
  }

  /// Clicks a line of the panel by its identifier, moving its list first if the line is not
  /// laid out.
  static func choose(_ identifier: String, on window: Int, _ what: String, paging pager: String) async throws {
    guard let flit, flit.layout != nil else { try fail("no layout panel") }
    for _ in 0..<8 where inPanel(identifier) == nil {
      guard let arrow = inPanel(pager + ".down") else { break }
      let frame = axFrame(arrow)
      try await click(at: CGPoint(x: frame.midX, y: frame.midY), owner: flit.pid, within: frame, key: window, "moving the list down")
    }
    guard let row = inPanel(identifier) else {
      try fail("no line '\(identifier)' in the panel: \(rows("layout.").map { $0.id }.joined(separator: " "))")
    }
    let frame = axFrame(row)
    try await click(at: CGPoint(x: frame.midX, y: frame.midY), owner: flit.pid, within: frame, key: window, what)
    try await Task.sleep(for: .milliseconds(160))
  }

  /// A picture of a page of the layouts. The rows of the windows of other applications, which
  /// these pages name as the list of the split does, are covered before the picture is kept.
  static func pagePicture(_ name: String, scenario: String, on window: Int) async throws {
    guard let flit, let panel = flit.layout?.window, let documents else { return }
    guard let on = onScreen().first(where: { $0.pid == flit.pid && $0.frame.isNear(axFrame(panel)) }) else {
      note("\(config!.name)/\(scenario): the panel is not on screen for a picture")
      return
    }
    try shoot(id: on.id, to: flit.out.appending(path: "\(name).png"))
    let mine = documents.scoped.compactMap { documents.windowNumber($0) }
    let others = (rows("layout.draft.") + rows("layout.place.")).filter { row in
      guard let number = Int(row.id.split(separator: ".").last ?? "") else { return false }
      return !mine.contains(number)
    }
    let file = flit.out.appending(path: "\(name).png")
    let raster = try Raster(file)
    let margin = raster.beyond
    let covered = others.map {
      CGRect(x: $0.frame.minX - axFrame(panel).minX + margin.left - 2, y: $0.frame.minY - axFrame(panel).minY + margin.top, width: $0.frame.width + 4, height: $0.frame.height)
    }
    if !covered.isEmpty { try raster.covered(covered, inFile: file) }
    pictures.append("\(config!.name)/\(name).png")
    note("\(config!.name)/\(scenario): picture \(name).png, \(others.count) rows of other applications covered")
    _ = window
  }

  /// Whether the primary button of the panel says so.
  static func primarySays(_ title: String) -> Bool {
    guard let apply = control("layout.apply") else { return false }
    return [kAXTitleAttribute, kAXDescriptionAttribute].contains { axString(apply.element, $0) == title }
  }

  /// Opens one of the pages of the layouts by its row in the launcher, and holds that the page
  /// is the size given (that of the split page) and that no window moved.
  static func openLayouts(row: String, page: String, on window: Int, scenario: String, size: CGRect?) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let before = frames()
    try await documents?.front(window)
    park(at: parked)
    try await selectLauncherRow(row, on: window)
    try await key(`return`, "Return on '\(row)'")
    guard try await wait(8, { flit.layout != nil }) else { try fail("the page '\(page)' did not open") }
    try await Task.sleep(for: .milliseconds(500))
    let frame = axFrame(flit.layout!.window)
    if let size {
      if near(frame, size, within: 1) { ok("\(label): '\(page)' is the size of the split page, \(Int(frame.width)) × \(Int(frame.height))") }
      else { bad("\(label): '\(page)' is \(Int(frame.width)) × \(Int(frame.height)), the split page \(Int(size.width)) × \(Int(size.height))") }
    }
    let shown = axAll(flit.layout!.window, role: "AXStaticText").map { axString($0, kAXValueAttribute) }.joined(separator: " | ")
    if shown.contains(page) { ok("\(label): the page says '\(page)'") }
    else { bad("\(label): the page does not say '\(page)': \(shown.prefix(120))") }
    if before == frames() { ok("\(label): opening '\(page)' moved no window") }
    else { bad("\(label): opening '\(page)' moved \(frames().filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) to \(text($0.value))" })") }
  }

  /// The frame of the split page, read once for the other pages to be measured against.
  static func splitSize(on window: Int, scenario: String) async throws -> CGRect {
    let seen = try await openPanel(on: window, scenario: scenario)
    let frame = seen.final?.frame ?? .zero
    try await dismiss("Escape", on: window, scenario: scenario, still: frames())
    return frame
  }

  /// Types characters into whatever has the keyboard in the panel.
  static func typing(_ text: String, on window: Int, _ what: String) async throws {
    try quiet(what, key: window)
    guard let flit, flit.layoutFocused else { try fail("the keyboard is not in the layout panel before \(what)") }
    guard CGPreflightPostEventAccess() else { try fail("this harness may not post events") }
    for character in text {
      for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { try fail("no key event") }
        var units = Array(String(character).utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        try Halt.send(event, lettingGo: !down)
        lastOwnEvent = .now
        usleep(30_000)
      }
    }
  }

  /// Puts the windows of a layout away from where it has them, each apart from the others.
  static func scattered(_ windows: [Int]) async throws {
    // Each wholly on the screen: a frame reaching past its edge can be set by the fixture
    // itself, and not reached again through accessibility, which keeps a window to the screen.
    let usable = Zones.usable
    for (index, window) in windows.enumerated() {
      try await documents?.place(
        window,
        CGRect(x: usable.minX + 160 + CGFloat(index % 3) * 330, y: usable.minY + 220 + CGFloat(index) * 70, width: 760, height: 480))
    }
  }

  /// The frames of the places of the saved layout, as the shares kept say of this screen.
  static func places() async throws -> [CGRect] {
    guard let flit else { try fail("no session") }
    let saved = try flit.savedLayouts()
    guard let kept = saved.first(where: { $0["name"] as? String == layoutName }), let slots = kept["slots"] as? [[String: Any]] else {
      try fail("no layout '\(layoutName)' among \(saved.map { $0["name"] ?? "" })")
    }
    return slots.compactMap { slot in
      guard let x = slot["x"] as? Double, let y = slot["y"] as? Double, let width = slot["width"] as? Double,
        let height = slot["height"] as? Double
      else { return nil }
      return CGRect(
        x: Zones.usable.minX + x * Zones.usable.width, y: Zones.usable.minY + y * Zones.usable.height,
        width: width * Zones.usable.width, height: height * Zones.usable.height).rounded()
    }
  }

  /// The places of the layout in view as its lines tell them: for each, the number of the
  /// window it is had for in the window server, and nil where it is open.
  static var places: [Place] { Places.shown(by: rows("layout.slot.").map(\.id)) }

  /// The windows the run means, by their numbers in the window server, as the panel names a row.
  static func numbers(_ windows: [Int]) throws -> [CGWindowID] {
    try windows.map { window in
      guard let number = documents?.windowNumber(window) else { try fail("no number in the window server for window \(letters[window])") }
      return CGWindowID(number)
    }
  }

  /// Lets Return place a layout only where every place is had for a window the run started,
  /// exactly those the run means, a place each, each read by its number. Any other, and the run
  /// stops: Return is not pressed, whatever the page says it is ready to do.
  static func gate(_ windows: [Int], scenario: String) async throws {
    noteWindows()
    let meant = try numbers(windows)
    let shown = places
    note("\(config!.name)/\(scenario): before Return the places are \(Places.said(shown)); the run means \(meant.map(String.init).joined(separator: ", "))")
    guard shown.count == windows.count, ApplyGate.mayApply(shown, expecting: meant, scope: scope) else {
      try fail("stopped: the places are \(Places.said(shown)), not had for the run's windows \(meant.map(String.init).joined(separator: ", ")), a place each; Return is not pressed")
    }
  }

  /// Opens the saved layout on its page and names each window for its place, by its number.
  static func settle(_ windows: [Int], on key: Int, scenario: String) async throws -> [Int: CGRect] {
    try await press(`return`, on: key, "Return on the list")
    try await Task.sleep(for: .milliseconds(300))
    let meant = try numbers(windows)
    for (index, window) in windows.enumerated() {
      let place = index + 1
      let line = "layout.place.\(place).\(meant[index])"
      // A place that is had lists nothing under it. Its own line says which window it is had
      // for, by number: nothing goes by a name or a title, which another window could share.
      if places.first(where: { $0.place == place })?.had == meant[index] {
        ok("\(scenario): place \(place) is had for \(letters[window]), its line says so by number \(meant[index])")
      } else {
        // A place that is open lists under it the windows that may be named there, further
        // down than the page shows at once where there are many: the list is moved first. The
        // run's window is named for the place by its line, which carries its number.
        try await choose(line, on: key, "naming \(letters[window]) for place \(place)", paging: "layout.preset")
      }
    }
    try await gate(windows, scenario: scenario)
    return frames()
  }

  /// Saves where windows stand as a layout under a name, and holds that nothing moved and that
  /// what is kept is the place and the application of each window and nothing else.
  /// `standing`: where each window stands to be saved; the two halves by default.
  static func presetSave(_ scenario: String, windows: [Int] = [0, 1], standing: [CGRect]? = nil) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    // The layout is saved from windows standing as halves: one each way.
    let standing = standing ?? [Zones.left, Zones.right]
    guard standing.count >= windows.count else { try fail("no place to stand for each window") }
    for (window, frame) in zip(windows, standing) { try await documents?.place(window, frame) }
    let written = try await whatWasWritten()
    let size = try await splitSize(on: windows[0], scenario: scenario)
    try await openLayouts(row: saveRow, page: savePage, on: windows[0], scenario: scenario, size: size)
    let before = frames()
    // The window the command is about is chosen from the start; the other is chosen by its line.
    let mine = try line("layout.draft", of: windows[0])
    if let row = inPanel(mine), axBool(row, kAXSelectedAttribute), statusText == "已选 1 个" {
      ok("\(label): \(letters[windows[0]]) is chosen from the start; the panel says '\(statusText!)'")
    } else { bad("\(label): \(letters[windows[0]]) is not chosen from the start, or the panel says '\(statusText ?? "nothing")'") }
    if control("layout.apply").map({ !axBool($0.element, kAXEnabledAttribute) }) == true { ok("\(label): nothing can be saved until there is a name") }
    else { bad("\(label): the layout can be saved without a name") }
    for window in windows.dropFirst() {
      try await choose(try line("layout.draft", of: window), on: windows[0], "choosing \(letters[window]) for the layout", paging: "layout.draft")
    }
    if statusText == "已选 \(windows.count) 个" { ok("\(label): the panel says '\(statusText!)'") }
    else { bad("\(label): the panel says '\(statusText ?? "nothing")', expected '已选 \(windows.count) 个'") }
    // The name is typed into its field, which is clicked in first.
    guard let field = inPanel("layout.name") else { try fail("no field for the name on the page") }
    let fieldFrame = axFrame(field)
    try await click(at: CGPoint(x: fieldFrame.midX, y: fieldFrame.midY), owner: flit.pid, within: fieldFrame, key: windows[0], "the field of the name")
    try await typing(layoutName, on: windows[0], "typing the name")
    let typed = inPanel("layout.name").map { axString($0, kAXValueAttribute) } ?? ""
    if typed == layoutName { ok("\(label): the field holds '\(typed)'") }
    else { bad("\(label): the field holds '\(typed)', expected '\(layoutName)'") }
    try await pagePicture("panel-save", scenario: scenario, on: windows[0])
    try await press(`return`, on: windows[0], "Return in the field of the name")
    try await Task.sleep(for: .milliseconds(600))
    var lines: [String] = []
    for window in flit.layout.map({ [$0.window] }) ?? [] { dump(window, 0, &lines) }
    try lines.joined(separator: "\n").write(to: flit.out.appending(path: "save-page-ax.txt"), atomically: true, encoding: .utf8)
    guard try await wait(4, { flit.layout == nil }) else {
      try fail("the page did not close after Return: it says '\(statusText ?? "nothing")', the field '\(inPanel("layout.name").map { axString($0, kAXValueAttribute) } ?? "none")', the notice '\(flit.notice() ?? "none")', Flit's focus \(flit.observe()?.focus ?? "none")")
    }
    let notice = flit.notice()
    if notice == savedNotice { ok("\(label): the notice '\(notice!)'") }
    else { bad("\(label): the notice is '\(notice ?? "none")'") }
    let after = frames()
    if after == before { ok("\(label): saving the layout moved no window") }
    else { bad("\(label): saving the layout moved \(after.filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) to \(text($0.value))" })") }
    _ = try await bystanders(apartFrom: [], since: written, "saving the layout: every window")
    // What is kept: the places as shares of the screen, and for each its application alone.
    let kept = try flit.savedLayouts()
    let slots = (kept.first { $0["name"] as? String == layoutName })?["slots"] as? [[String: Any]] ?? []
    let shares = slots.compactMap { slot -> [Double]? in
      guard let x = slot["x"] as? Double, let y = slot["y"] as? Double, let width = slot["width"] as? Double,
        let height = slot["height"] as? Double
      else { return nil }
      return [x, y, width, height]
    }
    let wanted = windows.map { Zones.shares(before[$0] ?? .zero) }
    if slots.count == windows.count, shares.count == slots.count,
      zip(shares, wanted).allSatisfy({ zip($0, $1).allSatisfy { abs($0 - $1) < 0.002 } })
    {
      ok("\(label): the layout keeps \(slots.count) places as shares of the screen: \(shares.map { $0.map { String(format: "%.3f", $0) }.joined(separator: ",") }.joined(separator: " and "))")
    } else { bad("\(label): the places kept are \(slots)"); }
    let keptApplications = slots.map { $0["application"] as? String ?? "" }
    if keptApplications == applications(windows) { ok("\(label): each place names its application alone") }
    else { bad("\(label): the applications kept are \(keptApplications), expected \(applications(windows))") }
    var raw = ""
    if let data = UserDefaults(suiteName: flit.suite)?.data(forKey: "layoutPresets") { raw = String(decoding: data, as: UTF8.self) }
    if raw.contains("Fixture") || raw.contains("合成") || raw.contains("/Users/") || raw.contains("验收页") {
      bad("\(label): what is kept tells a title or a path: \(raw.prefix(200))")
    } else { ok("\(label): nothing of a title, a path or a document is kept") }
    let passes = notice == savedNotice && after == before && keptApplications == applications(windows) && slots.count == windows.count
      && !(raw.contains("Fixture") || raw.contains("合成") || raw.contains("/Users/") || raw.contains("验收页"))
    steps.append(Step(
      scenario: scenario, action: "save the places of \(windows.map { letters[$0] }) as '\(layoutName)'", before: named(before),
      requested: layoutName, expected: "saved, nothing moved", expectedPartner: nil, noticeExpected: true, actual: "saved", partner: nil,
      othersMoved: after != before, notice: notice, passes: passes))
  }

  /// Places the saved layout after the windows were moved elsewhere: each place is told its
  /// window on the page, nothing moves before Return, and all are where the layout has them.
  static func presetPlace(_ scenario: String, windows: [Int] = [0, 1]) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    let wanted = try await places()
    try await scattered(windows)
    let written = try await whatWasWritten()
    let size = try await splitSize(on: windows[0], scenario: scenario)
    try await openLayouts(row: presetsRow, page: presetsRow, on: windows[0], scenario: scenario, size: size)
    let before = frames()
    if rows("layout.preset.").contains(where: { $0.label.contains(layoutName) }) { ok("\(label): the list tells of '\(layoutName)'") }
    else { bad("\(label): the list has \(rows("layout.preset.").map { "'\($0.label)'" })") }
    try await pagePicture("panel-presets", scenario: scenario, on: windows[0])
    let during = try await settle(windows, on: windows[0], scenario: scenario)
    try await pagePicture("panel-places", scenario: scenario, on: windows[0])
    if during == before { ok("\(label): no window moved while the places were being told their windows") }
    else { bad("\(label): a window moved before Return: \(during.filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) to \(text($0.value))" })") }
    let wasReady = statusText == ready
    if wasReady { ok("\(label): the panel says '\(ready)'") }
    else { bad("\(label): the panel says '\(statusText ?? "nothing")', expected '\(ready)'") }
    try await gate(windows, scenario: scenario)
    try await press(`return`, on: windows[0], "Return to place the layout")
    guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close after Return") }
    let after = frames()
    var good = during == before && wasReady
    for (index, window) in windows.enumerated() {
      if near(after[window] ?? .zero, wanted[index]) { ok("\(label): \(letters[window]) is where the layout has it, \(text(after[window]!))") }
      else { bad("\(label): \(letters[window]) is at \(text(after[window] ?? .zero)), the layout has it at \(text(wanted[index]))"); good = false }
    }
    let others = after.filter { !windows.contains($0.key) }
    let moved = !others.allSatisfy { $0.value == before[$0.key] }
    if !moved { ok("\(label): no window outside the layout moved") }
    else { bad("\(label): a window outside the layout moved: \(others.filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) to \(text($0.value))" })") }
    _ = try await bystanders(apartFrom: windows, since: written, "placing '\(layoutName)': the windows outside it")
    steps.append(Step(
      scenario: scenario, action: "place '\(layoutName)'", before: named(before), requested: layoutName,
      expected: wanted.map(text).joined(separator: " and "), expectedPartner: nil, noticeExpected: false,
      actual: windows.map { text(after[$0] ?? .zero) }.joined(separator: " and "), partner: nil, othersMoved: moved, notice: nil,
      passes: good && !moved))
  }

  /// A restore run on one window of the layout brings them all back.
  static func presetRestore(_ scenario: String, windows: [Int] = [0, 1]) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    try await scattered(windows)
    let written = try await whatWasWritten()
    try await openLayouts(row: presetsRow, page: presetsRow, on: windows[0], scenario: scenario, size: nil)
    let before = frames()
    _ = try await settle(windows, on: windows[0], scenario: scenario)
    try await gate(windows, scenario: scenario)
    try await press(`return`, on: windows[0], "Return to place the layout")
    guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close") }
    let placed = frames()
    try await restored(windows[0], to: before[windows[0]] ?? .zero, scenario: scenario)
    _ = try await bystanders(apartFrom: windows, since: written, "placing '\(layoutName)' and restoring it: the windows outside it")
    let after = frames()
    var good = near(after[windows[0]] ?? .zero, before[windows[0]] ?? .zero)
    for window in windows.dropFirst() {
      if near(after[window] ?? .zero, before[window] ?? .zero) {
        ok("\(label): '恢复' on \(letters[windows[0]]) brought \(letters[window]) back too, from \(text(placed[window] ?? .zero)) to \(text(after[window]!))")
      } else {
        bad("\(label): \(letters[window]) is at \(text(after[window] ?? .zero)) after '恢复' on \(letters[windows[0]]), not back at \(text(before[window] ?? .zero))")
        good = false
      }
    }
    steps.append(Step(
      scenario: scenario, action: "place '\(layoutName)', then '恢复' on \(letters[windows[0]])", before: named(before), requested: "恢复",
      expected: windows.map { text(before[$0] ?? .zero) }.joined(separator: " and "), expectedPartner: nil, noticeExpected: false,
      actual: windows.map { text(after[$0] ?? .zero) }.joined(separator: " and "), partner: nil, othersMoved: false, notice: nil,
      passes: good))
  }

  /// The session ends and starts again with what it saved: the layout is still there, and is placed.
  static func presetRestart(_ scenario: String, windows: [Int] = [0, 1]) async throws {
    guard let flit, let layout, let config, let app else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    try await documents?.front(windows[0])
    flit.quit(keepingSuite: true)
    for _ in 0..<100 where flit.process.isRunning { usleep(100_000) }
    guard !flit.process.isRunning else { try fail("the session did not quit") }
    layout.forget()
    let again = try Flit(
      app: app, out: flit.out, seed: config.seed.merging(hotkeySeed) { ours, _ in ours }, appearance: config.appearance,
      // The session that comes back is told the processes of the run as the first one was.
      extra: ["FLIT_INSPECTION_SNAP_PIDS": scope.named],
      trace: flit.trace, identifier: flit.identifier)
    self.flit = again
    sessions.append(again)
    guard try await wait(25, { !again.settings.isEmpty }) else { try fail("no settings window after the restart") }
    try await Task.sleep(for: .milliseconds(600))
    try await again.closeSettings()
    let kept = try again.savedLayouts()
    if kept.contains(where: { $0["name"] as? String == layoutName }) { ok("\(label): after the restart the layout '\(layoutName)' is still saved") }
    else { bad("\(label): after the restart the saved layouts are \(kept.map { $0["name"] ?? "" })") }
    try await presetPlace(scenario, windows: windows)
  }

  /// A window that will not go where the layout has it: the ones that went already are put
  /// back, and a notice says so. Only the fixture can be told to keep its place.
  static func presetRollback(_ scenario: String, windows: [Int] = [0, 1]) async throws {
    guard let flit, let config, let documents else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    if config.real {
      note("\(label): a window of a real application cannot be made to refuse its place; the rollback is checked with the fixture")
      return
    }
    let reply = try await documents.command("sticky \(windows[1]) 1")
    guard reply == "sticky" else { try fail("the fixture could not make window \(windows[1]) keep its place: \(reply)") }
    try await scattered(windows)
    let written = try await whatWasWritten()
    try await openLayouts(row: presetsRow, page: presetsRow, on: windows[0], scenario: scenario, size: nil)
    let before = frames()
    _ = try await settle(windows, on: windows[0], scenario: scenario)
    try await gate(windows, scenario: scenario)
    try await press(`return`, on: windows[0], "Return to place the layout")
    guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close") }
    try await Task.sleep(for: .milliseconds(300))
    let after = frames()
    let notice = flit.notice()
    _ = try await bystanders(apartFrom: windows, since: written, "the rollback: the windows outside the layout")
    _ = try await documents.command("sticky \(windows[1]) 0")
    var good = notice == failedNotice
    for window in windows {
      let was = before[window] ?? .zero, now = after[window] ?? .zero
      // The window that would not go is asked for its old place too, and refuses that as well:
      // its size is what it was, its place what it kept.
      let back = window == windows[1] ? abs(now.width - was.width) <= 2 && abs(now.height - was.height) <= 2 : near(now, was)
      if back { ok("\(label): \(letters[window]) is where it was, \(text(now))") }
      else { bad("\(label): \(letters[window]) is at \(text(now)), not back at \(text(was))"); good = false }
    }
    if notice == failedNotice { ok("\(label): the notice '\(notice!)'") }
    else { bad("\(label): the notice is '\(notice ?? "none")'") }
    steps.append(Step(
      scenario: scenario, action: "place '\(layoutName)' with \(letters[windows[1]]) keeping its place", before: named(before), requested: layoutName,
      expected: "all back", expectedPartner: nil, noticeExpected: true, actual: "all back", partner: nil, othersMoved: false, notice: notice,
      passes: good))
  }

  /// Every other window of the layout's application is gone: the place that is left is not
  /// filled by a guess. Return does nothing, going back moves nothing.
  static func presetMissing(_ scenario: String, windows: [Int] = [0, 1]) async throws {
    guard let flit, let config, let documents else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    for window in documents.scoped where window != windows[0] {
      let reply = try await documents.command("close \(window)")
      if reply != "closed" { bad("\(label): window \(letters[window]) was not closed: \(reply)") }
    }
    guard try await wait(4, { documents.open.count == 1 }) else {
      try fail("the other windows did not close: windows \(documents.open.keys.sorted()) are open")
    }
    try await openLayouts(row: presetsRow, page: presetsRow, on: windows[0], scenario: scenario, size: nil)
    let before = frames()
    let written = try await whatWasWritten()
    try await press(`return`, on: windows[0], "Return on the list")
    try await Task.sleep(for: .milliseconds(300))
    // Said for the record: the lines of the places as they stand, and what the panel says.
    // The lines of the places alone: a line under one names a window of another application.
    for row in rows("layout.slot.") {
      let place = row.id.dropFirst("layout.slot.".count)
      let under = place.allSatisfy(\.isNumber) ? rows("layout.place.\(place).").count : 0
      note("\(label): \(row.id) '\(row.label)', \(under) other windows offered")
    }
    let standing = onScreen().filter { scope.holds(process: $0.pid) && $0.layer == 0 }
    note("\(label): \(standing.count) windows of the applications of the run on screen: \(standing.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))×\(Int($0.frame.height)) #\($0.id)" })")
    var good = true
    if statusText?.contains("没有确定窗口") == true { ok("\(label): the panel says '\(statusText!)'") }
    else { bad("\(label): the panel says '\(statusText ?? "nothing")'"); good = false }
    // Return is let only where it cannot apply anything: the Apply button is disabled, and no
    // place is had for a window outside the run. A page ready to place the layout, or one that
    // has a place for a window of another, is not told Return: that is how the window of the
    // person at the machine came to be moved once. It is left by Escape, and said so.
    noteWindows()
    let shown = places, enabled = applyEnabled
    let outside = shown.compactMap(\.had).filter { !scope.holds(window: $0) }
    note("\(label): the Apply button is \(enabled ? "enabled" : "disabled"); \(Places.said(shown))")
    if !outside.isEmpty { bad("\(label): a place is had for a window the run did not start (\(outside.map(String.init).joined(separator: ", "))); Return is not pressed"); good = false }
    if ApplyGate.mayPressIdle(shown, applyEnabled: enabled, scope: scope) {
      try await press(`return`, on: windows[0], "Return with a place that has no window")
      try await Task.sleep(for: .milliseconds(400))
      if flit.layout != nil { ok("\(label): Return with a place unsettled keeps the page open") }
      else { bad("\(label): the page closed with a place unsettled"); good = false }
    } else {
      bad("\(label): the page could apply ('\(statusText ?? "nothing")', the Apply button \(enabled ? "enabled" : "disabled"), \(Places.said(shown))); Return was not pressed where it could move a window the run did not start")
      good = false
    }
    try await press(escape, on: windows[0], "Escape back to the list")
    try await Task.sleep(for: .milliseconds(300))
    if flit.layout != nil { ok("\(label): Escape went back to the list") } else { bad("\(label): Escape closed the page from its places"); good = false }
    try await press(escape, on: windows[0], "Escape out of the list")
    guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close after Escape") }
    let after = frames()
    if after == before { ok("\(label): nothing moved while a place had no window") }
    else { bad("\(label): a window moved: \(after.filter { $0.value != before[$0.key] }.map { "\(letters[$0.key]) to \(text($0.value))" })"); good = false }
    good = try await bystanders(apartFrom: [], since: written, "a place that has no window: every window") && good
    steps.append(Step(
      scenario: scenario, action: "open '\(layoutName)' with every other window closed", before: named(before), requested: nil,
      expected: "nothing moved", expectedPartner: nil, noticeExpected: false, actual: "nothing moved", partner: nil,
      othersMoved: after != before, notice: nil, passes: good && after == before))
  }

  /// A layout is removed from the list once asked, and is gone from what is saved.
  static func presetDelete(_ scenario: String, on window: Int = 0) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    try await openLayouts(row: presetsRow, page: presetsRow, on: window, scenario: scenario, size: nil)
    // The keys are on the first line of the list, where they start; a click on a line would
    // open the layout instead.
    guard let first = rows("layout.preset.").first(where: { $0.label.contains(layoutName) }) else { try fail("no '\(layoutName)' in the list") }
    if !axBool(first.element, kAXSelectedAttribute) { try fail("'\(layoutName)' is not the line the keys are on") }
    try await press(117, on: window, "⌫ on the list")
    try await Task.sleep(for: .milliseconds(300))
    var good = true
    if primarySays("删除") { ok("\(label): ⌫ asks whether to delete; the button says '删除'") }
    else { bad("\(label): after ⌫ the button does not say '删除'"); good = false }
    try await press(`return`, on: window, "Return to delete")
    try await Task.sleep(for: .milliseconds(500))
    let notice = flit.notice()
    if notice == deletedNotice { ok("\(label): the notice '\(notice!)'") }
    else { bad("\(label): the notice is '\(notice ?? "none")'"); good = false }
    if flit.layout != nil { ok("\(label): after deleting, the page stays on its list") }
    else { bad("\(label): after deleting, the page closed"); good = false }
    if statusText?.hasPrefix("还没有保存的布局") == true { ok("\(label): the list is empty: '\(statusText!.prefix(9))…'") }
    else { bad("\(label): the panel says '\(statusText ?? "nothing")'"); good = false }
    if (try? flit.savedLayouts().isEmpty) == true { ok("\(label): nothing is saved any more") }
    else { bad("\(label): something is still saved: \((try? flit.savedLayouts().map { $0["name"] ?? "" }) ?? [])"); good = false }
    try await press(escape, on: window, "Escape out of the list")
    guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close after Escape") }
    good = good && notice == deletedNotice
    steps.append(Step(
      scenario: scenario, action: "delete '\(layoutName)'", before: nil, requested: "⌫, Return", expected: "gone", expectedPartner: nil,
      noticeExpected: true, actual: "gone", partner: nil, othersMoved: false, notice: notice, passes: good))
  }

  /// A layout is removed from the settings of the session, and is gone from what is saved.
  static func presetSettings(_ scenario: String, on window: Int = 0) async throws {
    guard let flit, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    try flit.pressStatusItem("设置…")
    try await openSettings(section: "窗口管理")
    guard let button = setting("settings.preset.delete.\(layoutName)") else { try fail("no way to delete '\(layoutName)' in the settings") }
    let caption = [kAXTitleAttribute, kAXDescriptionAttribute].map { axString(button, $0) }.first { !$0.isEmpty } ?? ""
    AXUIElementPerformAction(button, kAXPressAction as CFString)
    try await Task.sleep(for: .milliseconds(600))
    var good = true
    if (try? flit.savedLayouts().isEmpty) == true, setting("settings.preset.delete.\(layoutName)") == nil {
      ok("\(label): '\(caption)' in the settings removed '\(layoutName)'")
    } else { bad("\(label): '\(layoutName)' is still saved or still listed"); good = false }
    try await flit.closeSettings()
    steps.append(Step(
      scenario: scenario, action: "delete '\(layoutName)' in the settings", before: nil, requested: "删除", expected: "gone",
      expectedPartner: nil, noticeExpected: false, actual: "gone", partner: nil, othersMoved: false, notice: nil, passes: good))
  }
}

// MARK: With the real applications

extension LayoutHarness {
  /// The document and a page of the browser, dragged as a person drags them: the document to
  /// the left edge, the page to the right edge and to the corner; Escape over the second page.
  static func realSnap(_ scenario: String) async throws {
    guard let config else { try fail("no config") }
    let label = "\(config.name)/\(scenario)"
    try await snapEdge(0, to: "left", expected: Zones.left, command: "left", title: "左半屏", scenario: scenario)
    try await snapEdge(1, to: "right", expected: Zones.right, command: "right", title: "右半屏", scenario: scenario)
    try await snapEdge(2, to: "top left", expected: Zones.upperLeft, command: "topLeft", title: "左上四分之一", scenario: scenario)
    try await snapEscape(scenario, on: 1)
    ok("\(label): the document and the pages were dragged, let go and brought back")
  }

  /// The document and a page of the browser, saved as a layout, placed, all brought back by
  /// one restore, still there after the session starts again, refused with the pages gone,
  /// and removed from the settings.
  static func realPresets(_ scenario: String) async throws {
    guard let config else { try fail("no config") }
    let label = "\(config.name)/\(scenario)"
    try await presetSave(scenario + "-save", windows: [0, 1])
    try await presetPlace(scenario + "-place", windows: [0, 1])
    try await presetRestore(scenario + "-restore", windows: [0, 1])
    try await presetRestart(scenario + "-restart", windows: [0, 1])
    try await presetMissing(scenario + "-missing", windows: [0, 1])
    try await presetSettings(scenario + "-settings")
    ok("\(label): the layout of the document and a page was saved, placed, restored, kept over a restart, refused and removed")
  }
}

// MARK: The button

/// A thread that lets the left button go if a drag of this harness holds it for long: whatever
/// stops the harness, the person at the machine is not left with a button that will not let go.
enum Watchdog {
  static func start() {
    let thread = Thread {
      while true {
        usleep(500_000)
        guard let since = LayoutHarness.heldSince else { continue }
        // Set after every event of the drag: it tells that the harness is still running.
        if Date.now.timeIntervalSince(lastOwnEvent) < 12 { continue }
        _ = since
        guard let event = CGEvent(source: nil) else { continue }
        let point = event.location
        guard CGEventSource.buttonState(.hidSystemState, button: .left),
          let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        else { continue }
        // Letting go, sent whatever the state of the sending.
        try? Halt.send(up, lettingGo: true)
        lastOwnEvent = .now
        LayoutHarness.heldSince = nil
        LayoutHarness.letGoByWatchdog = true
        print("FAIL the button was held for 12 seconds without an event; let go by the watchdog at (\(Int(point.x)),\(Int(point.y)))")
      }
    }
    thread.name = "button watchdog"
    thread.qualityOfService = QualityOfService.userInitiated
    thread.start()
  }
}

// MARK: Diagnostic

extension LayoutHarness {
  /// Opens the section of the settings and writes down what accessibility shows of it, with
  /// nothing of another application: to see where a control of the settings is.
  static func settingsDump(_ scenario: String) async throws {
    guard let flit else { try fail("no session") }
    try flit.pressStatusItem("设置…")
    try await openSettings(section: "窗口管理")
    var lines: [String] = []
    for window in flit.settings { dump(window, 0, &lines) }
    try lines.joined(separator: "\n").write(to: flit.out.appending(path: "settings-ax.txt"), atomically: true, encoding: .utf8)
    for line in lines where line.contains("settings.") || line.contains("AXCheckBox") || line.contains("AXSwitch") {
      print("AX \(line.trimmingCharacters(in: .whitespaces).prefix(170))")
    }
    try await flit.closeSettings()
  }
}
