import AppKit
import QuartzCore
import SwiftUI

/// Drives the launcher's own panel the way an input method edits its search field: the field
/// editor inserts the text, which notifies the delegate, searches, lays out and draws. Nothing
/// is sent to the system, to another process or to the pasteboard. The packaged app runs it
/// over the production panel, shown as the hotkey shows it; the tests run the same driver over
/// a panel that takes no focus. It names what it saw, in lines and in numbers; the tests and
/// scripts/check-selfcheck.sh say what must hold.
enum LauncherEditCheck {
  enum Mode: String, CaseIterable {
    /// Only opened, then closed.
    case only
    /// One English letter as soon as the panel is up.
    case first
    /// Six English letters, one every few milliseconds.
    case english
    /// The shortcode of a quicklink, three letters.
    case shortcode
    /// Letters an input method marks, then the Chinese it commits.
    case composition

    var text: String {
      switch self {
      case .only: ""
      case .first: "s"
      case .english: "sample"
      case .shortcode: "zzq"
      case .composition: "中文"
      }
    }
  }

  struct Plan {
    var loops = 3
    /// Milliseconds between the panel being up and the first edit.
    var delays = [0, 20, 50, 100, 300, 1000]
    var modes = Mode.allCases
    var icons = true
    /// The icons of two rows: one the rows before already asked for, one read for the first time.
    var iconPaths: [URL]?
    /// Milliseconds between two edits.
    var keystroke = 12
    /// Seconds a search or an icon may take.
    var limit: TimeInterval = 3
  }

  struct Sample {
    let loop: Int
    let delay: Int
    let mode: Mode
    /// Opening the panel, the first edit once it was up, and the last search landing and drawn.
    var toggle = 0.0, first = 0.0, finish = 0.0
    var edits = 0
    /// Searches that published rows, the opening one left out.
    var revisions = 0
    var rows = 0
    var echo = true
    var result = true
  }

  /// What the window server did with the panel, by AppKit's count: heartbeats while it was on
  /// screen of all while it was up; the openings it was seen on screen in and how long the
  /// slowest waited for that; and the openings that stayed up for a tenth of a second or more
  /// without ever being seen.
  struct Shown {
    var ticks = 0
    var up = 0
    var openings = 0
    var slowest = 0
    var unseen = 0
    private var waited = 0
    private var open = false
    private var wasUp = false

    /// One heartbeat: `visible`, the panel is up; `onScreen`, the window server shows it.
    mutating func beat(visible: Bool, onScreen: Bool) {
      if visible {
        up += 1
        waited += 1
        if onScreen {
          ticks += 1
          if !open { openings += 1 }
          slowest = max(slowest, waited)
          open = true
          waited = 0
        }
      } else if wasUp {
        if !open, waited >= 10 { unseen += 1 }
        open = false
        waited = 0
      }
      wasUp = visible
    }
  }

  struct Icons {
    /// Samples after the row had changed that still drew the icon of the row before.
    var stale = 0
    /// Whether the placeholder was seen before an icon read for the first time arrived.
    var placeholder = false
    /// Milliseconds from a row landing to its icon: read for the first time, and from the cache.
    var read = 0.0, cached = 0.0
    /// Whether each icon drawn is nearer the picture the workspace gives its own path.
    var match = false
    /// Whether one path answers the same image twice and another path another image.
    var reuse = false
  }

  @MainActor
  final class Outcome {
    var lines: [String] = []
    var samples: [Sample] = []
    var icons: Icons?
    var shown = Shown()
    /// Intervals between wake-ups of the main thread ten milliseconds apart.
    var beats: [Double] = []
    /// Where the main thread was held for a tenth of a second or more: since the check began,
    /// and for how long.
    var slow: [(at: Double, ms: Double)] = []
    var stopped: String?
    var failures: [String] = []
  }

  private static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

  private static func place(_ ms: Double) -> String { String(format: "%.3f", ms) }

  /// Two icons this far apart on average, a channel at a time, are not the same picture.
  private static let near = 12.0

