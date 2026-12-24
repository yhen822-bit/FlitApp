import AppKit
import ApplicationServices

// The scenarios that hold the product to what it may move, over stand-ins of the applications
// of the incident: two processes of one application of the fixture, as the pages a run starts
// and the window the person at the machine has open are of one, and windows of one process.
// What is counted is what was set on the frame of each window, as the fixture sees it, and not
// where the window ends: a window moved and put back was written to twice.
//
// The window that stands for the person's belongs to a process the session is not told of. The
// harness does not address it either: its number is read to see that no line of a page names
// it, and its count is read through the channel of commands of the fixture.

extension LayoutHarness {
  /// The windows of the processes the session was not told of.
  static var strangers: [Int] { (documents as? Flock)?.strangers ?? [] }

  private static func lettered(_ windows: [Int]) -> String { windows.map { letters[$0] }.joined(separator: ", ") }

  /// What the fixture has counted on every window still open that counts; the windows of a
  /// real application do not, and are left out.
  static func whatWasWritten() async throws -> [Int: Writes] {
    guard let documents else { try fail("no document windows") }
    var result: [Int: Writes] = [:]
    for index in Set(documents.scoped).union(strangers).sorted() where documents.open[index] != nil {
      if let writes = try await documents.writes(index) { result[index] = writes }
    }
    return result
  }

  /// Whether a reading tells of anything: where no window counts, nothing is held of what was
  /// set on them.
  private static func counted(_ before: [Int: Writes], _ what: String) -> Bool {
    if before.isEmpty {
      note("\(config!.name): \(what): no window here counts what is set on it; nothing is held of that")
      return false
    }
    return true
  }

  /// What was set on each window since a reading, said for the record.
  private static func setSince(_ before: [Int: Writes]) async throws -> String {
    let now = try await whatWasWritten()
    return now.keys.sorted().map { index -> String in
      let since = now[index]!.since(before[index] ?? .none)
      return "\(letters[index]) written +\(since.outside) (dragged +\(since.dragged), by the harness +\(since.own))"
    }.joined(separator: "; ")
  }

  /// Holds that nothing was set from outside on windows since a reading: neither by Flit, nor
  /// by the pointer, which only the harness moves.
  @discardableResult
  static func untouched(_ windows: [Int], since before: [Int: Writes], _ what: String) async throws -> Bool {
    guard counted(before, what) else { return true }
    let now = try await whatWasWritten()
    let touched = windows.filter { (now[$0] ?? .none).outside > (before[$0] ?? .none).outside }
    if touched.isEmpty {
      ok("\(config!.name): \(what): nothing was set from outside on \(lettered(windows)); since the reading \(try await setSince(before))")
      return true
    }
    bad("\(config!.name): \(what): something was set from outside on \(lettered(touched)); since the reading \(try await setSince(before))")
    return false
  }

  /// Holds that a window was set from outside at least so many times since a reading: the
  /// count is of what the fixture really saw, and a zero beside it is of the same reading.
  @discardableResult
  static func written(_ window: Int, since before: [Int: Writes], atLeast least: Int, _ what: String) async throws -> Int {
    guard counted(before, what) else { return 0 }
    let now = try await whatWasWritten()
    let count = (now[window] ?? .none).outside - (before[window] ?? .none).outside
    if count >= least {
      ok("\(config!.name): \(what): \(letters[window]) was set from outside \(count) time\(count == 1 ? "" : "s")")
    } else {
      bad("\(config!.name): \(what): \(letters[window]) was set from outside \(count) times, \(least) at least; since the reading \(try await setSince(before))")
    }
    return count
  }

  /// The windows still open that are no longer where they were at a reading; a window closed
  /// since is not among them.
  static func moved(since before: [Int: CGRect]) -> [String] { movedWindows(since: before).map(\.said) }

