import SwiftUI
import Testing

@testable import Flit

@MainActor
private func fixture(_ format: NSBitmapImageRep.FileType = .png) throws -> Data {
  let bitmap = try #require(NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 360, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  let gradient = try #require(NSGradient(starting: .systemIndigo, ending: .systemTeal))
  gradient.draw(in: NSRect(x: 0, y: 0, width: 640, height: 360), angle: 35)
  NSString(string: "Flit").draw(at: NSPoint(x: 180, y: 78), withAttributes: [
    .font: NSFont.systemFont(ofSize: 164, weight: .bold), .foregroundColor: NSColor.white,
  ])
  return try #require(bitmap.representation(using: format, properties: [:]))
}

@Test @MainActor func imageRoundTripWithText() async throws {
  let board = NSPasteboard.withUniqueName()
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  for (type, format) in [("public.png", NSBitmapImageRep.FileType.png), ("public.tiff", .tiff),
                         ("public.jpeg", .jpeg), ("com.compuserve.gif", .gif)] {
    let data = try fixture(format)
    let item = NSPasteboardItem()
    item.setString("https://example.org", forType: .string)
    item.setData(data, forType: .init(type))
    board.clearContents()
    #expect(board.writeObjects([item]))
    #expect(Board.snapshot(board, limit: 30) == nil)
    #expect(Board.snapshot(board, limit: data.count)?.imageData == data)
    let payload = try #require(Board.snapshot(board))
    let rows = try await store.insert(payload, config: ClipConfig())
    let clip = try #require(rows.first)
    #expect(clip.kind == .image && clip.dimensions == "640 × 360")
    let reopened = try await Storage.open(at: root)
    let thumb = try await reopened.previewData(clip.id, large: false)
    #expect(NSBitmapImageRep(data: thumb)?.pixelsWide == 96)
    let saved = try await reopened.folder(clip.id).appending(path: "content.plist")
    let content = try Data(contentsOf: saved)
    #expect(clip.bytes == content.count + thumb.count)
    let preview = try await reopened.previewData(clip.id, large: true)
    #expect(NSBitmapImageRep(data: preview)?.pixelsWide == 640)
    let restored = try await reopened.payload(clip.id)
    #expect(Board.write(restored, board: board) != nil)
    #expect(board.data(forType: .init(type)) == data)
    #expect(Board.snapshot(board)?.fingerprint() == clip.id)
  }
  #expect(throws: HistoryError.self) { try Media.png(Data([1]), maxSize: 96) }
}

