import AppKit
import SwiftUI
import Testing

@testable import Flit

private func groupedRows(_ sizes: Int...) -> [ResultRow] {
  sizes.enumerated().flatMap { group, count in
    (0..<count).map { i in
      ResultRow(
        id: "\(group)-\(i)", title: "Item \(i)", subtitle: "", symbol: "app",
        group: "Group \(group)")
    }
  }
}

@Test func launcherPreferencePersistenceAndReset() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(true, forKey: "compact")
  defaults.set(2, forKey: "screen")
  let standard = LauncherPreferences(horizontal: 0, vertical: 7, rows: 10)
  #expect(LauncherPreferences.read(from: defaults) == standard)
  let custom = LauncherPreferences(horizontal: -17, vertical: 13, rows: 18)
  custom.save(to: defaults)
  let reopened = try #require(UserDefaults(suiteName: suite))
  #expect(LauncherPreferences.read(from: reopened) == custom)
  standard.save(to: reopened)
  #expect(defaults.object(forKey: LauncherPreferences.key) == nil)
  #expect(LauncherPreferences.read(from: defaults) == standard)
  #expect(defaults.bool(forKey: "compact") && defaults.integer(forKey: "screen") == 2)
}

@Test func launcherInvalidValuesPreserveValidFields() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let key = LauncherPreferences.key
  defaults.set("invalid", forKey: key)
  #expect(LauncherPreferences.read(from: defaults) == LauncherPreferences())
  for rowCount in [0, -1, 21, Int.max] {
    defaults.set(["horizontal": 51, "vertical": -17, "rows": rowCount], forKey: key)
    #expect(LauncherPreferences.read(from: defaults) == LauncherPreferences(vertical: -17))
    #expect(defaults.dictionary(forKey: key)?["rows"] as? Int == rowCount)
  }
  defaults.set(["horizontal": true, "vertical": 0.5, "rows": "4"] as [String: Any], forKey: key)
  #expect(LauncherPreferences.read(from: defaults) == LauncherPreferences())
}

@Test @MainActor func launcherRelativeOffsetsAndEdges() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let results = Results()
  results.rows = groupedRows(2, 4, 20)
  func frame(_ area: CGRect, compact: Bool = false, empty: Bool = false) -> CGRect {
    LauncherLayout(
      in: area, results: results, compact: compact, emptyQuery: empty,
      preferences: LauncherPreferences.read(from: defaults)
    ).frame
  }
  let large = CGRect(x: -2000, y: -1450, width: 2000, height: 1400)
  let small = CGRect(x: 80, y: 20, width: 620, height: 520)
  for screen in [large, CGRect(x: 200, y: 1400, width: 1500, height: 1000)] {
    LauncherPreferences(vertical: 0).save(to: defaults)
    let reference = frame(screen)
    LauncherPreferences(horizontal: -10, vertical: 5).save(to: defaults)
    #expect(frame(screen) == reference.offsetBy(dx: -screen.width * 0.1, dy: screen.height * 0.05))
  }
  for direction in [-50, 50] {
    let choice = LauncherPreferences(horizontal: direction, vertical: direction, rows: 20)
    choice.save(to: defaults)
    let panel = frame(large)
    #expect(panel.height == PanelMetrics.chrome + 3 * PanelMetrics.section + 20 * results.rowHeight)
    if direction < 0 {
      #expect(panel.minX == large.minX + 10 && panel.minY == large.minY + 10)
    } else {
      #expect(panel.maxX == large.maxX - 10 && panel.maxY == large.maxY - 10)
    }
    let tight = frame(small)
    #expect(small.insetBy(dx: 10, dy: 10).contains(tight))
    #expect(tight.height == PanelMetrics.chrome + 2 * PanelMetrics.section + 6 * results.rowHeight)
    let bar = frame(small, compact: true, empty: true)
    let expanded = frame(small, compact: true)
    #expect(bar.midY == expanded.maxY - PanelMetrics.header / 2)
    #expect(LauncherPreferences.read(from: defaults) == choice)
    #expect(frame(large) == panel)
    results.history = true
    #expect(frame(large).midX == large.midX && frame(large).maxY == large.midY + 270)
    results.history = false
  }
}

@Test @MainActor func launcherTenCandidatesPlusHeadings() {
  let screen = CGRect(x: 0, y: 60, width: 1512, height: 889)
  let results = Results()
  let firstPage = PanelMetrics.chrome + 10 * results.rowHeight
  for (rows, sections) in [
    (groupedRows(12), 1), (groupedRows(8, 21), 2),
    (groupedRows(2, 4, 9), 3), (groupedRows(9, 1, 4), 2),
  ] {
    results.rows = rows
    let layout = LauncherLayout(in: screen, results: results, compact: false, emptyQuery: false)
    #expect(layout.frame.height == firstPage + CGFloat(sections) * PanelMetrics.section)
    #expect(results.rows.count == rows.count)
  }
  results.rows = groupedRows(1, 2)
  let few = LauncherLayout(in: screen, results: results, compact: false, emptyQuery: true)
  #expect(
    few.frame.height == PanelMetrics.chrome + 3 * results.rowHeight + 2 * PanelMetrics.section)
  results.rows = []
  let empty = LauncherLayout(in: screen, results: results, compact: false, emptyQuery: false)
  #expect(empty.frame.height == 210 && !empty.collapsed)
}