  private static func apart(_ lhs: [Double]?, _ rhs: [Double]?) -> Double {
    guard let lhs, let rhs, lhs.count == rhs.count, !lhs.isEmpty else { return .infinity }
    return zip(lhs, rhs).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(lhs.count)
  }

  @MainActor
  static func run(
    _ launcher: Launcher, plan: Plan = Plan(), present: () async throws -> Void,
    check: @escaping () -> String?
  ) async -> Outcome {
    let outcome = Outcome()
    let state = launcher.state
    let apps = (0..<500).map { i in
      IndexedApp(
        id: "org.example.sample\(i)", name: "Sample \(i)", version: "1", url: Bundle.main.bundleURL,
        terms: ["sample", "zz", "中文"])
    }
    var link = Quicklink()
    link.name = "Demo"
    link.shortcode = "zzq"
    link.link = #"https://example.invalid/?q={argument name="term"}"#
    state.links.items = [link]
    state.catalog.apps = apps

    // The main thread, asked to wake every ten milliseconds: whatever holds it shows here.
    let began = clock()
    let beats = Task { @MainActor in
      var last = clock()
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(10))
        let time = clock()
        outcome.beats.append(time - last)
        if time - last >= 100 { outcome.slow.append((last - began, time - last)) }
        last = time
        outcome.shown.beat(
          visible: launcher.visible,
          onScreen: launcher.search.window?.occlusionState.contains(.visible) == true)
        if outcome.stopped == nil, let why = check() {
          outcome.stopped = why
          launcher.hide()
        }
      }
    }
    defer { beats.cancel() }

    typing: for loop in 0..<plan.loops {
      for delay in plan.delays {
        for mode in plan.modes {
          if let why = await open(
            launcher, loop: loop, delay: delay, mode: mode, apps: apps, link: link.id, plan: plan,
            present: present, outcome: outcome)
          {
            outcome.failures.append(why)
            break typing
          }
          if outcome.stopped != nil { break typing }
        }
      }
    }
    if plan.icons, outcome.stopped == nil, outcome.failures.isEmpty {
      await icons(launcher, plan: plan, present: present, outcome: outcome)
    }
    var edits = 0
    var echo = 0
    var result = 0
    for sample in outcome.samples {
      edits += sample.edits
      echo += sample.echo ? 0 : 1
      result += sample.result ? 0 : 1
    }
    let sorted = outcome.beats.sorted()
    let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    outcome.lines.append(
      "summary toggles=\(outcome.samples.count) edits=\(edits) echoErrors=\(echo) resultErrors=\(result)"
        + " beatP95=\(place(p95)) beatMax=\(place(sorted.last ?? 0))"
        + " beatOver100=\(outcome.beats.filter { $0 >= 100 }.count)"
        + " beatOver500=\(outcome.beats.filter { $0 >= 500 }.count)"
        + " iconStale=\(outcome.icons?.stale ?? 0) icons=\(outcome.icons == nil ? 0 : 1)"
        + " onScreen=\(outcome.shown.ticks)/\(outcome.shown.up)"
        + " openings=\(outcome.shown.openings) slowest=\(outcome.shown.slowest)"
        + " unseen=\(outcome.shown.unseen)"
        + " slow=" + outcome.slow.map { "\(place($0.at)):\(place($0.ms))" }.joined(separator: ","))
    return outcome
  }

  /// What the process shows, read once the panel is up. Whether its application is active is
  /// one thing; whether its panel is key and its search field owns the field editor another.
  @MainActor
  private static func focus(_ launcher: Launcher) -> String {
    let panel = launcher.search.window
    let editor = launcher.search.currentEditor() as? NSTextView
    return "focus visible=\(launcher.visible) key=\(panel?.isKeyWindow == true)"
      + " editorOwns=\(editor != nil && editor === panel?.firstResponder)"
      + " appActive=\(NSApp.isActive)"
      + " frontmostSelf=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid())"
      + " windows=\(NSApp.windows.filter(\.isVisible).count)"
  }

  /// Opens the panel once, edits it as the mode says and closes it. A failure when the echo or
  /// the result was not what the mode asks for.
  @MainActor
  private static func open(
    _ launcher: Launcher, loop: Int, delay: Int, mode: Mode, apps: [IndexedApp], link: String,
    plan: Plan, present: () async throws -> Void, outcome: Outcome
  ) async -> String? {
    let state = launcher.state
    let search = launcher.search
    let results = launcher.results
    var sample = Sample(loop: loop, delay: delay, mode: mode)
    let start = clock()
    do { try await present() } catch { return "the panel did not open: \(error)" }
    sample.toggle = clock() - start
    let up = clock()
    let base = results.scrollRevision
    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
    guard outcome.stopped == nil else { return nil }
    sample.first = clock() - up

    let text = mode.text
    let steps = mode == .composition ? ["zhong", text] : text.map(String.init)
    // Taken before the last edit: a search may land within it, or only after it.
    var landed = results.scrollRevision
    for (j, step) in steps.enumerated() {
      if j > 0 { try? await Task.sleep(for: .milliseconds(plan.keystroke)) }
      guard outcome.stopped == nil else { return nil }
      if j == steps.count - 1 { landed = results.scrollRevision }
      guard
        let editor = search.currentEditor() as? NSTextView, editor === search.window?.firstResponder,
        editor.window === search.window
      else {
        launcher.hide()
        outcome.stopped = "the field editor of the search field is not the first responder of the panel"
        return nil
      }
      let at = clock()
      let echo: Bool
      if mode == .composition, j == 0 {
        editor.setMarkedText(
          step, selectedRange: NSRange(location: step.utf16.count, length: 0),
          replacementRange: editor.selectedRange())
        echo = editor.hasMarkedText()
      } else {
        let caret = editor.selectedRange()
        // A letter goes at the end of the query; the Chinese replaces what was marked.
        guard mode == .composition || caret == NSRange(location: editor.string.utf16.count, length: 0)
        else {
          launcher.hide()
          outcome.stopped = "the insertion point of the search field is not at the end"
          return nil
        }
        editor.insertText(step, replacementRange: mode == .composition ? editor.markedRange() : caret)
        // Letters show as far as they were typed; the committed Chinese replaces the marked text.
        let shown = mode == .composition ? text : String(text.prefix(j + 1))
        echo = editor.string == shown && search.stringValue == shown && !editor.hasMarkedText()
      }
      let sent = clock()
      search.window?.displayIfNeeded()
      CATransaction.flush()
      let drawn = clock()
      sample.echo = sample.echo && echo
      outcome.lines.append(
        "key \(loop) \(delay) \(mode) \(j) \(place(at - up)) \(place(sent - at)) \(place(drawn - sent))"
        + " echo=\(echo)")
      // The second round publishes the index again after the first edit, as a scan ending does.
      if loop == 1, j == 0 {
        state.catalog.apps = apps
        state.catalog.changed?()
      }
    }
    sample.edits = steps.count

    // The search of the last edit has landed once it publishes its rows.
    let deadline = clock() + plan.limit * 1000
    while !steps.isEmpty, results.scrollRevision == landed, clock() < deadline, outcome.stopped == nil {
      try? await Task.sleep(for: .milliseconds(1))
    }
    guard outcome.stopped == nil else { return nil }
    search.window?.displayIfNeeded()
    CATransaction.flush()
    sample.finish = clock() - up
    sample.revisions = results.scrollRevision - base
    sample.rows = results.rows.count
    let editor = search.currentEditor() as? NSTextView
    let appRows = results.rows.filter { $0.id.hasPrefix("app:") }.count
    sample.result =
      switch mode {
      case .only: search.stringValue.isEmpty && !results.rows.isEmpty && results.mainSearch
      case .first, .english:
        search.stringValue == text && editor?.string == text && appRows >= apps.count
          && results.selection.index == 0
      case .shortcode:
        search.stringValue == text && results.rows.map(\.id) == ["link:" + link]
          && results.parameterShortcut?.query == text && results.mainSearch
      case .composition:
        editor?.string == text && editor?.hasMarkedText() == false && appRows >= apps.count
      }
    outcome.lines.append(
      "open \(loop) \(delay) \(mode) \(place(sample.toggle)) \(place(sample.first))"
        + " \(place(sample.finish)) \(sample.edits) \(sample.revisions) \(sample.rows)"
        + " echo=\(sample.echo) result=\(sample.result)")
    // Whether the window server shows the panel is only known once it has had time to.
    if outcome.samples.isEmpty { outcome.lines.append(focus(launcher)) }
    outcome.samples.append(sample)
    launcher.hide()
    try? await Task.sleep(for: .milliseconds(25))
    return sample.echo && sample.result
      ? nil : "\(mode) at \(delay) ms: echo \(sample.echo), result \(sample.result), rows \(sample.rows)"
  }

  /// Two rows that take the same first place in the list: the icon has to follow the row, never
  /// the place. The first row asks for an icon asked for before, the second for one never read.
  @MainActor
  private static func icons(
    _ launcher: Launcher, plan: Plan, present: () async throws -> Void, outcome: Outcome
  ) async {
    let state = launcher.state
    let search = launcher.search
    let results = launcher.results
    let paths = plan.iconPaths ?? [
      Bundle.main.bundleURL,
      Bundle.main.bundleURL.appending(path: "Missing-\(UUID().uuidString).app"),
    ]
    guard paths.count == 2 else { return }
    state.catalog.apps = [
      IndexedApp(
        id: "org.example.alpha", name: "Alpha Icon", version: "1", url: paths[0], terms: ["alpha icon"]),
      IndexedApp(
        id: "org.example.beta", name: "Beta Icon", version: "1", url: paths[1], terms: ["beta icon"]),
    ]
    var icons = Icons()
    outcome.icons = icons
    // Whatever ends the round, the panel is closed and what was seen so far is kept.
    defer {
      outcome.icons = icons
      launcher.hide()
    }
    func show(_ text: String) async -> Bool {
      guard outcome.stopped == nil, let editor = search.currentEditor() as? NSTextView else {
        return false
      }
      // Letters for the first query; the next replaces the one before, as a paste would.
      let landed = results.scrollRevision
      if editor.string.isEmpty {
        for (j, letter) in text.enumerated() {
          if j > 0 { try? await Task.sleep(for: .milliseconds(plan.keystroke)) }
          editor.insertText(String(letter), replacementRange: editor.selectedRange())
        }
      } else {
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      }
      let deadline = clock() + plan.limit * 1000
      while results.scrollRevision == landed, clock() < deadline, outcome.stopped == nil {
        try? await Task.sleep(for: .milliseconds(1))
      }
      search.window?.displayIfNeeded()
      CATransaction.flush()
      return outcome.stopped == nil && results.rows.first?.id == "app:org.example.\(text)"
    }
    /// Draws the panel and reads the icon of the first row.
    func drawn() -> [Double]? {
      search.window?.displayIfNeeded()
      CATransaction.flush()
      return column(launcher)
    }
    /// The icon of the first row once two samples in a row agree. `leaving` is a picture that
    /// has to be gone first; every sample still showing it is one too many.
    func settled(leaving: [Double]?, stale: inout Int) async -> [Double]? {
      var last: [Double]?
      let deadline = clock() + plan.limit * 1000
      while clock() < deadline, outcome.stopped == nil {
        try? await Task.sleep(for: .milliseconds(8))
        guard let current = drawn() else { continue }
        if let leaving, apart(current, leaving) < near {
          stale += 1
          continue
        }
        if let last, apart(current, last) < 1 { return current }
        last = current
      }
      return last
    }

    do { try await present() } catch { return }
    // The first row, its icon asked for before.
    guard await show("alpha"), let alpha = await settled(leaving: nil, stale: &icons.stale) else {
      return
    }
    // Another row in the same place, an icon never read: a placeholder, then that icon.
    guard await show("beta"), let first = drawn() else { return }
    if apart(first, alpha) < near { icons.stale += 1 }
    let landed = clock()
    let beta = await settled(leaving: alpha, stale: &icons.stale)
    icons.read = clock() - landed
    icons.placeholder = apart(first, beta) >= near
    guard let beta else { return }
    // The first row again: its icon from the cache.
    guard await show("alpha") else { return }
    let back = clock()
    let again = drawn()
    if apart(again, alpha) < near {
      icons.cached = 0
    } else {
      icons.cached = -1
      let deadline = back + plan.limit * 1000
      while clock() < deadline, outcome.stopped == nil {
        try? await Task.sleep(for: .milliseconds(2))
        if let current = drawn(), apart(current, alpha) < near {
          icons.cached = clock() - back
          break
        }
      }
    }
    // What the launcher asks for: one path, the same image; another path, another image.
    let read = await LauncherIcons.shared.image(for: paths[0].path)
    let repeated = await LauncherIcons.shared.image(for: paths[0].path)
    let other = await LauncherIcons.shared.image(for: paths[1].path)
    icons.reuse = read != nil && read === repeated && other != nil && other !== read
    // What was drawn is nearer the picture of its own path than that of the other row.
    let own = apart(beta, reference(paths[1].path, like: beta))
    let rival = apart(beta, reference(paths[0].path, like: beta))
    icons.match = own < rival
      && apart(alpha, reference(paths[0].path, like: alpha))
        < apart(alpha, reference(paths[1].path, like: alpha))
    outcome.lines.append(
      "icon stale=\(icons.stale) placeholder=\(icons.placeholder) read=\(place(icons.read))"
        + " cached=\(place(icons.cached)) reuse=\(icons.reuse) match=\(icons.match)"
        + " own=\(place(own)) other=\(place(rival))")
  }

  /// The colours down the middle of the icon of the first row, as the panel draws them. The
  /// list begins with its inset and the title of the group; the icon sits in the middle of its row.
  @MainActor
  private static func column(_ launcher: Launcher) -> [Double]? {
    guard launcher.visible, let panel = launcher.search.window,
      let list = panel.contentView?.subviews.first(where: { $0 is NSHostingView<ResultsView> }),
      list.bounds.width > 60, let rep = list.bitmapImageRepForCachingDisplay(in: list.bounds),
      rep.bitsPerSample == 8, let data = rep.bitmapData
    else { return nil }
    list.cacheDisplay(in: list.bounds, to: rep)
    let scale = Double(rep.pixelsWide) / list.bounds.width
    let pixelWidth = rep.bitsPerPixel / 8
    // Pixels are stored from the top; the format tells where a pixel's channels begin.
    let first: Int = rep.bitmapFormat.contains(NSBitmapImageRep.Format.alphaFirst) ? 1 : 0
    let column = Int(((PanelMetrics.inset + 12 + 17) * scale).rounded())
    let top = PanelMetrics.inset + PanelMetrics.section + 3
    let begin = Int((top * scale).rounded())
    let end = Int(((top + 34) * scale).rounded())
    guard pixelWidth >= 3, column < rep.pixelsWide, begin < end, end <= rep.pixelsHigh else {
      return nil
    }
    var colours: [Double] = []
    for y in begin..<end {
      let pixel = data + y * rep.bytesPerRow + column * pixelWidth + first
      colours += [Double(pixel[0]), Double(pixel[1]), Double(pixel[2])]
    }
    return colours
  }

  /// The middle column of the icon the workspace gives a path, drawn the size of the column
  /// `like`.
  private static func reference(_ path: String, like: [Double]) -> [Double]? {
    let side = like.count / 3
    var frame = CGRect(x: 0, y: 0, width: 68, height: 68)
    guard
      let image = NSWorkspace.shared.icon(forFile: path).cgImage(
        forProposedRect: &frame, context: nil, hints: nil),
      let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let data = context.data
    else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    return (0..<side).flatMap { y in
      let pixel = data.assumingMemoryBound(to: UInt8.self) + y * context.bytesPerRow + (side / 2) * 4
      return [Double(pixel[0]), Double(pixel[1]), Double(pixel[2])]
    }
  }
}