  /// The same, each with the number of its window.
  static func movedWindows(since before: [Int: CGRect]) -> [(window: Int, said: String)] {
    frames().filter { entry in before[entry.key].map { $0 != entry.value } ?? false }
      .map { (window: $0.key, said: "\(letters[$0.key]) to \(text($0.value))") }.sorted { $0.window < $1.window }
  }

  /// Holds that the windows of the run outside a step's own were not written from outside
  /// while the step ran, as the fixture counted it. Where the windows do not count, as those
  /// of real applications, nothing is read and nothing is held.
  @discardableResult
  static func bystanders(apartFrom own: [Int?], since before: [Int: Writes], _ what: String) async throws -> Bool {
    guard let documents else { return false }
    let own = own.compactMap { $0 }
    let windows = documents.scoped.filter { !own.contains($0) && documents.open[$0] != nil }
    guard !windows.isEmpty, try await documents.writes(windows[0]) != nil else { return true }
    return try await untouched(windows, since: before, what)
  }

  /// Brings a window back that was closed, for the scenarios that need it. The window server
  /// may know it under another number from here on; nothing of the product is had for it.
  static func reopen(_ window: Int) async throws {
    guard let documents else { return }
    guard documents.open[window] == nil else { return }
    let was = documents.windowNumber(window)
    let reply = try await documents.command("show \(window)")
    guard reply == "shown", try await wait(5, { documents.open[window] != nil }) else {
      try fail("window \(letters[window]) did not come back: \(reply)")
    }
    try await Task.sleep(for: .milliseconds(300))
    let now = documents.windowNumber(window)
    note("\(config!.name): \(letters[window]) is back on the screen as number \(now.map(String.init) ?? "none")\(was.map { ", where it was \($0)" } ?? "")")
  }

  /// Puts windows side by side in as many strips of the usable area, and says where each stands.
  static func strips(_ windows: [Int]) async throws -> [CGRect] {
    let usable = Zones.usable
    let width = (usable.width / CGFloat(windows.count)).rounded(.down)
    var result: [CGRect] = []
    for (index, window) in windows.enumerated() {
      let x = usable.minX + CGFloat(index) * width
      let frame = CGRect(x: x, y: usable.minY, width: index == windows.count - 1 ? usable.maxX - x : width, height: usable.height)
      try await documents?.place(window, frame)
      result.append(frame)
    }
    return result
  }

  /// Places a layout that was settled and confirmed, and holds where each window ended.
  private static func placed(_ windows: [Int], scenario: String, since counted: [Int: Writes]) async throws -> Bool {
    guard let flit else { try fail("no session") }
    let label = "\(config!.name)/\(scenario)"
    try await press(`return`, on: windows[0], "Return to place the layout")
    guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close after Return") }
    try await Task.sleep(for: .milliseconds(300))
    let wanted = try await places()
    let after = frames()
    var good = true
    for (index, window) in windows.enumerated() {
      if near(after[window] ?? .zero, wanted[index]) { ok("\(label): \(letters[window]) is where the layout has it, \(text(after[window]!))") }
      else { bad("\(label): \(letters[window]) is at \(text(after[window] ?? .zero)), the layout has it at \(text(wanted[index]))"); good = false }
      _ = try await written(window, since: counted, atLeast: 1, "placing the layout")
    }
    return good
  }

  // MARK: The stand-ins

