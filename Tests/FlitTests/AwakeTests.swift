import Carbon.HIToolbox
import SwiftUI
import AppKit
import Testing
@testable import Flit

@MainActor
private final class TestPower: AwakePower {
  var fail: AwakeMode?
  var live = [UInt32: AwakeMode]()
  var attempts: UInt32 = 0
  var blocked = false
  var blockedMode: AwakeMode?
  var time = AwakeSession.Time(date: Date(timeIntervalSince1970: 0), instant: .now)
  func acquire(_ mode: AwakeMode) -> UInt32? {
    attempts += 1
    if mode == fail { return nil }
    live[attempts] = mode
    return attempts
  }
  func release(_ id: UInt32) -> Bool {
    if blocked || (blockedMode != nil && live[id] == blockedMode) { return false }
    return live.removeValue(forKey: id) != nil
  }
  func make() -> AwakeSession { AwakeSession(power: self) { self.time } }
}

@MainActor
struct AwakeTests {
  @Test func syntax() {
    let now = Date(timeIntervalSince1970: 18 * 3600)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    func parse(_ text: String) -> AwakeRequest? {
      AwakeRequest.parse(text, now: now, calendar: calendar)
    }
    #expect(parse("防休眠") == .manual)
    #expect(parse("恢复休眠") == .stop)
    #expect(parse("休眠") == nil)
    for text in ["防休眠30分钟", "防休眠 30m", "Keep Awake 30 MINUTES"] {
      #expect(parse(text) == .minutes(30))
    }
    for text in ["防休眠 2h", "防休眠2 小时", "caffeinate 2 hours"] {
      #expect(parse(text) == .minutes(120))
    }
    #expect(parse("防休眠 18:00") == .until(now.addingTimeInterval(86400)))
    #expect(parse("防休眠 17：59") == .until(now.addingTimeInterval(86340)))
    #expect(parse("防休眠 18:01") == .until(now.addingTimeInterval(60)))
    for arg in ["0m", "-1h", "2.5h", "1", "13:60", "24:00", "1:2", "3h!", "99999999999999999999999m"] {
      #expect(parse("防休眠 " + arg) == .invalid)
    }
  }

  @Test func lifecycle() {
    let power = TestPower()
    let session = power.make()
    #expect(!session.active)
    session.run(.manual)
    session.run(.minutes(30))
    #expect(power.attempts == 1)
    session.select(.display)
    session.select(.display)
    #expect(power.live.count == 2)
    power.time.date.addTimeInterval(7200)
    session.refresh()
    #expect(session.status.contains("00:30:00"))
    power.time.instant = power.time.instant.advanced(by: .seconds(1800))
    session.refresh()
    #expect(power.live.isEmpty)
    let end = power.time.date.addingTimeInterval(1)
    session.run(.until(end))
    power.time.date = end
    session.refresh()
    #expect(power.live.isEmpty)
    #expect(session.run(.until(end)) != nil)
    session.run(.manual)
    session.select(.system)
    #expect(power.live.count == 1)
    session.run(.stop)
    session.run(.stop)
    #expect(power.live.isEmpty)
    #expect(!power.make().active)
  }

  @Test func failures() {
    let power = TestPower()
    let session = power.make()
    power.fail = .system
    #expect(session.run(.manual) != nil)
    session.select(.display)
    power.fail = .display
    #expect(session.run(.manual) != nil)
    #expect(power.live.isEmpty)
    session.select(.system)
    session.run(.manual)
    session.select(.display)
    #expect(session.mode == .system)
    #expect(power.live.count == 1)
    power.blocked = true
    #expect(session.run(.stop) != nil)
    #expect(session.active)
    power.blocked = false
    session.run(.stop)
    #expect(power.live.isEmpty)
  }

  @Test func partialReleaseCanBeRetried() {
    let power = TestPower()
    let session = power.make()
    session.select(.display)
    #expect(session.run(.manual) == nil)
    #expect(power.live.count == 2)

    power.blockedMode = .display
    session.select(.system)
    #expect(session.error != nil && session.mode == .display)
    #expect(session.run(.stop) != nil)
    #expect(session.active && power.live.count == 2)

    power.blockedMode = .system
    #expect(session.run(.stop) != nil)
    #expect(session.active && session.mode == .system)
    #expect(Array(power.live.values) == [.system])

    power.blockedMode = nil
    #expect(session.run(.stop) == nil)
    #expect(!session.active && power.live.isEmpty && session.error == nil)
  }

