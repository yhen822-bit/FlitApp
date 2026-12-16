import AppKit
import Testing

@testable import Flit

private func published(_ tag: String, draft: Bool = false, beta: Bool = false) -> Release {
  Release(tag_name: tag, draft: draft, prerelease: beta, assets: [])
}

@Test func stableUpgradeOnly() throws {
  #expect(try published("v0.10.0").newer(than: "0.9.9"))
  #expect(try !published("0.2.4").newer(than: "0.2.4"))
  #expect(try !published("v0.2.3").newer(than: "0.2.4"))
  for release in [
    published("1.0.0", draft: true), published("1.0.0", beta: true),
    published("1.0.0-rc"), published("1.0"), published("1.02.0"), published("1.0.0/.."),
  ] {
    #expect(throws: UpdateFailure.release) { try release.newer(than: "0.2.4") }
  }
  #expect(throws: UpdateFailure.release) { try published("1.0.0").asset() }
}

@Test func freshAssetRequest() throws {
  let valid = try #require(
    Transfer.redirect(URL(string: "https://release-assets.githubusercontent.com/file")))
  #expect(valid.value(forHTTPHeaderField: "Authorization") == nil)
  for target in [
    "http://objects.githubusercontent.com", "https://objects.githubusercontent.com.bad.org",
    "https://objects.githubusercontent.com:8080", "https://user@objects.githubusercontent.com",
  ] {
    #expect(Transfer.redirect(URL(string: target)) == nil)
  }
}

@Test func updateHashBoundToFilename() throws {
  let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  try Data("abc".utf8).write(to: file)
  let checksum = Data(
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  Flit-1.0.0-arm64.dmg\n".utf8)
  try published("1.0.0").verify(file, checksum: checksum)
  #expect(throws: UpdateFailure.checksum) {
    try published("1.0.1").verify(file, checksum: checksum)
  }
  try Data("abd".utf8).write(to: file)
  #expect(throws: UpdateFailure.checksum) {
    try published("1.0.0").verify(file, checksum: checksum)
  }
}

@Test @MainActor func updateTokenExcluded() {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString("github_pat_fixtureOnly", forType: .string)
  #expect(Board.snapshot(board) == nil)
  #expect(Board.linkText(board, expected: board.changeCount) == nil)
}

@Test func anonymousRateLimit() throws {
  let now = Date(timeIntervalSince1970: 1000)
  func limit(_ code: Int, _ headers: [String: String]) throws -> Date? {
    let response = try #require(
      HTTPURLResponse(
        url: URL(string: "https://example.org")!,
        statusCode: code, httpVersion: nil, headerFields: headers))
    return RateLimit(response, now: now)?.until
  }
  #expect(try limit(429, ["retry-after": "120"]) == now.addingTimeInterval(120))
  #expect(
    try limit(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "2000"])
      == now.addingTimeInterval(1000))
  #expect(try limit(403, [:]) == now.addingTimeInterval(60))
  #expect(try limit(200, [:]) == nil)
}

@Test func exactPublicReleaseEndpoints() throws {
  let base = "https://github.com/yhen822-bit/FlitApp/releases/"
  #expect(Transfer.base == base)
  #expect(try Transfer.tag(from: base + "tag/v1.2.3") == "v1.2.3")
  for location in [
    base + "tag/v1.2.3?x", base + "tag/v1.2.3#x", base + "tag/v1.2.3-rc",
    base + "tag/v%31.2.3", base + "tag/v1.2.3/../v1.2.4",
    "https://github.com/yhen822-bit/Other/releases/tag/v1.2.3",
    "https://github.com@evil.org/yhen822-bit/FlitApp/releases/tag/v1.2.3",
    "http://github.com/yhen822-bit/FlitApp/releases/tag/v1.2.3",
  ] {
    #expect(throws: UpdateFailure.release) { try Transfer.tag(from: location) }
  }
  let name = "Flit-1.2.3-arm64.dmg"
  for route in ["assets/42", "download/v1.2.2/" + name, "download/v1.2.3/" + name + "?x"] {
    let asset = Release.Asset(name: name, url: URL(string: base + route)!, size: 10)
    let release = Release(tag_name: "v1.2.3", draft: false, prerelease: false, assets: [asset])
    #expect(throws: UpdateFailure.release) { try release.asset() }
  }
  #expect(Transfer.redirect(URL(string: base + "assets/42")) == nil)
}