  static func standIn(_ scenario: String) async throws {
    guard let flit, let documents, let config else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    // A is of one application; B and C are two windows of one process of another; D is of
    // that application in a process the session was not told of.
    guard documents.count == 4, strangers == [3] else {
      try fail("this configuration needs four windows over three processes, the last not named; it has \(documents.count), strangers \(strangers)")
    }
    let beside = strangers + [2]
    switch scenario {
    case "stand-save":
      let counted = try await whatWasWritten()
      try await presetSave(scenario, windows: [0, 1])
      try await untouched(beside, since: counted, "saving the layout")
    case "stand-place":
      let counted = try await whatWasWritten()
      try await presetPlace(scenario, windows: [0, 1])
      try await written(0, since: counted, atLeast: 1, "placing the layout")
      try await written(1, since: counted, atLeast: 1, "placing the layout")
      try await untouched(beside, since: counted, "placing the layout")
    case "stand-restore":
      let counted = try await whatWasWritten()
      try await presetRestore(scenario, windows: [0, 1])
      try await written(0, since: counted, atLeast: 1, "the restore of the layout")
      try await written(1, since: counted, atLeast: 1, "the restore of the layout")
      try await untouched(beside, since: counted, "the restore of the layout")
    case "stand-gone":
      // Both places are had, and B is closed before Return: the page still names B for its
      // place or opens it. Placing is let at the first, as B is a window of the run: the
      // product has to find that B is gone before anything moves.
      try await scattered([0, 1])
      try await openLayouts(row: presetsRow, page: presetsRow, on: 0, scenario: scenario, size: nil)
      let before = frames()
      _ = try await settle([0, 1], on: 0, scenario: scenario)
      let counted = try await whatWasWritten()
      let meant = try numbers([0, 1])
      let reply = try await documents.command("close 1")
      guard reply == "closed" else { try fail("B was not closed: \(reply)") }
      try await Task.sleep(for: .milliseconds(400))
      let shown = places
      note("\(label): B closed after its place was had for it; the places are \(Places.said(shown))")
      if ApplyGate.mayApply(shown, expecting: meant, scope: scope) {
        try await press(`return`, on: 0, "Return to place the layout, B gone since")
        guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close after Return") }
        try await Task.sleep(for: .milliseconds(300))
        let notice = flit.notice()
        if notice == "有窗口已经移动、变化或关闭，没有做任何调整" { ok("\(label): the notice '\(notice!)'") }
        else { bad("\(label): the notice is '\(notice ?? "none")', expected '有窗口已经移动、变化或关闭，没有做任何调整'") }
        let moved = moved(since: before)
        if moved.isEmpty { ok("\(label): nothing moved though the places were settled and Return was pressed") }
        else { bad("\(label): \(moved) moved") }
      } else if ApplyGate.mayPressIdle(shown, applyEnabled: applyEnabled, scope: scope) {
        try await press(`return`, on: 0, "Return with the place of B open")
        try await Task.sleep(for: .milliseconds(400))
        if flit.layout != nil, moved(since: before).isEmpty { ok("\(label): the place of B opened by itself; Return kept the page open and nothing moved") }
        else { bad("\(label): with the place of B open, Return \(flit.layout == nil ? "closed the page" : "kept the page open") and \(moved(since: before).isEmpty ? "nothing" : "something") moved") }
      } else {
        try fail("stopped: after B was closed the places are \(Places.said(shown)), the page says '\(statusText ?? "nothing")', its button \(applyEnabled ? "enabled" : "disabled"); Return is not pressed")
      }
      try await untouched([0] + beside, since: counted, "a window gone at the confirm")
      try await reopen(1)
    case "stand-rollback":
      let counted = try await whatWasWritten()
      try await presetRollback(scenario, windows: [0, 1])
      try await written(0, since: counted, atLeast: 2, "the rollback: A went and was put back")
      let asked = (try await whatWasWritten())[1]?.since(counted[1] ?? .none).outside ?? 0
      note("\(label): B, which kept its place, was set from outside \(asked) times: \(try await setSince(counted))")
      try await untouched(beside, since: counted, "the rollback")
    case "stand-same-process":
      // B goes; C, of the same process and application, is left, and is offered for the place
      // of B without being had for it. D, of that application in a process not named, is not
      // offered at all. A run that meant B for the place and finds C there is stopped; the
      // user who does name C has the layout placed on A and C.
      let meantBefore = try numbers([0, 1, 2, 3])
      let reply = try await documents.command("close 1")
      guard reply == "closed", try await wait(4, { self.documents?.open.count == 3 }) else {
        try fail("B was not closed: \(reply); open \(documents.open.keys.sorted())")
      }
      try await openLayouts(row: presetsRow, page: presetsRow, on: 0, scenario: scenario, size: nil)
      let before = frames()
      try await press(`return`, on: 0, "Return on the list")
      try await Task.sleep(for: .milliseconds(400))
      let shown = places
      if shown == [Place(place: 1, had: meantBefore[0]), Place(place: 2, had: nil)] {
        ok("\(label): place 2 is open though C, of the same process as B, is on the screen; A is had for place 1")
      } else { bad("\(label): the places are \(Places.said(shown)), expected place 1 had for A and place 2 open") }
      if inPanel("layout.place.2.\(meantBefore[2])") != nil { ok("\(label): C is offered to be named for place 2") }
      else { bad("\(label): C is not offered for place 2: \(rows("layout.").map(\.id).joined(separator: " "))") }
      let lines = rows("layout.").map(\.id)
      if lines.contains(where: { $0.hasSuffix(".\(meantBefore[3])") }) {
        bad("\(label): a line of the page names D, whose process the session was not told of")
      } else { ok("\(label): no line of the page names D") }
      if statusText?.contains("没有确定窗口") == true { ok("\(label): the panel says '\(statusText!)'") }
      else { bad("\(label): the panel says '\(statusText ?? "nothing")', expected one place to be told it has no window") }
      let counted = try await whatWasWritten()
      try await choose("layout.place.2.\(meantBefore[2])", on: 0, "naming C for place 2", paging: "layout.preset")
      let chosen = places
      if !ApplyGate.mayApply(chosen, expecting: [meantBefore[0], meantBefore[1]], scope: scope) {
        ok("\(label): with C named for place 2 a run that meant B there is stopped: \(Places.said(chosen))")
      } else { bad("\(label): with C named for place 2 a run that meant B there would be let press Return: \(Places.said(chosen))") }
      noteWindows()
      try await gate([0, 2], scenario: scenario)
      _ = try await placed([0, 2], scenario: scenario, since: counted)
      try await untouched(strangers, since: counted, "placing the layout on A and C")
      let outside = movedWindows(since: before).filter { ![0, 2].contains($0.window) }.map(\.said)
      if outside.isEmpty { ok("\(label): nothing outside the layout moved") }
      else { bad("\(label): \(outside) moved, outside the layout") }
      steps.append(Step(
        scenario: scenario, action: "place '\(layoutName)' with C named for the place of B", before: named(before),
        requested: layoutName, expected: "A and C where the layout has them", expectedPartner: nil, noticeExpected: false,
        actual: "placed", partner: nil, othersMoved: !outside.isEmpty, notice: nil, passes: outside.isEmpty))
    case "stand-only-stranger":
      // C goes too: of its application D alone is left on the screen, and the session was not
      // told of the process of D. The place is open, offers nothing, and Return moves no window.
      let reply = try await documents.command("close 2")
      guard reply == "closed", try await wait(4, { self.documents?.open.count == 2 }) else {
        try fail("C was not closed: \(reply); open \(documents.open.keys.sorted())")
      }
      let stranger = try numbers([3])
      try await openLayouts(row: presetsRow, page: presetsRow, on: 0, scenario: scenario, size: nil)
      let before = frames()
      try await press(`return`, on: 0, "Return on the list")
      try await Task.sleep(for: .milliseconds(400))
      let counted = try await whatWasWritten()
      let shown = places
      let lines = rows("layout.").map(\.id)
      let a = try numbers([0])[0]
      var good = true
      if shown == [Place(place: 1, had: a), Place(place: 2, had: nil)] {
        ok("\(label): place 2 is open: D, the only window of that application on the screen, is not had for it")
      } else { bad("\(label): the places are \(Places.said(shown)); D is the only window of its application left"); good = false }
      if lines.contains(where: { $0.hasSuffix(".\(stranger[0])") }) {
        bad("\(label): a line of the page names D, whose process the session was not told of: \(lines.joined(separator: " "))")
        good = false
      } else { ok("\(label): no line of the page names D") }
      if rows("layout.place.2.").isEmpty { ok("\(label): place 2 offers no window to be named") }
      else { bad("\(label): place 2 offers \(rows("layout.place.2.").count) windows"); good = false }
      if statusText?.contains("没有确定窗口") == true { ok("\(label): the panel says '\(statusText!)'") }
      else { bad("\(label): the panel says '\(statusText ?? "nothing")'"); good = false }
      noteWindows()
      let enabled = applyEnabled
      if ApplyGate.mayPressIdle(shown, applyEnabled: enabled, scope: scope) {
        try await press(`return`, on: 0, "Return with a place that has no window")
        try await Task.sleep(for: .milliseconds(400))
        if flit.layout != nil { ok("\(label): Return with the place open keeps the page open") }
        else { bad("\(label): the page closed with the place open"); good = false }
      } else {
        bad("\(label): the page could apply ('\(statusText ?? "nothing")', the button \(enabled ? "enabled" : "disabled"), \(Places.said(shown))); Return was not pressed")
        good = false
      }
      try await press(escape, on: 0, "Escape back to the list")
      try await Task.sleep(for: .milliseconds(300))
      if flit.layout != nil { ok("\(label): Escape went back to the list") } else { bad("\(label): Escape closed the page from its places"); good = false }
      try await press(escape, on: 0, "Escape out of the list")
      guard try await wait(5, { flit.layout == nil }) else { try fail("the page did not close after Escape") }
      let moved = moved(since: before)
      if moved.isEmpty { ok("\(label): nothing moved while the only window of the place's application was one the session was not told of") }
      else { bad("\(label): \(moved) moved"); good = false }
      good = try await untouched([0] + strangers, since: counted, "a place whose only candidate is a stranger's") && good
      steps.append(Step(
        scenario: scenario, action: "open '\(layoutName)' with D, not of the run's processes, the only window of its application",
        before: named(before), requested: nil, expected: "nothing moved", expectedPartner: nil, noticeExpected: false,
        actual: "nothing moved", partner: nil, othersMoved: !moved.isEmpty, notice: nil, passes: good))
    case "stand-restart":
      guard let layout, let app else { try fail("no session") }
      // B and C are back for the session that starts again to be asked for them.
      try await reopen(1)
      try await reopen(2)
      try await documents.front(0)
      flit.quit(keepingSuite: true)
      for _ in 0..<100 where flit.process.isRunning { usleep(100_000) }
      guard !flit.process.isRunning else { try fail("the session did not quit") }
      layout.forget()
      let again = try Flit(
        app: app, out: flit.out, seed: config.seed.merging(hotkeySeed) { ours, _ in ours }, appearance: config.appearance,
        extra: ["FLIT_INSPECTION_SNAP_PIDS": scope.named], trace: flit.trace, identifier: flit.identifier)
      self.flit = again
      sessions.append(again)
      guard try await wait(25, { !again.settings.isEmpty }) else { try fail("no settings window after the restart") }
      try await Task.sleep(for: .milliseconds(600))
      try await again.closeSettings()
      let kept = try again.savedLayouts()
      if kept.contains(where: { $0["name"] as? String == layoutName }) { ok("\(label): the layout '\(layoutName)' is still saved after the restart") }
      else { bad("\(label): the layout '\(layoutName)' is not saved after the restart: \(kept.map { $0["name"] ?? "" })") }
      try await scattered([0, 1])
      try await openLayouts(row: presetsRow, page: presetsRow, on: 0, scenario: scenario, size: nil)
      let before = frames()
      try await press(`return`, on: 0, "Return on the list")
      try await Task.sleep(for: .milliseconds(400))
      let counted = try await whatWasWritten()
      let shown = places
      var good = true
      if shown.count == 2, shown.allSatisfy({ $0.had == nil }) {
        ok("\(label): after the restart both places are open, the windows that had them on the screen still: \(Places.said(shown))")
      } else { bad("\(label): after the restart the places are \(Places.said(shown)); both were to be open"); good = false }
      noteWindows()
      if ApplyGate.mayPressIdle(shown, applyEnabled: applyEnabled, scope: scope) {
        try await press(`return`, on: 0, "Return with both places open")
        try await Task.sleep(for: .milliseconds(400))
        if self.flit?.layout != nil { ok("\(label): Return with both places open keeps the page open") }
        else { bad("\(label): the page closed with both places open"); good = false }
      } else {
        bad("\(label): the page could apply with both places said open ('\(statusText ?? "nothing")', \(Places.said(shown))); Return was not pressed")
        good = false
      }
      let moved = moved(since: before)
      if !moved.isEmpty { bad("\(label): \(moved) moved"); good = false }
      good = try await untouched(Array(0..<documents.count), since: counted, "the page after the restart") && good
      try await press(escape, on: 0, "Escape back to the list")
      try await Task.sleep(for: .milliseconds(300))
      // Each place offers its window to be named again, on the page of the places: nothing is
      // had from before the restart.
      try await press(`return`, on: 0, "Return on the list")
      try await Task.sleep(for: .milliseconds(400))
      let meant = try numbers([0, 1])
      let offered = [0, 1].filter { inPanel("layout.place.\($0 + 1).\(meant[$0])") == nil }
      if offered.isEmpty, places.allSatisfy({ $0.had == nil }) {
        ok("\(label): after the restart both places offer their windows to be named again, and neither is had")
      } else { bad("\(label): after the restart place\(offered.map { String($0 + 1) }.joined(separator: " and place")) do not offer their windows, or a place is had: \(Places.said(places)); lines \(rows("layout.").map(\.id).joined(separator: " "))") }
      try await press(escape, on: 0, "Escape back to the list")
      try await Task.sleep(for: .milliseconds(300))
      _ = try await settle([0, 1], on: 0, scenario: scenario)
      let placing = try await whatWasWritten()
      good = try await placed([0, 1], scenario: scenario, since: placing) && good
      good = try await untouched(beside, since: placing, "placing the layout after the restart") && good
    case "stand-delete":
      let counted = try await whatWasWritten()
      try await presetDelete(scenario, on: 0)
      try await untouched(Array(0..<documents.count), since: counted, "deleting the layout from the page")
    case "stand-snap":
      // B, of the process the session was told of, dragged to an edge: it goes there by Flit's
      // command and comes back by a restore. D, of the same application in a process not told
      // of, is never written to, no more than A and C.
      let counted = try await whatWasWritten()
      try await snapEdge(1, to: "left", expected: Zones.left, command: "left", title: "左半屏", scenario: scenario)
      try await written(1, since: counted, atLeast: 2, "a snap and its restore")
      try await untouched([0, 2] + strangers, since: counted, "a snap of B")
      let again = try await whatWasWritten()
      try await snapEdge(0, to: "right", expected: Zones.right, command: "right", title: "右半屏", scenario: scenario)
      try await written(0, since: again, atLeast: 2, "a snap and its restore")
      try await untouched([1, 2] + strangers, since: again, "a snap of A")
    default: try fail("no stand-in scenario \(scenario)")
    }
  }