  @Test func menu() throws {
    _ = NSApplication.shared
    let power = TestPower()
    let session = power.make()
    let menu = AwakeMenu(session)
    let submenu = try #require(menu.root.submenu)
    #expect(!session.active)
    submenu.performActionForItem(at: 2)
    #expect(!session.active)
    submenu.performActionForItem(at: submenu.indexOfItem(withTag: 30))
    #expect(menu.root.title.contains("00:30:00"))
    #expect(power.live.count == 2)
    submenu.performActionForItem(at: submenu.numberOfItems - 1)
    #expect(power.live.isEmpty)
  }
}

extension AwakeTests {
  @Test func commands() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let commands = LauncherCommands(defaults: defaults)
    #expect(AwakeRequest.match("防休眠 2h", visible: commands.visible)?.awake == .minutes(120))
    #expect(AwakeRequest.match("防休眠 0h", visible: commands.visible)?.awake == .invalid)
    let invalid = try #require(AwakeRequest.match("防休眠 24:00", visible: commands.visible))
    #expect(invalid.awake == .invalid)
    #expect(invalid.subtitle.contains("00:00–23:59"))
    // Reserve space for the icon, title, padding and selection mark in a 420 pt row.
    let width = (invalid.subtitle as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
    #expect(width <= 220)
    commands.setVisible(false, for: .awake)
    #expect(AwakeRequest.match("防休眠 2h", visible: commands.visible) == nil)
    #expect(AwakeRequest.match("恢复休眠", visible: commands.visible) == nil)
  }

  @Test func preview() async throws {
    guard let path = ProcessInfo.processInfo.environment["FLIT_AWAKE_PREVIEW"] else { return }
    let power = TestPower()
    power.time.date = Date(timeIntervalSince1970: 1797764400)
    let session = power.make()
    let menu = AwakeMenu(session)
    session.select(.display)
    session.run(.minutes(30))
    defer { session.run(.stop) }
    let model = Results()
    model.rows = [try #require(AwakeRequest.match("防休眠 18:00", visible: AwakeRequest.rows, now: power.time.date))]
    let items = try #require(menu.root.submenu).items.filter { !$0.isHidden }
    let bounds = CGRect(x: 0, y: 0, width: 620, height: 490)
    for dark in [false, true] {
      let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 10) {
        Text("防休眠 18:00").font(.title2).padding(.leading)
        ResultsView(model: model).frame(height: 156)
        Label(menu.root.title, systemImage: "cup.and.saucer.fill").font(.headline)
        ForEach(items.indices, id: \.self) { index in
          let item = items[index]
          if item.isSeparatorItem { Divider() }
          else { Text((item.state == .on ? "✓  " : "　  ") + item.title) }
        }
      }.padding(22).frame(width: bounds.width, height: bounds.height)
        .background(Color(nsColor: .windowBackgroundColor)))
      window.contentView = view
      view.frame = bounds
      try await Task.sleep(for: .milliseconds(250))
      view.layoutSubtreeIfNeeded()
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let data = try #require(rep.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(dark ? "dark.png" : "light.png"))
    }
  }
}