@Test @MainActor func launcherPlacementAndExpansion() {
  let results = Results()
  for screen in [
    CGRect(x: 0, y: 60, width: 1512, height: 889),
    CGRect(x: -1600, y: -925, width: 1600, height: 850),
    CGRect(x: 1800, y: 140, width: 1201, height: 800),
    CGRect(x: -2560, y: 40, width: 2560, height: 1400),
    CGRect(x: -620, y: -600, width: 620, height: 520),
  ] {
    for compact in [false, true] {
      results.rows = compact ? [] : groupedRows(8, 21)
      let start = LauncherLayout(in: screen, results: results, compact: compact, emptyQuery: true)
      #expect(start.collapsed == compact)
      if compact { #expect(start.frame.height == 60) }
      if screen.height >= 800 {
        let oldCenter = (screen.midY + 270).rounded() - (compact ? 30 : 228)
        let change = (start.frame.midY - oldCenter) / screen.height
        #expect((0.06...0.08).contains(change))
      }
      let field = start.frame.maxY - start.header / 2
      for rows in [groupedRows(2, 4, 12), groupedRows(1), []] {
        results.rows = rows
        let typed = LauncherLayout(
          in: screen, results: results, compact: compact, emptyQuery: false)
        #expect(typed.frame.maxY - typed.header / 2 == field)
        for layout in [start, typed] {
          #expect(screen.insetBy(dx: 10, dy: 10).contains(layout.frame))
          #expect(abs(layout.frame.midX - screen.midX) <= 0.5)
          #expect(layout.frame.width == min(680, screen.width - 20))
        }
        if rows.count > 10 {
          let small = screen.height == 520
          // The seventh item starts a new group. Never fit just its header.
          let expected: CGFloat =
            small
            ? 6 * results.rowHeight + 2 * PanelMetrics.section
            : 10 * results.rowHeight + 3 * PanelMetrics.section
          #expect(typed.frame.height == PanelMetrics.chrome + expected)
        }
      }
    }
  }
}

@Test @MainActor func launcherSharedModesKeepSizing() {
  let screen = CGRect(x: -1600, y: -900, width: 1600, height: 860)
  let results = Results()
  results.rows = groupedRows(12)
  func layout() -> LauncherLayout {
    LauncherLayout(in: screen, results: results, compact: true, emptyQuery: true)
  }
  let six = PanelMetrics.chrome + PanelMetrics.section + 6 * PanelMetrics.row
  results.actionMode = true
  #expect(layout().frame.height == six && results.rowHeight == 48)
  results.actionMode = false
  results.enteringParameter = true
  #expect(layout().frame.height == six && results.rowHeight == 48)
  results.enteringParameter = false
  results.history = true
  let history = layout()
  #expect(history.frame.height == six + Results.filterHeight)
  #expect(history.frame.maxY == screen.midY + 270)
  #expect(results.rowHeight == 48)
  results.actionMode = true
  #expect(layout().frame.height == six)
  #expect(layout().frame.maxY == history.frame.maxY)
}

@Test(arguments: [1, 4, 10, 20], [true, false]) @MainActor
func launcherScrollsPastLastVisibleRowAndResets(capacity: Int, newSection: Bool) async throws {
  let results = Results()
  results.rows =
    newSection
    ? groupedRows(capacity, 5) : (capacity == 10 ? groupedRows(2, 4, 8) : groupedRows(capacity + 5))
  let screen = CGRect(x: -2000, y: 0, width: 1600, height: 1300)
  let layout = LauncherLayout(
    in: screen, results: results, compact: false, emptyQuery: false,
    preferences: LauncherPreferences(rows: capacity))
  let window = NSWindow(
    contentRect: layout.frame, styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.ignoresMouseEvents = true
  defer { window.close() }
  let view = NSHostingView(rootView: ResultsView(model: results))
  view.sizingOptions = []
  window.contentView?.addSubview(view)
  view.frame = CGRect(
    x: 0, y: 0, width: layout.frame.width, height: layout.frame.height - layout.header)
  func clipView(_ view: NSView) -> NSClipView? {
    if let scroll = view as? NSScrollView { return scroll.contentView }
    for child in view.subviews { if let clip = clipView(child) { return clip } }
    return nil
  }
  view.layoutSubtreeIfNeeded()
  let clip = try #require(clipView(view))
  let sections: CGFloat = !newSection && capacity == 10 ? 3 : 1
  let page = CGFloat(capacity) * results.rowHeight + sections * PanelMetrics.section
  #expect(clip.bounds.minY == 0 && clip.bounds.maxY == page)
  let groups = results.rows.map(\.group)
  for _ in 0..<capacity { results.selection.move(1, groups: groups, jump: false) }
  #expect(results.selection.index == capacity)
  func waitForScroll(_ y: CGFloat) async throws {
    for _ in 0..<100 where clip.bounds.minY != y {
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(clip.bounds.minY == y)
  }
  let scroll = results.rowHeight + (newSection ? PanelMetrics.section : 0)
  try await waitForScroll(scroll)
  #expect(clip.bounds.maxY == page + scroll)
  results.selection.index = 0
  try await waitForScroll(0)
  clip.scroll(to: CGPoint(x: 0, y: 70))
  #expect(clip.bounds.minY > 0)
  results.rows.removeLast()
  try await waitForScroll(0)
}
