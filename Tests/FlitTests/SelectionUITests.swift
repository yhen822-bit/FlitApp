import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Flit

private let fixtures = [
  SelectionUIButton(id: "translate", title: "翻译", symbol: "translate"),
  SelectionUIButton(id: "search", title: "搜索", symbol: "magnifyingglass"),
  SelectionUIButton(id: "define", title: "查词", symbol: "character.book.closed"),
  SelectionUIButton(id: "link", title: "打开链接", symbol: "link"),
  SelectionUIButton(id: "quote", title: "引用", symbol: "text.quote"),
]

private let original = SelectionUIButton(id: SelectionUIState.original, title: "复制原文", symbol: "doc.text")
private let originalCell = SelectionUICommand.action(SelectionUIState.original)

/// Printable names for row comparisons.
private func names(_ items: [SelectionUICommand]) -> [String] {
  items.map { $0.actionID ?? String(describing: $0) }
}
private let translate = SelectionUIButton(id: "translate", title: "本机翻译", symbol: "character.bubble")
private let catalog = [
  original, translate,
  SelectionUIButton(id: "selection.tools.uppercase", title: "转大写", symbol: "textformat.size.larger"),
  SelectionUIButton(id: "selection.tools.lowercase", title: "转小写", symbol: "textformat.size.smaller"),
  SelectionUIButton(id: "selection.tools.mergeLines", title: "合并断行", symbol: "arrow.merge"),
]

@Suite struct SelectionUITests {
  @Test func preferences() throws {
    var p = SelectionPreferences()
    #expect(p.enabled && !p.mouseSelection && !p.doubleOption)
    #expect(!p.networkEnabled && !p.compatibilityMode && p.allowedLinks.isEmpty)
    #expect(p.delayMilliseconds == 300)
    p.order = ["gone", "translate", "translate"]
    p.move("define", by: -1, in: fixtures)
    p.hidden.insert("search")
    p.exclude("  com.example.Reader ")
    p.exclude(" ")
    p.allowedLinks.insert("demo")
    #expect(p.visible(fixtures).map(\.id) == ["translate", "define", "link", "quote"])
    #expect(p.excludedApps == ["com.example.Reader"])
    let data = try JSONEncoder().encode(p)
    #expect(try JSONDecoder().decode(SelectionPreferences.self, from: data) == p)
  }

  @Test func placement() {
    let screen = CGRect(x: -900, y: 35, width: 800, height: 600)
    let state = SelectionUIState(actions: fixtures, available: screen.size)
    let center = CGRect(x: -490, y: 245, width: 30, height: 18)
    let frame = state.frame(anchor: center, visible: screen)
    #expect(frame.midX == center.midX && frame.minY == center.maxY + 8 && frame.height == 36)
    let top = CGRect(x: -105, y: 615, width: 5, height: 18)
    let flipped = state.frame(anchor: top, visible: screen)
    #expect(flipped.maxY == top.minY - 8 && flipped.maxX == screen.maxX)
    #expect(state.frame(anchor: .init(origin: screen.origin, size: .zero), visible: screen).minX == screen.minX)
  }

  @Test func leftEdgeStaysPutWhileTheResultChanges() {
    let screen = CGRect(x: 0, y: 35, width: 1920, height: 990)
    var state = SelectionUIState(actions: catalog, available: screen.size)
    let anchor = CGRect(x: 900, y: 400, width: 120, height: 18)
    let first = state.frame(anchor: anchor, visible: screen, left: nil)
    let two: CGFloat = 72
    #expect(first.frame.width == two)
    // 复制原文 keeps its place; an arriving result extends the row to its right.
    for result in [
      SelectionUIResult.loading, .value("7", canReplace: true), .error("暂不可用"),
      .hint("英语 → 简体中文", .action("translate")),
    ] {
      state.result = result
      state.editable = true
      let later = state.frame(anchor: anchor, visible: screen, left: first.left)
      #expect(later.frame.minX == first.frame.minX && later.left == first.left)
      // Loading reserves only the text area; a value also brings its copy and replace cells.
      let glyphs = result == .loading ? 0 : CGFloat(state.glyphs.count) * 32
      #expect(later.frame.width == first.frame.width + state.textWidth + glyphs)
    }
    // The menu and the expanded text open to the right of the same left edge.
    state.result = .value("7", canReplace: true)
    let base = state.frame(anchor: anchor, visible: screen, left: first.left).frame
    state.menu = true
    let menu = state.frame(anchor: anchor, visible: screen, left: first.left).frame
    #expect(menu.minX == base.minX && menu.width >= 186)
    state.menu = false
    state.expanded = true
    let expanded = state.frame(anchor: anchor, visible: screen, left: first.left).frame
    #expect(expanded.minX == base.minX && expanded.width == 320 && expanded.height == 222)
    // Near the right edge the wider panel slides left instead of leaving the screen.
    let edge = CGRect(x: 1800, y: 400, width: 20, height: 18)
    let near = state.frame(anchor: edge, visible: screen, left: nil)
    #expect(near.frame.maxX <= screen.maxX && near.frame.minX >= screen.minX)
  }

