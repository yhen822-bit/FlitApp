import Foundation
import Testing

@testable import Flit

@Test @MainActor func reviewProfiles() async throws {
  let h = try UpdateHome.make()
  defer { h.clean() }
  h.defaults.set(true, forKey: Bookmarks.key)
  // A user who chose that every launch reads.
  h.defaults.set(false, forKey: Bookmarks.onDemandKey)
  let model = Bookmarks(
    defaults: h.defaults, root: h.root,
    connect: { url in
      if url.deletingLastPathComponent().lastPathComponent == "Default" {
        Thread.sleep(forTimeInterval: 0.15)
      }
      return try Connection.forReading(url)
    })
  let u = "https://fixture.invalid/"
  let b = Bookmark(name: "Main", address: u)!
  let a = BookmarkIndex.Entry(bookmark: b, terms: b.matchingTerms, profiles: ["Default"])
  let p = BookmarkIndex.Entry(bookmark: b, terms: b.matchingTerms, profiles: ["Profile 1"])
  for (name, c) in [("Default", BookmarkFixture.Ink.red), ("Profile 1", .green)] {
    let d = h.root.appending(path: name)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    try BookmarkFixture.favicons([.init(u, png: c.png)]).write(to: d.appending(path: "Favicons"))
  }
  model.adopt([a, p])
  let k = model.index.rows[0].id
  await model.icons.load(model.icons.request(for: k)!)
  #expect(model.icons.image(for: k).flatMap(BookmarkFixture.color) == .red)
  model.adopt([p])
  await model.icons.load(model.icons.request(for: k)!)
  #expect(model.icons.image(for: k).flatMap(BookmarkFixture.color) == .green)
  let fileDB = h.root.appending(path: "Profile 1/Favicons")
  try BookmarkFixture.favicons([.init(u, png: BookmarkFixture.Ink.blue.png)]).write(
    to: fileDB, options: .atomic)
  await model.icons.load(model.icons.request(for: k)!)
  #expect(model.icons.image(for: k).flatMap(BookmarkFixture.color) == .blue)
  model.adopt([a])
  let stale = model.icons.request(for: k)!
  let flight = Task { await model.icons.load(stale) }
  for _ in 0..<100 where model.icons.pending == 0 { await Task.yield() }
  #expect(model.icons.pending == 1)
  try await Task.sleep(for: .milliseconds(30))
  model.adopt([p])
  await model.icons.load(model.icons.request(for: k)!)
  await flight.value
  #expect(model.icons.image(for: k).flatMap(BookmarkFixture.color) == .blue)
  model.adopt([a])
  await model.icons.load(stale)
  #expect(model.icons.image(for: k) == nil)
  await model.icons.load(model.icons.request(for: k)!)
  #expect(model.icons.image(for: k).flatMap(BookmarkFixture.color) == .red)
  let x = BookmarkIndex([a, .init(bookmark: b, terms: ["xyzold"])])
  let y = BookmarkIndex([a, .init(bookmark: b, terms: ["xyznew"])])
  #expect(x != y && x.matches("xyzold").count == 1 && y.matches("xyzold").isEmpty)
  let file = h.root.appending(path: "Default/AccountBookmarks")
  try BookmarkFixture.account.write(to: file)
  await model.refresh()
  #expect(model.index.entries.count == 4)
  model.setEnabled(false)
  try Data("bad".utf8).write(to: file)
  model.setEnabled(true)
  await model.refresh()
  #expect(model.index.entries.isEmpty)
  model.setEnabled(false)
}
@Test @MainActor func reviewUpdate() async throws {
  let h = try UpdateHome.make(installWhenIdle: true)
  defer { h.clean() }
  try h.defaults.write(
    PendingInstall(id: UUID(), tag: "v0.2.17", source: .automatic), key: "updatePending")
  let r = UpdateRig.make(h)
  r.schedule.record(
    RateLimit(endpoint: .latest, until: r.clock.addingTimeInterval(600)), checking: true,
    now: r.clock)
  r.updates.tick()
  await r.settle()
  #expect(r.checks == 0 && r.schedule.limit(.latest, now: r.clock) != nil)
  let clock = r.clock
  var reads = 0
  r.updates.now = {
    reads += 1
    return clock
  }
  r.updates.automatic = false
  r.updates.start()
  let first = reads
  try await Task.sleep(for: .milliseconds(2250))
  #expect(reads == first)
  r.updates.suspend()
}
@Test @MainActor func reviewOffDuringRestore() async throws {
  let h = try UpdateHome.make(installWhenIdle: true)
  defer { h.clean() }
  try h.defaults.write(
    PendingInstall(id: UUID(), tag: "v0.2.17", source: .automatic), key: "updatePending")
  let r = UpdateRig.make(h)
  let (requests, answer) = AsyncStream<Void>.makeStream()
  r.updates.fetchLatest = { _, _ in
    r.checks += 1
    for await _ in requests {}
    return published()
  }
  r.updates.tick()
  await r.wait { r.checks == 1 }
  r.updates.autoInstall = false
  await r.wait { r.request == nil }
  answer.finish()
  await r.wait { r.updates.waiting || !r.updates.busy }
  #expect(
    !r.updates.autoInstall && !r.updates.busy && !r.updates.waiting && r.stages.isEmpty
      && r.request == nil)
  r.updates.task?.cancel()
  await r.settle()
}
@Test func reviewFiles() async throws {
  let h = try UpdateHome.make()
  defer { h.clean() }
  let d = h.root.appending(path: "Default")
  try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
  let f = d.appending(path: "Bookmarks")
  let target = h.root.appending(path: "unrelated")
  try BookmarkFixture.account.write(to: target)
  try FileManager.default.createSymbolicLink(at: f, withDestinationURL: target)
  let outside = h.root.appending(path: "unlisted")
  try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
  try BookmarkFixture.account.write(to: outside.appending(path: "Bookmarks"))
  try FileManager.default.createSymbolicLink(
    at: h.root.appending(path: "Profile 1"), withDestinationURL: outside)
  let store = outside.appending(path: "Favicons")
  try BookmarkFixture.favicons([.init("https://fixture.invalid/", png: BookmarkFixture.Ink.red.png)]
  ).write(to: store)
  let link = d.appending(path: "Favicons")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: store)
  #expect(throws: (any Error).self) { try Connection.forReading(link) }
  #expect(throws: (any Error).self) {
    try Connection.forReading(h.root.appending(path: "Profile 1/Favicons"))
  }
  let s = BookmarkSource()
  #expect(await s.read(root: h.root).entries.isEmpty)
  try FileManager.default.removeItem(at: f)
  try BookmarkFixture.account.write(to: f)
  #expect(await s.read(root: h.root).entries.count == 4)
  let leaf = #"{"url":"https://x.invalid/"}"#
  try Data(
    (#"{"roots":{"other":{"children":["#
      + Array(repeating: leaf, count: 60001).joined(separator: ",") + "]}}}").utf8
  ).write(to: f)
  let x = await s.read(root: h.root)
  let y = await s.read(root: h.root)
  #expect(x.entries.count == 4 && y.entries.count == 4 && x.truncated && y.truncated && y.unchanged)
}
@Test @MainActor func verifyLateRollback() async throws {
  let h = try UpdateHome.make(installWhenIdle: true)
  defer { h.clean() }
  try h.defaults.write(
    PendingInstall(id: UUID(), tag: "v0.2.17", source: .automatic, helper: getpid()),
    key: "updatePending")
  let newer = UpdateRig.make(h, current: "0.2.17")
  newer.updates.tick()
  await newer.settle()
  #expect(newer.request != nil && newer.notices.isEmpty && newer.updates.events.isEmpty)
  let old = UpdateRig.make(h)
  old.updates.failedLaunch()
  old.latest = published()
  old.updates.autoInstall = true
  await old.wait { old.updates.waiting || !old.updates.busy }
  #expect(old.updates.blocked == "v0.2.17" && old.stages.isEmpty)
  old.updates.task?.cancel()
  await old.settle()
}

@Test @MainActor func aliasOnlyChangeRefreshesVisibleQuery() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try search.showWithoutTakingFocus()
  try await search.enable()
  let account = search.root.appending(path: "Default/AccountBookmarks")
  func replace(_ title: String) throws {
    try BookmarkFixture.bar([BookmarkFixture.page(title, "https://docs.example.invalid/guide")])
      .write(to: account, options: .atomic)
  }
  try replace("xyzold")
  await search.bookmarks.refresh()
  search.replace("xyzold")
  try await search.settle { search.results.rows.contains { $0.title == "Zeta Docs" } }
  try replace("xyznew")
  await search.bookmarks.refresh()
  try await search.settle { !search.results.rows.contains { $0.title == "Zeta Docs" } }
  #expect(search.bookmarks.index.matches("xyznew").count == 1)
}
