import AppKit
import Testing

@testable import Flit

@Test func localizedHistoryMatchesOriginalFields() async {
  var entries = ClipKind.allCases.map {
    Clip(id: $0.rawValue, date: .now, text: "Café Iİı Σς ß ４9 👩🏽‍💻", kind: $0, bytes: 96)
  }
  for i in entries.indices {
    if entries[i].kind == .files { entries[i].paths = ["fixture/测试.txt"] }
    if entries[i].kind == .image {
      entries[i].format = "PNG"
      entries[i].dimensions = "123 × 456"
      entries[i].ocr = "invoice"
    }
    if entries[i].kind == .email { entries[i].name = "别名" }
  }
  for filter in HistoryFilter.allCases {
    for recognize in [true, false] {
      let candidates = filter.rows(entries, query: "", recognize: recognize).map(\.id)
      for query in ["", "cafe\u{301}", "i", "σ", "ss", "49", "４9", "👩🏽‍💻", "测试", "别名",
        "截图", "png", "123", "invoice", "missing"] + ClipKind.allCases.map(\.title)
      {
        let expected = entries.filter { clip in
          guard candidates.contains(clip.id) else { return false }
          var fields = [clip.name, clip.text, clip.kind.title] + clip.paths
          if clip.kind == .image {
            fields += [Strings.screenshotTerms, clip.format ?? ""]
            if recognize { fields.append(clip.ocr) }
            if clip.dimensions?.contains(query) == true { return true }
          }
          return query.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        #expect(filter.rows(entries, query: query, recognize: recognize).map(\.id) == expected.map(\.id))
      }
    }
  }
  let snapshot = entries
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return HistoryFilter.all.rows(snapshot, query: "i", recognize: true)
  }
  #expect(await cancelled.value.isEmpty)
}

@Test func historySnapshotChanges() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let config = ClipConfig()
  let now = Date()
  let payload = ClipPayload(items: [["public.utf8-plain-text": Data("one".utf8)]], text: "one")
  let first = try await store.insert(payload, config: config, now: now)[0]
  try await store.change(first.id, name: "renamed", pin: true)
  let other = ClipPayload(items: [["public.utf8-plain-text": Data("two".utf8)]], text: "two")
  let rows = try await store.insert(other, config: config, now: now.addingTimeInterval(1))
  #expect(rows.map(\.text) == ["one", "two"])
  let again = try await store.insert(payload, config: config, now: now.addingTimeInterval(2))
  #expect(again.count == 2 && again.first?.name == "renamed")
  #expect(try await !store.recordOCR(first, text: "stale"))
  try await store.erase(again.map(\.id))
  #expect(try await store.history().isEmpty)
  #expect(try await !store.recordOCR(first, text: "late"))
}

// Keep both windows off the desktop. Only simulate the parent's key status.
private final class HiddenHistoryPanel: NSPanel {
  override var isKeyWindow: Bool { true }
  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
  override func orderFront(_ sender: Any?) {}
  override func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {}
}

@Test @MainActor func sidePreviewFiltering() async throws {
  _ = NSApplication.shared
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let frame = CGRect(x: 0, y: 0, width: 320, height: 240)
  let parent = HiddenHistoryPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
  let panel = HiddenHistoryPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
  let side = SidePreview(window: panel)
  let view = try #require((panel.contentView as? NSBox)?.contentView as? NSImageView)
  func insert(_ width: Int) async throws -> String {
    let image = try #require(ShotImage.bitmap(width, 120).makeImage())
    let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    let payload = ClipPayload(items: [["public.png": png]], text: "")
    return try await store.insert(payload, config: ClipConfig())[0].id
  }
  let first = try await insert(240)
  let second = try await insert(120)
  let clips = try await store.history()
  let source = try #require(clips.first { $0.id == first })
  #expect(try await store.recordOCR(source, text: "invoice"))
  let updated = try await store.history()
  #expect(HistoryFilter.image.rows(updated, query: "invoice", recognize: true).map(\.id) == [first])
  #expect(HistoryFilter.image.rows(updated, query: "invoice", recognize: false).isEmpty)
  func select(_ id: String?) { side.select(id, parent: parent, frame: frame, store: store) }
  func wait(_ id: String) async throws {
    for _ in 0..<100 where side.displayed != id { try await Task.sleep(for: .milliseconds(10)) }
    try #require(side.displayed == id)
  }
  select(first)
  side.clear(whileFiltering: true)
  for _ in 0..<100 where view.image == nil { try await Task.sleep(for: .milliseconds(10)) }
  let original = try #require(view.image)
  #expect(side.displayed == nil)
  for _ in 0..<4 {
    side.clear(whileFiltering: true)
    select(first)
    #expect(view.image === original && side.displayed == first)
  }
  side.clear(whileFiltering: true)
  select(second)
  #expect(view.image == nil)
  try await wait(second)
  #expect(view.image !== original)
  side.hover(first, inside: true, at: CGPoint(x: -50000, y: -50000))
  try await wait(first)
  side.clear(whileFiltering: true)
  #expect(view.image == nil && side.displayed == nil)
  select(second)
  try await wait(second)
  side.clear(whileFiltering: true)
  select(nil)
  #expect(view.image == nil && side.displayed == nil)
  select(first)
  side.clear()
  try await store.erase([first, second])
  try await Task.sleep(for: .milliseconds(80))
  #expect(view.image == nil && side.displayed == nil)
  #expect(!parent.isVisible && !panel.isVisible)
}
