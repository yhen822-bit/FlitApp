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
  var focused = true
  var presented: [NSSize] = []
  override var isKeyWindow: Bool { focused }
  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
  override func orderFront(_ sender: Any?) {
    if let view = (contentView as? NSBox)?.contentView as? NSImageView, let image = view.image {
      presented.append(image.size)
    }
  }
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
  // An older decode must never replace the final selection.
  panel.presented.removeAll()
  for _ in 0..<5 {
    select(first)
    select(second)
  }
  try await wait(second)
  try await Task.sleep(for: .milliseconds(70))
  #expect(panel.presented == [NSSize(width: 120, height: 120)])
  #expect(side.displayed == second)

  // Leaving before the hover deadline keeps the keyboard selection.
  let point = CGPoint(x: -50000, y: -50000)
  side.hover(first, inside: true, at: point)
  try await Task.sleep(for: .milliseconds(75))
  side.hover(first, inside: false, at: point)
  try await Task.sleep(for: .milliseconds(260))
  #expect(side.displayed == second && panel.presented.allSatisfy { $0.width == 120 })

  // Crossing the dwell threshold must not discard the selected image during coalescing.
  let retained = try #require(view.image)
  panel.presented.removeAll()
  let entered = ContinuousClock.now
  side.hover(first, inside: true, at: point)
  try await Task.sleep(for: .milliseconds(255))
  if entered.duration(to: .now) < .milliseconds(280) {
    side.hover(first, inside: false, at: point)
    #expect(view.image === retained && panel.presented.isEmpty)
  } else {
    select(second)
    try await wait(second)
  }

  // A settled hover is temporary. Leaving restores the keyboard target.
  let start = ContinuousClock.now
  side.hover(first, inside: true, at: point)
  try await wait(first)
  #expect(start.duration(to: .now) >= .milliseconds(250))
  side.hover(first, inside: false, at: point)
  try await wait(second)
  #expect(panel.presented.suffix(2).map(\.width) == [240, 120])

  // Keyboard movement or closing the panel invalidates a pending hover.
  panel.presented.removeAll()
  side.hover(first, inside: true, at: point)
  select(second)
  try await Task.sleep(for: .milliseconds(310))
  #expect(side.displayed == second && panel.presented.allSatisfy { $0.width == 120 })
  panel.presented.removeAll()
  side.hover(first, inside: true, at: point)
  side.clear()
  try await Task.sleep(for: .milliseconds(310))
  #expect(panel.presented.isEmpty && view.image == nil)

  // A hover that matures after focus loss must not order the side panel.
  select(nil)
  side.hover(first, inside: true, at: point)
  parent.focused = false
  try await Task.sleep(for: .milliseconds(320))
  #expect(panel.presented.isEmpty)
  side.clear()
  select(first)
  try await Task.sleep(for: .milliseconds(80))
  #expect(panel.presented.isEmpty)
  side.clear()
  parent.focused = true
  select(second)
  side.clear()
  try await Task.sleep(for: .milliseconds(80))
  #expect(panel.presented.isEmpty && side.displayed == nil)

  select(first)
  side.clear()
  try await store.erase([first, second])
  select(first)
  try await Task.sleep(for: .milliseconds(80))
  #expect(view.image == nil && side.displayed == nil)
  #expect(panel.presented.isEmpty && !parent.isVisible && !panel.isVisible)
}

@Test @MainActor func sidePreviewPreservesAlphaAndOrientation() async throws {
  _ = NSApplication.shared
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let frame = CGRect(x: 0, y: 0, width: 320, height: 240)
  let parent = HiddenHistoryPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
  let panel = HiddenHistoryPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
  let side = SidePreview(window: panel)
  let view = try #require((panel.contentView as? NSBox)?.contentView as? NSImageView)
  let ctx = try ShotImage.bitmap(1280, 640)
  ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
  ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 640))
  let source = try #require(ctx.makeImage())
  for (type, orientation) in [("public.png", 1), ("public.jpeg", 6)] {
    let data = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(dest, source, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    try #require(CGImageDestinationFinalize(dest))
    let payload = ClipPayload(items: [[type: data as Data]], text: "")
    let id = try await store.insert(payload, config: ClipConfig())[0].id
    side.select(id, parent: parent, frame: frame, store: store)
    for _ in 0..<100 where side.displayed != id { try await Task.sleep(for: .milliseconds(10)) }
    try #require(side.displayed == id)
    let image = try #require(view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #expect(image.width == (orientation == 1 ? 640 : 320))
    #expect(image.height == (orientation == 1 ? 320 : 640))
    if type == "public.png" {
      let color = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 100, y: 100))
      #expect(abs(color.alphaComponent - 0.5) < 0.02)
    }
  }
  side.clear()
}
