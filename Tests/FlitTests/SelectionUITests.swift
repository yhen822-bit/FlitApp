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

@Suite struct SelectionUITests {
  @Test func preferences() throws {
    var p = SelectionPreferences()
    #expect(!p.enabled && !p.mouseSelection && !p.doubleOption)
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

  @Test func navigation() {
    var state = SelectionUIState(actions: fixtures, result: .value("示例", canReplace: false),
                                 available: CGSize(width: 168, height: 180))
    #expect(state.row.last == .more && !state.controls.contains(.replace))
    #expect(state.row.dropLast() + state.overflow == state.controls)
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
    #expect(state.controls == fixtures.map { .action($0.id) })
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
    var sample = SelectionUIState(actions: fixtures, available: canvas)
    try render("light", sample, .light)
    sample.result = .value("春日来信", canReplace: true)
    try render("dark", sample, .dark)
    sample.available.width = 180
    sample.menu = true
    try render("narrow", sample, .light)
    sample.available = canvas
    sample.menu = false
    sample.result = .value(String(repeating: "雨停了，阳光落在窗台上。远处的山坡泛起新绿，街角的花店也开门了。\n", count: 12), canReplace: false)
    sample.expanded = true
    try render("long", sample, .dark)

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
