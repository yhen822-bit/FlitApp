import AppKit
import SwiftUI
import Carbon
import Testing
@testable import Flit

@Test func smartOrder() throws {
  let now = Date()
  for (group, prefix) in [(Strings.apps, "app:"), (Strings.links, "link:"),
    (Strings.commands, "window."), (Strings.chromeBookmarks, "bookmark:")] {
    var rank = Ranking()
    let items = ["Alpha", "Alpine", "Al"].map {
      ResultRow(id: prefix + $0, title: $0, subtitle: "", symbol: "", group: group)
    }
    func order(_ rows: [ResultRow], at date: Date) -> [String] {
      if group == Strings.chromeBookmarks {
        return Fuzzy.search(sections: [], query: "al", ranking: rank, now: date,
          prescored: rows.map { ($0, Fuzzy.score("al", in: $0.title.lowercased())! - 5) }).map(\.title)
      }
      return Fuzzy.search(rows, query: "al", ranking: rank, now: date).map(\.title)
    }
    let pair = Array(items.prefix(2))
    #expect(order(pair, at: now).first == "Alpha")
    for _ in 0..<3 { rank.smart.record(items[1].id, query: "al", now: now) }
    #expect(order(pair, at: now).first == "Alpine")
    #expect(order(items, at: now).first == "Al")
    #expect(order([items[0]], at: now) == ["Alpha"])
    #expect(order(pair, at: now.addingTimeInterval(80 * 86400)).first == "Alpha")
    rank.smart.enabled = false
    rank.smart.record(items[0].id, query: "al", now: now)
    #expect(rank.smart.choices.count == 3)
    #expect(order(pair, at: now).first == "Alpha")
    rank.smart.enabled = true
    for _ in 0..<4 { rank.smart.record(items[0].id, query: "al", now: now) }
    #expect(order(pair, at: now).first == "Alpha")
  }
}

@Test @MainActor func smartStorage() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  var legacy = Ranking()
  legacy.aliases["sample"] = "foo"
  legacy.disabled.insert("off")
  legacy.history["sample"] = [.init(query: "legacy", time: .now)]
  try await store.save(["ranking": legacy], scope: "apps")
  let writes = PendingWrites()
  let catalog = AppCatalog(writes: writes, systemOnly: true)
  try await catalog.attach(store)
  #expect(catalog.ranking.boost("sample", query: "legacy", now: .now) > 0.5)
  let late = catalog.success("link:SecretName", query: "测试")
  for query in ["", "a b", "a@b", "123", "https://example.invalid", "verylongword"] {
    catalog.success("link:SecretName", query: query)()
  }
  late()
  await writes.finish()
  let reopened = try await Storage.open(at: root)
  let rank = try await reopened.loadRanking()
  #expect(rank.smart.choices.count == 1)
  #expect(rank.smart.weights("测试", now: .now)[rank.smart.target("link:SecretName")] != nil)
  let json = String(decoding: try JSONEncoder().encode(rank), as: UTF8.self)
  for word in ["SecretName", "测试", "legacy", "example.invalid"] { #expect(!json.contains(word)) }
  catalog.configureLearning(enabled: false, clear: true)
  late()
  await writes.finish()
  let cleared = try await reopened.loadRanking()
  #expect(!cleared.smart.enabled && cleared.smart.choices.isEmpty && cleared.history.isEmpty)
  #expect(cleared.aliases == legacy.aliases && cleared.disabled == legacy.disabled)
}

@Test func smartBounds() {
  var learning = Learning()
  for _ in 0..<520 { learning.record("settings", query: "set", now: .now) }
  #expect(learning.choices.count == 512)
  learning.prune(Date.now.addingTimeInterval(91 * 86400))
  #expect(learning.choices.isEmpty)
}

@Test @MainActor func smartRefresh() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try search.showWithoutTakingFocus()
  let catalog = search.state.catalog
  catalog.apps = ["Alpha", "Alpine"].map {
    IndexedApp(id: $0, name: $0, version: "1", url: Bundle.main.bundleURL, terms: [$0.lowercased()])
  }
  search.replace("al")
  try await search.settle { search.results.rows.first?.title == "Alpha" }
  try #require(search.key(kVK_DownArrow))
  #expect(search.results.current?.title == "Alpine")
  for _ in 0..<3 {
    catalog.ranking.record("Alpine", query: "al")
    catalog.changed?()
  }
  try await search.settle { search.results.rows.first?.title == "Alpine" }
  #expect(search.results.current?.title == "Alpine")
  if let dir = ProcessInfo.processInfo.environment["FLIT_SMART_PREVIEW"] {
    search.launcher.hide()
    search.launcher.toggle()
    search.launcher.search.stringValue = "al"
    search.launcher.update()
    try await search.settle { search.results.rows.first?.title == "Alpine" }
    for dark in [false, true] {
      try await search.launcher.writePreview(
        to: URL(fileURLWithPath: dir).appending(path: dark ? "dark.png" : "light.png"), dark: dark)
    }
  }
}

@Test @MainActor func smartSettingsPreview() async throws {
  guard let dir = ProcessInfo.processInfo.environment["FLIT_SMART_PREVIEW"] else { return }
  let search = try BookmarkSearch()
  defer { search.clean() }
  search.state.settingsPage = .launcher
  let window = NSWindow(contentViewController: NSHostingController(
    rootView: SettingsView(state: search.state).defaultAppStorage(Preferences.current)))
  window.isReleasedWhenClosed = false
  defer { window.close() }
  window.setContentSize(NSSize(width: 812, height: 636))
  let view = try #require(window.contentView)
  for dark in [false, true] {
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    try await Task.sleep(for: .milliseconds(300))
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try #require(rep.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: dir).appending(
      path: dark ? "settings-dark.png" : "settings-light.png"))
  }
}
