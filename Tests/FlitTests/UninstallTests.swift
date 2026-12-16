import Foundation
import Testing

@testable import Flit

@Test func uninstallOnlyReviewedFiles() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  let library = root.appending(path: "Library")
  let caches = library.appending(path: "Caches")
  let logs = library.appending(path: "Logs")
  try fm.createDirectory(at: caches, withIntermediateDirectories: true)
  try fm.createDirectory(at: logs, withIntermediateDirectories: true)
  let unrelated = caches.appending(path: "org.example.fixture.extra")
  try Data().write(to: unrelated)
  func make(_ id: String) throws -> IndexedApp {
    let url = root.appending(path: id + ".app")
    let contents = url.appending(path: "Contents")
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
    try PropertyListEncoder().encode(plist).write(to: contents.appending(path: "Info.plist"))
    try Data().write(to: caches.appending(path: id))
    try fm.createSymbolicLink(at: logs.appending(path: id), withDestinationURL: unrelated)
    return IndexedApp(id: id, name: id, version: "1", url: url, terms: [])
  }
  let first = try make("org.example.fixture")
  let second = try make("org.example.second")
  let a = try #require(UninstallPlan(first, library: library))
  let b = try #require(UninstallPlan(second))
  #expect(a.leftovers.map(\.url) == [caches.appending(path: first.id)])
  #expect(b.leftovers.isEmpty)
  var moved: [URL] = []
  let chosen: Set<URL> = [unrelated, caches.appending(path: first.id)]
  let busy = a.execute(selected: chosen, running: [first.id]) { moved.append($0.url) }
  #expect(busy == [first.url] && moved.isEmpty)
  let denied = a.execute(selected: chosen, running: []) { _ in
    throw CocoaError(.fileWriteNoPermission)
  }
  #expect(denied == [first.url])
  for plan in [a, b] {
    let failures = plan.execute(selected: chosen, running: []) { moved.append($0.url) }
    #expect(failures.isEmpty)
  }
  #expect(moved == [first.url, caches.appending(path: first.id), second.url])
  try fm.moveItem(at: first.url, to: root.appending(path: "old.app"))
  try fm.createSymbolicLink(at: first.url, withDestinationURL: second.url)
  let rejected = a.execute(selected: chosen, running: []) { _ in Issue.record("Unexpected move") }
  #expect(rejected == [first.url])
  #expect(UninstallPlan(first) == nil)
  #expect(UninstallPlan(try make("com.apple.fixture")) == nil)
  #expect(UninstallPlan(try make("COM.Apple.other")) == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FLIT_TEST_TRASH"] == "1"))
func disposableTrashRoundTrip() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  let url = root.appending(path: "Flit-Fixture-" + UUID().uuidString + ".app")
  let contents = url.appending(path: "Contents")
  try fm.createDirectory(at: contents, withIntermediateDirectories: true)
  let id = "org.example.flit.disposable"
  let info = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
  try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
  let plan = try #require(
    UninstallPlan(IndexedApp(id: id, name: id, version: "1", url: url, terms: [])))
  let destination = try #require(try plan.bundle.move())
  #expect(!fm.fileExists(atPath: url.path))
  try fm.moveItem(at: destination, to: url)
  #expect(TrashCandidate(url) == plan.bundle)
}