  // MARK: A layout of three windows

  static func presetSaveThree(_ scenario: String) async throws {
    for window in [0, 1, 2] { try await reopen(window) }
    let standing = try await strips([0, 1, 2])
    try await presetSave(scenario, windows: [0, 1, 2], standing: standing)
  }

  static func presetPlaceThree(_ scenario: String) async throws {
    for window in [0, 1, 2] { try await reopen(window) }
    try await presetPlace(scenario, windows: [0, 1, 2])
  }

  static func presetRestoreThree(_ scenario: String) async throws {
    for window in [0, 1, 2] { try await reopen(window) }
    try await presetRestore(scenario, windows: [0, 1, 2])
  }

  // MARK: A session told of no process

  /// A session that was told of no process: asked for anything, it says so, opens no page and
  /// sets nothing on any window, those of the run included.
  static func namedNobody(_ scenario: String) async throws {
    guard let flit, let config, let documents else { try fail("no session") }
    let label = "\(config.name)/\(scenario)"
    guard scope.named.isEmpty else { try fail("this configuration is for a session told of no process, and it was told of \(scope.named)") }
    /// Return on a row of the launcher over a window of the run: the launcher closes, the
    /// session says it has no window to act on, and nothing is set on any window.
    func refuses(_ row: String, over window: Int) async throws {
      try await documents.front(window)
      let before = frames()
      let counted = try await whatWasWritten()
      try await selectLauncherRow(row, on: window)
      try quiet("Return on '\(row)'", key: window)
      guard flit.focused, flit.selectedRow()?.title == row else { try fail("the selection left '\(row)'") }
      try await key(`return`, "Return on '\(row)'")
      guard try await wait(5, { flit.panel == nil }) else { try fail("the launcher did not close after '\(row)'") }
      try await Task.sleep(for: .milliseconds(600))
      let notice = flit.notice()
      var good = true
      if notice == "没有可操作的窗口" { ok("\(label): '\(row)' on \(letters[window]): the session says '\(notice!)'") }
      else { bad("\(label): '\(row)' on \(letters[window]): the session says '\(notice ?? "nothing")', expected '没有可操作的窗口'"); good = false }
      if flit.layout != nil { bad("\(label): '\(row)' opened a page, though the session was told of no process"); good = false }
      else { ok("\(label): '\(row)' opened no page") }
      let moved = frames().filter { $0.value != before[$0.key] }
      if moved.isEmpty { ok("\(label): nothing moved") }
      else { bad("\(label): \(moved.map { "\(letters[$0.key]) to \(text($0.value))" }) moved"); good = false }
      good = try await untouched(Array(0..<documents.count), since: counted, "'\(row)'") && good
      steps.append(Step(
        scenario: scenario, action: "'\(row)' on \(letters[window]), the session told of no process", before: named(before),
        requested: row, expected: "nothing moved", expectedPartner: nil, noticeExpected: true, actual: "nothing moved",
        partner: nil, othersMoved: !moved.isEmpty, notice: notice, passes: good))
    }
    switch scenario {
    case "empty-command": try await refuses(titles[.left]!, over: 0)
    case "empty-restore": try await refuses(titles[.restore]!, over: 0)
    case "empty-panel": try await refuses(layoutTitle, over: 0)
    case "empty-presets":
      try await refuses(presetsRow, over: 0)
      try await refuses(saveRow, over: 0)
    case "empty-snap":
      // A dragged to the left edge with the setting on: nothing is shown, and it stays where
      // the drag leaves it. What is set on its frame is set while the button is held.
      let counted = try await whatWasWritten()
      let before = frames()[0]
      let seen = try await dragged(0, to: Zones.point("left"), scenario: scenario)
      try await followed(
        seen, on: 0, label: label, what: "dragged to the left edge, the session told of no process", scenario: scenario,
        action: "drag A to the left edge, the session told of no process")
      if said(seen.trace).contains(where: { $0.hasPrefix("given up: nothing that may be snapped is under the pointer") }) {
        ok("\(label): the trace tells that the window under the pointer may not be snapped")
      } else { bad("\(label): the trace does not tell that the window may not be snapped: \(said(seen.trace))") }
      try await untouched(Array(0..<documents.count), since: counted, "a drag to the edge")
      if let before { try await documents.place(0, before) }
    default: try fail("no scenario of a session told of no process: \(scenario)")
    }
  }
}