@Test @MainActor func finderReferencesAndFailures() async throws {
  let board = NSPasteboard.withUniqueName()
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
  defer { board.releaseGlobally(); try? fm.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let image = root.appending(path: "测试 #1.png")
  let folder = root.appending(path: "Demo folder")
  let data = try fixture()
  try data.write(to: image)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  for selection in [[image], [folder], [image, folder]] {
    board.clearContents()
    let items = selection.map { url in
      let item = NSPasteboardItem()
      item.setString(url.path, forType: .string)
      item.setData(data, forType: .png)
      item.setString(url.absoluteString, forType: .fileURL)
      return item
    }
    #expect(board.writeObjects(items))
    let payload = try #require(Board.snapshot(board))
    #expect(payload.files == selection.map(\.path))
    #expect(payload.imageData == nil && payload.text.isEmpty)
    let clips = try await store.insert(payload, config: ClipConfig())
    let clip = try #require(clips.first)
    #expect(clip.kind == .files && clip.bytes < data.count)
    let query = selection.last!.lastPathComponent
    let matches = HistoryFilter.files.rows(clips, query: query, recognize: false)
    #expect(matches.first?.id == clip.id && matches.first?.iconPath == selection.first?.path)
    #expect(matches.first?.subtitle == Strings.fileCount(selection.count))
    let reopened = try await Storage.open(at: root)
    let restored = try await reopened.payload(clip.id)
    #expect(await restored.fileProblem(expected: clip.paths) == nil)
    #expect(Board.write(restored, board: board) != nil)
    #expect(board.pasteboardItems?.count == selection.count)
    #expect(Board.snapshot(board)?.files == clip.paths)
    #expect(board.data(forType: .png) == nil)
    if selection.count == 2 {
      try fm.removeItem(at: image)
      #expect(await restored.fileProblem(expected: clip.paths)?.contains("1 项") == true)
      try fm.removeItem(at: folder)
      #expect(await restored.fileProblem(expected: clip.paths)?.contains("2 项") == true)
    }
  }
  board.clearContents()
  board.setString("https://example.org", forType: .fileURL)
  #expect(Board.snapshot(board) == nil)
}

@Test @MainActor func screenshotHistoryPolicy() async throws {
  try #require(Preferences.testSuite != nil)
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let model = Clipboard()
  let store = try await Storage.open(at: root)
  model.store = store
  let png = try fixture()
  model.copiedScreenshot(png, source: "com.apple.Passwords", secure: false)
  model.copiedScreenshot(png, source: "fixture", secure: true)
  try await Task.sleep(for: .milliseconds(50))
  #expect(model.entries.isEmpty)
  model.copiedScreenshot(png, source: "fixture", secure: false)
  for _ in 0..<100 where model.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
  let clip = try #require(model.entries.first)
  #expect(clip.kind == .image)
  let payload = try await store.payload(clip.id)
  #expect(payload.imageData == png)
  let again = try await store.insert(payload, config: ClipConfig())
  #expect(again.count == 1)
}

@Test @MainActor func historyCategoryAndSelection() throws {
  let entries = ClipKind.allCases.map { kind in
    Clip(id: kind.rawValue, date: .now, text: "Example", kind: kind, bytes: 100)
  }
  let model = Results()
  #expect(model.filter == .all && model.filter.next.next.next.next == .all)
  let all = HistoryFilter.all.rows(entries, query: "EXAMPLE", recognize: false)
  #expect(all.count == entries.count)
  let text = HistoryFilter.text.rows(entries, query: "example", recognize: false)
  #expect(text.map(\.id) == ["text", "link", "email", "color"])
  model.preview = entries.first
  for filter in [HistoryFilter.image, .files] {
    let matches = filter.rows(entries, query: "EXAM", recognize: false)
    #expect(matches.count == 1)
    _ = model.applyHistory(matches, entries: entries, restoring: 5, keeping: model.preview?.id)
    #expect(model.current?.id == model.preview?.id && model.selection.index == 0)
  }
  var image = try #require(entries.first(where: { $0.kind == .image }))
  image.ocr = "invoice"
  #expect(HistoryFilter.image.rows([image], query: "invoice", recognize: false).isEmpty)
  #expect(HistoryFilter.image.rows([image], query: "invoice", recognize: true).count == 1)
  #expect(HistoryFilter.image.rows([image], query: "截图", recognize: false).count == 1)
  let empty = HistoryFilter.files.rows(entries, query: "missing", recognize: false)
  _ = model.applyHistory(empty, entries: entries, restoring: 3, keeping: model.preview?.id)
  #expect(model.preview == nil && model.current == nil && model.selection.index == 0)
}

@Test @MainActor func oldMetadataAndSensitiveImages() throws {
  let json = """
    {"id":"fixture","date":0,"kind":"image","bytes":100,"text":"图片","pinned":true,
     "name":"Old","paths":[],"truncated":false,"ocr":""}
    """
  let old = try JSONDecoder().decode(Clip.self, from: Data(json.utf8))
  #expect(old.pinned && old.format == nil && old.dimensions == nil)
  #expect(HistoryFilter.image.rows([old], query: "Old", recognize: false).count == 1)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let item = NSPasteboardItem()
  item.setData(try fixture(), forType: .png)
  let hidden = NSPasteboardItem()
  hidden.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
  #expect(board.writeObjects([item, hidden]))
  #expect(Board.snapshot(board) == nil)
}

@Test @MainActor func renderHistoryFixture() async throws {
  guard let path = ProcessInfo.processInfo.environment["FLIT_HISTORY_PREVIEW"] else { return }
  try #require(Preferences.testSuite != nil)
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let model = Results()
  model.history = true
  model.hasHistory = true
  model.storage = store
  let data = try fixture()
  let file = root.appending(path: "封面.png")
  let folder = root.appending(path: "设计稿")
  try data.write(to: file)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let samples = [
    ClipPayload(items: [["public.utf8-plain-text": Data("https://example.org".utf8)]],
      text: "https://example.org"),
    ClipPayload(items: [["public.utf8-plain-text": Data("Flit 发布说明".utf8)]], text: "Flit 发布说明"),
    ClipPayload(items: [folder, file].map { ["public.file-url": $0.dataRepresentation] }, text: ""),
    ClipPayload(items: [["public.png": data]], text: ""),
  ]
  for sample in samples { _ = try await store.insert(sample, config: ClipConfig()) }
  let clips = try await store.history()
  let bounds = CGRect(x: 0, y: 0, width: 680, height: 410)
  let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let view = NSHostingView(rootView: ResultsView(model: model)
    .frame(width: bounds.width, height: bounds.height)
    .background(Color(nsColor: .windowBackgroundColor)))
  window.contentView = view
  window.appearance = NSAppearance(named: .aqua)
  for filter in [HistoryFilter.all, .image, .files] {
    model.filter = filter
    model.rows = filter.rows(clips, query: "", recognize: false)
    model.preview = filter == .image ? clips.first : nil
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(400))
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    // Layer-backed scroll views use a transparent backing in an offscreen window.
    let canvas = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
    let rect = CGRect(origin: .zero, size: canvas.size)
    NSColor.white.setFill()
    rect.fill()
    NSGraphicsContext.current?.cgContext.draw(try #require(rep.cgImage), in: rect)
    NSGraphicsContext.restoreGraphicsState()
    let bytes = try #require(canvas.representation(using: .png, properties: [:]))
    try bytes.write(to: URL(fileURLWithPath: path).appending(path: "history-\(filter).png"))
  }
}

@Test(.privateBoard) @MainActor func mediaUseOrder() async throws {
  try #require(Preferences.testSuite != nil && Board.current !== NSPasteboard.general)
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let model = Clipboard()
  model.store = store
  let files = ["first", "second"].map { root.appending(path: $0) }
  for file in files { try Data("fixture".utf8).write(to: file) }
  let png = try fixture()
  let picture = ClipPayload(items: [["public.png": png]], text: "")
  for count in 1...2 {
    let references = files.prefix(count).map { ["public.file-url": $0.dataRepresentation] }
    model.entries = try await store.insert(ClipPayload(items: references, text: ""), config: ClipConfig())
  }
  model.entries = try await store.insert(picture, config: ClipConfig())
  let initial = model.entries
  let front = Frontmost()
  for clip in initial.reversed() {
    await model.send(clip, action: .paste, front: front, dismiss: {}, active: { true })
    #expect(model.entries.first?.id == clip.id)
    #expect(model.entries.count == 3)
    #expect(Board.snapshot(Board.current)?.files == clip.paths)
  }
  #expect(Board.current.data(forType: .png) == png)
  let before = model.entries
  let change = Board.current.changeCount
  try FileManager.default.removeItem(at: files[0])
  for clip in initial.dropFirst() {
    await model.send(clip, action: .copy, front: front, dismiss: { Issue.record("dismiss") },
                     active: { false })
  }
  #expect(Board.current.changeCount == change)
  #expect(try await store.history() == before)
}
