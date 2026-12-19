import CryptoKit
import Foundation
import Testing

@testable import Flit

@Test func bookmarkColdIdentityAndProfileOwnership() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let profiles = ["Default", "Profile 2", "Profile 10"]
  let addresses = (0..<256).map { "https://example.invalid/\($0)?q=%E4%B8%AD" }
  for (i, name) in profiles.enumerated() {
    let folder = root.appending(path: name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let label = ["指南", "Guide", "カフェ"][i]
    let nodes = addresses.map { ["name": label, "url": $0] }
    let data = try JSONSerialization.data(withJSONObject: ["roots": ["bar": ["children": nodes]]])
    for filename in ChromeBookmarks.files {
      try data.write(to: folder.appending(path: filename))
    }
  }
  let source = BookmarkSource()
  let first = await source.read(root: root)
  let index = BookmarkIndex(first.entries)
  #expect(index.total == 1536 && index.entries.count == 256)
  for address in addresses {
    let legacy = SHA256.hash(data: Data(address.utf8)).prefix(12)
      .map { String(format: "%02x", $0) }.joined()
    let entry = try #require(index.entry(forRow: "bookmark:" + legacy))
    #expect(entry.bookmark.title == "指南" && entry.profiles == profiles)
    #expect(entry.terms.contains("guide") && entry.terms.contains("カフェ"))
  }
  let warm = await source.read(root: root)
  #expect(warm.unchanged && warm.entries == first.entries)
  try FileManager.default.removeItem(at: root.appending(path: "Profile 2"))
  let updated = BookmarkIndex(await source.read(root: root).entries)
  #expect(updated.entries.allSatisfy { $0.profiles == ["Default", "Profile 10"] })
  #expect(updated.matches("guide").isEmpty && index.matches("guide").count == 50)
}

@Test func cancelledBookmarkBuildDoesNotExposeRows() async {
  let entry = BookmarkFixture.entry("Example", "https://example.invalid/")
  let result = await Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return BookmarkIndex([entry])
  }.value
  #expect(result.isEmpty && result.matches("example").isEmpty)
  #expect(result.entry(forRow: BookmarkIndex.prefix + entry.bookmark.id) == nil)
}