extension AwakeTests {
  @Test func launcherIntegration() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let power = TestPower()
    let calendar = Calendar.current
    power.time.date = try #require(calendar.date(from:
      DateComponents(year: 2026, month: 12, day: 20, hour: 17, minute: 30)))
    let session = power.make()
    let menu = AwakeMenu(session)
    let state = AppState(awake: session)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try await Storage.open(at: root)
    try await state.catalog.attach(store)
    let launcher = Launcher(state: state)
    defer {
      launcher.hide()
      session.run(.stop)
      state.commands.setVisible(true, for: .awake)
    }
    let results = launcher.results
    let field = launcher.search
    let panel = try #require(field.window)
    try #require(panel.makeFirstResponder(field))
    let editor = try #require(field.currentEditor() as? NSTextView)
    func type(_ input: String) {
      editor.insertText(input, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }
    func settle() async throws {
      let revision = results.scrollRevision
      for _ in 0..<200 where results.scrollRevision == revision {
        try await Task.sleep(for: .milliseconds(5))
      }
      try #require(results.scrollRevision != revision)
    }
    func search(_ input: String) async throws {
      type(input)
      try await settle()
    }
    func enter() { #expect(launcher.sendTestKey(kVK_Return)) }

    for (input, value) in [("2h", "120 min"), ("30分钟", "0.5 h"), ("30m", "3000 cm")] {
      try await search(input)
      #expect(results.current?.title == value)
      #expect(results.rows.allSatisfy { $0.awake == nil })
    }
    try await search("防休眠")
    let manual = try #require(results.current)
    #expect(manual.awake == .manual)
    for input in ["防休眠 0m", "防休眠 1.5h", "防休眠 24:00", "防休眠 1h30m", "恢复休眠 30m"] {
      try await search(input)
      try #require(results.rows.map(\.awake) == [.invalid])
      enter()
      results.activate(try #require(results.current), at: 0)
    }
    try await search("防休眠 30m")
    let thirty = try #require(results.current)
    #expect(thirty.awake == .minutes(30))
    try await search("防休眠 2h")
    results.activate(thirty, at: 0)
    results.activate(manual, at: 0)
    #expect(results.current?.awake == .minutes(120))
    type("防休眠 30m")
    enter()
    try await search("今天")
    #expect(results.current?.instantInput == "今天")
    type("防休眠 2h")
    enter()
    #expect(launcher.sendTestKey(kVK_Escape))
    try await search("防休眠 18:00")
    let end = power.time.date.addingTimeInterval(1800)
    #expect(results.current?.awake == .until(end))
    #expect(power.attempts == 0)
    #expect(state.catalog.ranking.smart.choices.isEmpty)
    enter()
    #expect(session.active && menu.root.title.contains("00:30:00"))
    power.time.date = end
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
    #expect(!session.active && power.live.isEmpty)
    #expect(session.run(.until(end)) != nil)
    try await search("防休眠 18:01")
    power.time.date.addTimeInterval(61)
    enter()
    #expect(!session.active && results.current?.awake == .invalid)
    try await search("防休眠 18:00")
    #expect(results.current?.awake == .until(end.addingTimeInterval(86400)))
    try await search("防休眠 30m")
    results.activate(try #require(results.current), at: 0)
    #expect(session.active && session.status.contains("00:30:00"))
    try await search("防休眠 2h")
    #expect(session.status.contains("00:30:00"))
    enter()
    #expect(session.status.contains("02:00:00"))
    #expect(power.attempts == 2)
    power.time.instant = power.time.instant.advanced(by: .seconds(3599))
    power.time.date.addTimeInterval(3600)
    session.refresh()
    #expect(menu.root.title.contains("01:00:01"))
    try await search("恢复休眠")
    #expect(session.active)
    enter()
    #expect(!session.active && power.live.isEmpty)
    #expect(menu.root.title.contains("已关闭"))
    await state.writes.finish()
    let saved = try await store.loadRanking()
    #expect(saved.smart.choices.count == 1)
    #expect(saved.smart.choices.first?.target == saved.smart.target("awake.stop"))

    var link = Quicklink()
    link.name = "Example"
    link.shortcode = "caffeinate"
    link.link = "https://example.org/"
    state.links.items = [link]
    type("caffeinate")
    #expect(results.current?.id == "link:" + link.id)
    state.links.items = []
    state.catalog.apps = [
      IndexedApp(id: "sample", name: "Sample", version: "1", url: Bundle.main.bundleURL,
        terms: ["sample"])
    ]
    for _ in 0..<10 {
      state.catalog.ranking.smart.record("awake.start", query: "防休眠", now: .now)
    }
    var named = Quicklink()
    named.name = "防休眠"
    named.iconName = "link"
    named.link = "https://example.org/"
    state.links.items = [named]
    try await search("防休眠")
    #expect(results.rows.map(\.id) == ["link:" + named.id, "awake.start"])
    state.links.items = []
    let addedAlias = state.catalog.ranking.alias("caffeinate", for: "sample")
    #expect(addedAlias)
    try await search("caffeinate")
    #expect(results.current?.id == "app:sample")
    #expect(results.rows.last?.awake == .manual)
    state.catalog.apps = []
    type("caffeinate")
    enter()
    state.links.items = [link]
    try await settle()
    #expect(!session.active)
    state.links.items = []
    try await search("caffeinate")
    try #require(results.current?.awake == .manual)
    state.links.items = [link]
    enter()
    #expect(!session.active)
    state.links.items = []
    try await search("防休眠 30m")
    editor.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: 0, length: 1))
    #expect(!launcher.sendTestKey(kVK_Return))
    editor.unmarkText()
    try await search("防休眠 30m")
    state.commands.setVisible(false, for: .awake)
    enter()
    #expect(!session.active)
    try await search("防休眠 2h")
    #expect(results.rows.isEmpty)
    try await search("恢复休眠")
    #expect(results.rows.isEmpty)
    try await search("2h")
    #expect(results.current?.title == "120 min")
    let submenu = try #require(menu.root.submenu)
    submenu.performActionForItem(at: submenu.indexOfItem(withTag: 120))
    #expect(menu.root.title.contains("02:00:00"))
    submenu.performActionForItem(at: submenu.numberOfItems - 1)
    #expect(power.live.isEmpty && !session.active)
  }
}
