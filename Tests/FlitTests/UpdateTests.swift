import AppKit
import Testing

@testable import Flit

private func published(_ tag: String, draft: Bool = false, beta: Bool = false) -> Release {
  Release(tag_name: tag, draft: draft, prerelease: beta, assets: [], body: nil)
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
  let base = "https://api.github.com/repos/yhen822-bit/FlitApp/releases/"
  for route in ["latest", "assets/42"] {
    #expect(try Transfer.endpoint(route).absoluteString == base + route)
  }
  for route in [
    "latest?x", "../FlitAppOther/releases/latest", "assets/0", "assets/1/../2",
    "assets/%32", "//example.org", "assets/2#extra",
  ] {
    #expect(throws: UpdateFailure.release) { try Transfer.endpoint(route) }
  }
  #expect(
    Transfer.redirect(
      URL(string: "https://api.github.com/repos/yhen822-bit/FlitAppOther/releases/assets/42"))
      == nil)
}
