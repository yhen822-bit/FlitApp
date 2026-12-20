import AppKit
import Testing

@testable import Flit

private func fixtureLink(_ template: String) -> Quicklink {
  var item = Quicklink()
  item.name = "Fixture"
  item.link = template
  return item
}

@MainActor @Test func selectionServicesBrowser() throws {
  var opened: [URL] = []
  let web = SelectionServicesWeb { opened.append($0); return true }
  let item = fixtureLink("https://example.invalid/find?q={argument name=\"x\"}")
  let grant = try #require(SelectionServicesWeb.Grant(item))
  #expect(throws: SelectionServicesError.denied) { try web.openAddress("127.0.0.1") }
  #expect(throws: SelectionServicesError.denied) { try web.openAddress("https://example.invalid") }
  web.networkEnabled = true
  #expect(throws: SelectionServicesError.denied) {
    try web.openQuicklink(grant, in: [item], text: "secret")
  }
  web.grants = [grant]
  let edited = fixtureLink(item.link + "&more=1")
  #expect(throws: SelectionServicesError.invalidTarget) {
    try web.openQuicklink(grant, in: [edited], text: "secret")
  }
  for raw in ["file:///tmp", "flit://example", "https://user@host/", "//host", "https://a\\@b",
              "https://example.invalid:99999/"] {
    #expect(throws: SelectionServicesError.invalidTarget) { try web.openAddress(raw) }
  }
  #expect(opened.isEmpty)
  try web.openQuicklink(grant, in: [item], text: "中 &%/=?#")
  #expect(opened.first?.absoluteString == "https://example.invalid/find?q=%E4%B8%AD%20%26%25%2F%3D%3F%23")
  try web.openAddress("127.0.0.1")
  try web.openAddress("::1")
  #expect(opened.count == 3)
  web.reconcile([edited])
  #expect(web.grants.isEmpty)
}

@Test func selectionServicesUnsafeTemplates() {
  let arg = "{argument name=\"q\"}"
  for raw in ["https://host/", "https://host/{clipboard}/" + arg, "https://" + arg + ".invalid/",
              "file:///" + arg, "custom://host/" + arg, "https://user@host/" + arg,
              "https://host/" + arg + "/{argument name=\"second\"}"] {
    #expect(SelectionServicesWeb.Grant(fixtureLink(raw)) == nil)
  }
}

@Test func selectionServicesTranslation() async throws {
  let request = SelectionServicesTranslation(
    text: "secret", source: .init(identifier: "en"), target: .init(identifier: "zh-Hans"))
  for reason in [SelectionServicesError.oldSystem, .missingPack, .unsupported] {
    await #expect(throws: reason) {
      try await request.run(check: { reason }) { _ in Issue.record("Unexpected translation"); return "" }
    }
  }
  let value = try await request.run(check: { nil }) { _ in "译文" }
  #expect(value == "译文")
  let task = Task {
    try await request.run(check: { nil }) { _ in
      withUnsafeCurrentTask { $0?.cancel() }
      return "late"
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  await #expect(throws: SelectionServicesError.translation) {
    try await request.run(check: { nil }) { text in throw NSError(domain: text, code: 1) }
  }
  #expect(!SelectionServicesError.translation.localizedDescription.contains(request.text))
}

@MainActor @Test func selectionServicesFinder() async throws {
  let physical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
  defer { free(physical) }
  let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
    .appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let link = root.appending(path: "alias")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
  var shown: URL?
  do {
    try await SelectionServicesLocal.reveal(root.path, userRequested: false) { shown = $0 }
    Issue.record("Unexpected reveal")
  } catch { #expect(error as? SelectionServicesError == .denied) }
  for path in [link.path, "/Volumes/fixture", "//server/share", "smb://example.invalid"] {
    do {
      try await SelectionServicesLocal.reveal(path, userRequested: true) { shown = $0 }
      Issue.record("Unexpected reveal")
    } catch { #expect(error as? SelectionServicesError == .invalidTarget) }
  }
  #expect(shown == nil)
  #expect(SelectionServicesLocal.checkedURL(root.path, excluded: [root.path.lowercased()]) == nil)
  try await SelectionServicesLocal.reveal(root.path, userRequested: true) { shown = $0 }
  #expect(shown?.path == root.path)
}

@MainActor @Test(.privateBoard) func selectionServicesOCR() async throws {
  let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800,
    pixelsHigh: 180, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: 800, height: 180).fill()
  ("HELLO FLIT" as NSString).draw(at: .init(x: 48, y: 40),
    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 80), .foregroundColor: NSColor.black])
  NSGraphicsContext.restoreGraphicsState()
  let data = try #require(bitmap.representation(using: .png, properties: [:]))
  let result = try await SelectionServicesLocal.recognize(png: data)
  #expect(result.text.uppercased().contains("HELLO"))
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let app = AppState()
  app.selection.attach(app)
  let count = Board.current.changeCount
  let frame = CGRect(x: 0, y: 0, width: 960, height: 540)
  app.selection.ocr("previous", anchor: frame)
  let panel = app.shots.prepare(try ShotImage(#require(bitmap.cgImage)), frame: frame, editing: true)
  defer { app.shots.finish(); app.selection.cancel() }
  #expect(!app.selection.visible)
  let view = try #require(panel.contentView as? SelectionView)
  view.export(.recognize)
  for _ in 0..<200 where !app.selection.visible { try await Task.sleep(for: .milliseconds(25)) }
  #expect(!app.shots.capturing && app.selection.visible)
  #expect(app.selection.toolbar.state?.text?.uppercased().contains("HELLO") == true)
  #expect(app.selection.toolbar.state?.controls.contains(.replace) == false)
  #expect(Board.current.changeCount == count && app.clipboard.entries.isEmpty)
}

@Test func selectionServicesOCRFailureAndCancellation() async throws {
  await #expect(throws: SelectionServicesError.ocr) {
    try await SelectionServicesLocal.recognize(png: Data()) { _, _ in
      throw NSError(domain: "secret", code: 7)
    }
  }
  let task = Task {
    try await SelectionServicesLocal.recognize(png: Data()) { _, _ in
      withUnsafeCurrentTask { $0?.cancel() }
      return "late"
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