@Test func publicScheduleSurvivesRestart() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let now = Date(timeIntervalSince1970: 1000)
  defaults.set(now, forKey: "updateCheck")
  defaults.set(now.addingTimeInterval(5000), forKey: "updateRetryAfter")
  let schedule = UpdateSchedule(defaults: defaults)
  #expect(schedule.due(now: now))
  schedule.started(now: now)
  #expect(!schedule.due(now: now.addingTimeInterval(86399)))
  #expect(schedule.due(now: now.addingTimeInterval(86400)))
  let response = try #require(HTTPURLResponse(url: URL(string: Transfer.base)!,
    statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "Thu, 01 Jan 1970 02:00:00 GMT"]))
  let download = try #require(RateLimit(response, now: now))
  #expect(download.until.timeIntervalSince1970 == 7200)
  schedule.record(download, checking: false, now: now)
  let restored = UpdateSchedule(defaults: try #require(UserDefaults(suiteName: suite)))
  #expect(restored.limit(.downloads, now: now) != nil)
  #expect(restored.limit(.latest, now: now) == nil)
  #expect(!restored.due(now: download.until))
  #expect(restored.limit(.downloads, now: download.until) == nil)
  let limit = RateLimit(endpoint: .latest, until: now.addingTimeInterval(60))
  restored.record(limit, checking: true, now: now)
  #expect(!restored.due(now: now))
  #expect(restored.limit(.latest, now: limit.until) == nil)
  #expect(!restored.due(now: limit.until))
  #expect(restored.due(now: now.addingTimeInterval(3600)))
}

@Test @MainActor func updateConsentMigration() throws {
  try #require(Preferences.testSuite != nil)
  let defaults = Preferences.current
  defer {
    defaults.removeObject(forKey: "automaticUpdates")
    defaults.removeObject(forKey: "installWhenIdle")
  }
  for daily in [true, false] {
    defaults.set(daily, forKey: "automaticUpdates")
    let updates = Updates()
    #expect(updates.automatic == daily)
    #expect(!updates.autoInstall)
    updates.autoInstall = true
    #expect(Updates().automatic && Updates().autoInstall)
    updates.automatic = false
    #expect(!Updates().autoInstall && !Updates().automatic)
  }
}

@Test func releaseBodyIsInertAndTagBound() throws {
  let url = URL(string: Transfer.base + "tag/v0.2.12")!
  func parse(_ content: String, path: String? = nil) throws -> String {
    let page = """
      <html><head><meta property="og:url" content="\(path ?? url.path)"></head>
      <body><div data-test-selector="body-content">\(content)</div><p>Assets</p></body></html>
      """
    return try Transfer.parseNotes(Data(page.utf8), url: url)
  }
  let html = """
    <h2>剪贴板图片侧边预览</h2><ul><li>按 ↑↓</li><li>查看 ⌘Y</li></ul>
    <p>浅色 &amp; 深色<br>支持 <a href="https://example.org">Apple Silicon</a></p>
    <script>alert(1)</script><img src="https://example.org/x"><style>body{}</style>
    """
  #expect(try parse(html) == "剪贴板图片侧边预览\n• 按 ↑↓\n• 查看 ⌘Y\n浅色 & 深色\n支持 Apple Silicon")
  #expect(throws: UpdateFailure.release) { try parse(html, path: "/tag/v0.2.13") }
  #expect(throws: UpdateFailure.unavailable) { try parse("  <br> ") }
  for code in [403, 429, 302, 404] {
    let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
      headerFields: ["Content-Type": "text/html"])!
    #expect(throws: UpdateFailure.network) { try Transfer.validateNotes(response, url: url) }
  }
}

@Test @MainActor func notesRetriesCacheAndSwitch() async {
  let notes = ReleaseNotes()
  let tag = "v0.2.12"
  await notes.load(tag) { _ in throw URLError(.timedOut) }
  #expect(notes.state(for: tag) == .failed)
  await notes.load(tag) { _ in throw UpdateFailure.unavailable }
  #expect(notes.state(for: tag) == .unavailable)
  await notes.load(tag) { _ in "更新内容" }
  await notes.load(tag) { _ in Issue.record("Cache miss"); return "" }
  #expect(notes.state(for: tag) == .ready("更新内容"))
  let (started, signal) = AsyncStream<Void>.makeStream()
  let (resume, unblock) = AsyncStream<Void>.makeStream()
  let late = Task {
    await notes.load("v0.2.13") { _ in
      signal.finish()
      for await _ in resume {}
      return "旧请求"
    }
  }
  for await _ in started {}
  await notes.load("v0.2.14") { _ in "新版本" }
  unblock.finish()
  await late.value
  #expect(notes.state(for: "v0.2.13") == .loading)
  #expect(notes.state(for: "v0.2.14") == .ready("新版本"))
  #expect(notes.state(for: tag) == .ready("更新内容"))
}