  @Test func resultAreaHugsShortTextAndBoundsLongText() {
    var state = SelectionUIState(actions: catalog, available: CGSize(width: 1920, height: 990))
    #expect(state.textWidth == 0 && state.layout.width == 72)
    state.result = .value("7", canReplace: true)
    state.editable = true
    // "7" takes the least width; nothing is reserved beyond its chevron and cells.
    #expect(state.textWidth == SelectionUIState.leastText && state.layout.width == 40 + 8 + 4 * 32)
    #expect(names(state.row) == ["original", "expand", "copy", "replace", "more"])
    state.result = .value("2023-11-15 06:13:20.000 +08:00 Asia/Shanghai", canReplace: false)
    // A long value is truncated inside the most width instead of widening the row.
    #expect(state.textWidth == SelectionUIState.mostText && state.layout.width == 200 + 8 + 3 * 32)
    state.result = .value(String(repeating: "雨停了。", count: 40) + "\n第二行", canReplace: false)
    #expect(state.textWidth == SelectionUIState.mostText)
    state.result = .hint("法语 → 简体中文", .action("translate"))
    let hint = state.textWidth
    #expect(hint > 60 && hint < 150)
    state.result = .value("rgb(255, 136, 0)", canReplace: false)
    let plain = state.textWidth
    state.swatch = SelectionTools.Color(red: 255, green: 136, blue: 0)
    // The swatch takes its own room next to the text.
    #expect(plain < 140 && state.textWidth == plain + 19)
    // On a narrow screen the text area stays well inside the row.
    state.available.width = 300
    state.result = .value("2023-11-15 06:13:20.000 +08:00 Asia/Shanghai", canReplace: false)
    #expect(state.textWidth <= 300 * 0.40 && state.size.width <= 300)
  }

  @Test func navigation() {
    var state = SelectionUIState(actions: fixtures, result: .value("示例", canReplace: false),
                                 available: CGSize(width: 168, height: 180))
    #expect(names(state.row) == ["expand", "copy", "more"] && !state.controls.contains(.replace))
    #expect(state.overflow == fixtures)
    #expect(state.controls == [.expand, .copy, .more] + fixtures.map { .action($0.id) })
    state.step(-1)
    #expect(state.current[state.index] == .more)
    state.step(1)
    #expect(state.index == 0)
    state.menu = true
    #expect(state.size.width <= 168 && state.size.height <= 180)
    state.result = .value("示例", canReplace: true)
    #expect(state.controls.contains(.replace))
    state.result = .error("暂不可用")
    #expect(!state.controls.contains(.copy) && state.controls.contains(.expand))
    state.result = .loading
    #expect(state.controls.filter { $0 != .more } == fixtures.map { .action($0.id) })
  }

  @MainActor @Test func nonActivating() {
    let panel = SelectionUIPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
    #expect(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isVisible)
  }

  @MainActor @Test func previews() throws {
    guard let path = ProcessInfo.processInfo.environment["FLIT_SELECTION_PREVIEWS"] else { return }
    let directory = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let canvas = CGSize(width: 480, height: 350)
    var sample = SelectionUIState(actions: catalog, available: canvas)
    try render("plain", sample, .light)
    sample.featured = ["selection.tools.mergeLines"]
    sample.result = .value("划词工具栏在选中文字后显示，首排固定复制原文与更多操作，中间只保留与内容相关的动作。", canReplace: false)
    sample.expanded = false
    try render("multi", sample, .dark)
    sample.featured = []
    sample.result = .value("7", canReplace: true)
    sample.editable = true
    try render("value", sample, .light)
    sample.result = .hint("英语 → 简体中文", .action("translate"))
    try render("hint", sample, .dark)
    sample.result = .loading
    try render("loading", sample, .light)
    sample.available.width = 180
    sample.result = .value("星期六 · 574 天前", canReplace: false)
    try render("narrow", sample, .light)
    sample.available = canvas
    sample.result = .value(String(repeating: "雨停了，阳光落在窗台上。远处的山坡泛起新绿，街角的花店也开门了。\n", count: 12), canReplace: false)
    sample.expanded = true
    try render("long", sample, .dark)
    sample.expanded = false
    sample.result = .idle
    sample.menu = true
    try render("menu", sample, .light)

    func render(_ name: String, _ state: SelectionUIState, _ scheme: ColorScheme) throws {
      let view = SelectionUIBar(state: state) { _ in }
        .background((scheme == .dark ? Color(white: 0.25) : .white),
                    in: RoundedRectangle(cornerRadius: 12))
        .padding(16).background(scheme == .dark ? Color(white: 0.18) : Color(white: 0.92))
        .environment(\.colorScheme, scheme)
      let host = NSHostingView(rootView: view)
      host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      host.frame = CGRect(origin: .zero, size: host.fittingSize)
      let window = SelectionUIPanel(contentRect: host.bounds, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
      window.contentView = host
      window.displayIfNeeded()
      #expect(!window.isVisible)
      host.layoutSubtreeIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      try data.write(to: directory.appendingPathComponent(name + ".png"))
    }
  }
}

extension SelectionUITests {
  @MainActor @Test func inactiveHoverTargets() {
    var state = SelectionUIState(actions: catalog, available: CGSize(width: 480, height: 350))
    #expect(targets(state) == 2)
    state.result = .value("7", canReplace: true)
    state.editable = true
    #expect(targets(state) == 5)
    state.result = .hint("英语 → 简体中文", .action("translate"))
    #expect(targets(state) == 3)

    func targets(_ state: SelectionUIState) -> Int {
      let host = NSHostingView(rootView: SelectionUIBar(state: state) { _ in Issue.record("Unexpected action") })
      let window = SelectionUIPanel(contentRect: CGRect(origin: .zero, size: state.size),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      window.contentView = host
      window.displayIfNeeded()
      host.layoutSubtreeIfNeeded()
      func find(_ view: NSView) -> [NSView] {
        if view is SelectionTrackingView { return [view] }
        return view.subviews.flatMap(find)
      }
      let views = find(host)
      for view in views {
        #expect(view.bounds.width >= 30 && view.bounds.height >= 16 && view.bounds.height <= 30)
        #expect(view.hitTest(CGPoint(x: view.frame.midX, y: view.frame.midY)) == nil)
        #expect(view.trackingAreas.contains { $0.options.contains([.activeAlways, .mouseEnteredAndExited]) })
      }
      #expect(!window.isVisible)
      return views.count
    }
  }

  @Test func firstRowKeepsOriginalFirstAndMoreLast() {
    var state = SelectionUIState(
      actions: catalog, featured: ["selection.tools.mergeLines", SelectionUIState.original, "missing", "translate",
        "selection.tools.uppercase", "selection.tools.lowercase"],
      available: CGSize(width: 480, height: 350))
    #expect(names(state.row) == ["original", "selection.tools.mergeLines", "translate", "selection.tools.uppercase", "more"])
    #expect(state.overflow.map(\.id) == ["selection.tools.lowercase"])
    #expect(state.defaultIndex == 0)
    // Hiding 复制原文 leaves the contextual actions; nothing else takes its place.
    state.actions = Array(catalog.dropFirst())
    #expect(state.row.first == .action("selection.tools.mergeLines") && state.row.last == .more)
    // Everything hidden: no row, no menu.
    state.actions = []
    state.featured = []
    #expect(state.row.isEmpty && state.overflow.isEmpty && state.controls.isEmpty)
  }

  @Test func returnStartsOnSomethingSafe() {
    var state = SelectionUIState(
      actions: catalog, featured: ["translate"], result: .hint("英语 → 简体中文", .action("translate")),
      editable: true, available: CGSize(width: 480, height: 350))
    #expect(names(state.row) == ["original", "translate", "more"])
    #expect(state.row[state.defaultIndex] == .action(SelectionUIState.original))
    state.result = .value("译文", canReplace: true)
    #expect(names(state.row) == ["original", "expand", "copy", "replace", "translate", "more"])
    #expect(state.row[state.defaultIndex] == .expand)
    // A pending result has no text control; Return falls back to 复制原文.
    state.result = .loading
    #expect(names(state.row) == ["original", "translate", "more"])
    #expect(state.row[state.defaultIndex] == originalCell)
    state.result = .error("暂不可用")
    #expect(names(state.row) == ["original", "expand", "translate", "more"])
    #expect(state.row[state.defaultIndex] == .expand)
  }

  @Test func narrowScreensDropContextualCellsIntoMore() {
    var state = SelectionUIState(
      actions: catalog, featured: ["selection.tools.mergeLines", "translate", "selection.tools.uppercase"],
      available: CGSize(width: 168, height: 180))
    #expect(names(state.row) == ["original", "selection.tools.mergeLines", "translate", "selection.tools.uppercase", "more"])
    state.result = .value("示例", canReplace: true)
    state.editable = true
    // Contextual cells go first, then the text area narrows and 替换 moves into 更多.
    #expect(names(state.row) == ["original", "expand", "copy", "more"])
    #expect(state.overflow.map(\.id) == ["translate", "selection.tools.uppercase", "selection.tools.lowercase",
      "selection.tools.mergeLines"])
    #expect(state.size.width <= 168 && state.layout.text == state.textWidth)
    state.available.width = 150
    #expect(names(state.row) == ["original", "expand", "copy", "more"])
    #expect(state.layout.text < 53 && state.layout.text >= SelectionUIState.leastText)
    #expect(names(state.layout.menu) == ["replace", "translate", "selection.tools.uppercase",
      "selection.tools.lowercase", "selection.tools.mergeLines"])
    state.available.width = 168
    state.menu = true
    #expect(names(state.current) == ["replace", "translate", "selection.tools.uppercase",
      "selection.tools.lowercase", "selection.tools.mergeLines"])
    state.menu = false
    state.available.width = 100
    #expect(names(state.row) == ["original", "more"] && state.size.width <= 100)
    state.available.width = 60
    #expect(names(state.row) == ["more"] && state.size.width <= 60)
    state.menu = true
    #expect(names(state.current) == ["original", "expand", "copy", "replace", "translate",
      "selection.tools.uppercase", "selection.tools.lowercase", "selection.tools.mergeLines"])
    // Only 复制原文 left: a single cell and no menu.
    state.menu = false
    state.result = .idle
    state.actions = [catalog[0]]
    #expect(names(state.row) == ["original"] && state.overflow.isEmpty && names(state.current) == ["original"])
  }

  @MainActor @Test func returnOnTheResultKeepsItsCell() {
    let screen = CGRect(x: 0, y: 35, width: 1920, height: 990)
    let controller = SelectionToolbarController()
    var performed = [SelectionUICommand]()
    _ = try! #require(controller.show(
      anchor: CGRect(x: 900, y: 400, width: 120, height: 18), visibleFrame: screen, actions: catalog,
      editable: true, result: .value("7", canReplace: true)) { performed.append($0) })
    // Return expands the result without moving the selection; Right then reaches 复制结果.
    #expect(controller.state?.index == 1 && controller.state?.row[1] == .expand)
    #expect(controller.handleKey(UInt16(kVK_Return)))
    #expect(controller.state?.expanded == true && controller.state?.index == 1)
    #expect(controller.handleKey(UInt16(kVK_RightArrow)))
    #expect(controller.state?.index == 2 && controller.state?.row[2] == .copy)
    #expect(controller.handleKey(UInt16(kVK_Return)))
    // Expanding is handled in the panel; only the copy reaches the host.
    #expect(performed == [.copy])
  }

  @MainActor @Test func cellsAreDrawnInRowOrder() {
    var state = SelectionUIState(
      actions: catalog, featured: ["selection.tools.uppercase", "selection.tools.mergeLines"],
      result: .value("2000 m", canReplace: true), editable: true, available: CGSize(width: 480, height: 350))
    #expect(names(state.row) == ["original", "expand", "copy", "replace", "selection.tools.uppercase",
      "selection.tools.mergeLines", "more"])
    let host = NSHostingView(rootView: SelectionUIBar(state: state) { _ in Issue.record("Unexpected action") })
    let window = SelectionUIPanel(contentRect: CGRect(origin: .zero, size: state.size),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.contentView = host
    window.displayIfNeeded()
    host.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> [SelectionTrackingView] {
      if view is SelectionTrackingView { return [view as! SelectionTrackingView] }
      return view.subviews.flatMap(find)
    }
    let frames = find(host).map { host.convert($0.convert($0.bounds, to: nil), from: nil) }
    // One hover target per row item, left to right in the row's order.
    #expect(frames.count == state.row.count)
    let ordered = zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX }
    #expect(ordered)
    #expect(frames.map(\.minX) == frames.map(\.minX).sorted())
    #expect(frames[1].width == state.layout.text)
  }

  @MainActor @Test func arrivingResultKeepsTheKeyboardTarget() {
    let screen = CGRect(x: 0, y: 35, width: 1920, height: 990)
    let controller = SelectionToolbarController()
    let session = try! #require(controller.show(
      anchor: CGRect(x: 900, y: 400, width: 120, height: 18), visibleFrame: screen, actions: catalog,
      featured: ["selection.tools.mergeLines", "selection.tools.uppercase"], editable: true,
      result: .hint("英语 → 简体中文", .action("translate"))) { _ in })
    func selected() -> SelectionUICommand? {
      guard let state = controller.state else { return nil }
      return state.current.indices.contains(state.index) ? state.current[state.index] : nil
    }
    #expect(selected() == .action(SelectionUIState.original))
    // Right moves along the visual order: the hint area, then the contextual cells.
    #expect(controller.handleKey(UInt16(kVK_RightArrow)))
    #expect(selected() == .action("translate"))
    #expect(controller.handleKey(UInt16(kVK_RightArrow)))
    #expect(selected() == .action("selection.tools.mergeLines"))
    // The result lands while the user is two cells in: the same command stays selected.
    controller.update(.loading, session: session)
    #expect(selected() == .action("selection.tools.mergeLines"))
    controller.update(.value("你好", canReplace: true), session: session)
    #expect(selected() == .action("selection.tools.mergeLines"))
    // Left walks back through the result cells in their visual order.
    controller.handleKey(UInt16(kVK_LeftArrow))
    #expect(selected() == .replace)
    controller.handleKey(UInt16(kVK_LeftArrow))
    #expect(selected() == .copy)
    controller.handleKey(UInt16(kVK_LeftArrow))
    #expect(selected() == .expand)
    controller.handleKey(UInt16(kVK_LeftArrow))
    #expect(selected() == .action(SelectionUIState.original))
    // A selection that is no longer offered falls back to the safe default.
    controller.handleKey(UInt16(kVK_RightArrow))
    controller.handleKey(UInt16(kVK_RightArrow))
    #expect(selected() == .copy)
    controller.update(.error("失败"), session: session)
    #expect(selected() == .expand)
    controller.dismiss()
    #expect(controller.state == nil)
  }

  @Test func actionHintsFollowKeyboardTarget() {
    let link = SelectionUIButton(id: "link.demo", title: "发送到 词典 · example.org", symbol: "link")
    var state = SelectionUIState(actions: [link] + catalog, result: .value("test", canReplace: true),
                                 available: CGSize(width: 480, height: 350))
    state.index = state.defaultIndex
    #expect(SelectionHint(.expand, state: state).help == "↩ 执行")
    #expect(SelectionHint(.expand, state: state).spokenHelp == "按回车键执行")
    #expect(SelectionHint(.copy, state: state).help == "←→ 选择后按 ↩")
    #expect(SelectionHint(.replace, state: state).title == "替换选中文字")
    #expect(SelectionHint(.action(link.id), state: state).title == link.title)
    #expect(SelectionHint(.more, state: state).title == "更多操作")
    state.menu = true
    #expect(SelectionHint(.more, state: state).title == "收起更多操作")
    #expect(SelectionHint(.more, state: state).help == "点击执行")
    #expect(SelectionHint(.copy, state: state).help == "点击执行")
    state.index = 0
    let items = state.overflow.map { button in state.current.first { $0 == .action(button.id) }! }
    #expect(SelectionHint(items[0], state: state).help == "↩ 执行")
    let second = items[1]
    #expect(SelectionHint(second, state: state).help == "↑↓ 选择后按 ↩")
    state.menu = false
    state.expanded = true
    #expect(SelectionHint(.expand, state: state).title == "收起结果")
    state.result = .hint("英语 → 简体中文", .action("translate"))
    state.index = state.row.firstIndex(of: .action("translate"))!
    #expect(SelectionHint(.action("translate"), state: state).title == "本机翻译")
    #expect(SelectionHint(.action("translate"), state: state).help == "↩ 执行")
    #expect(state.row[state.defaultIndex] == .action(SelectionUIState.original))
    state.result = .loading
    #expect(SelectionHint(.action(link.id), state: state, enabled: false).help == "正在处理，请稍候")
  }

  @MainActor @Test func passiveHintPanel() throws {
    let state = SelectionUIState(actions: catalog, available: CGSize(width: 480, height: 350))
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      let appearance = try #require(NSAppearance(named: name))
      let panel = SelectionTrackingView.makePanel(SelectionHint(.more, state: state), appearance: appearance)
      #expect(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain)
      #expect(panel.styleMask.contains(.nonactivatingPanel) && !panel.isVisible)
      #expect(panel.contentView?.effectiveAppearance.name == name)
      #expect(panel.frame.width > 80 && panel.frame.width <= 360 && panel.frame.height > 16)
      if let path = ProcessInfo.processInfo.environment["FLIT_SELECTION_PREVIEWS"] {
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let view = try #require(panel.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent(name == .aqua ? "hint-light.png" : "hint-dark.png"))
      }
    }
  }
}
