import AppKit
import Foundation
import Testing

@testable import Flit

@Test @MainActor func multiItemRestore() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let files = ["/tmp/a b.txt", "/tmp/b.txt"]
  let source = files.map { path in
    let item = NSPasteboardItem()
    item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
    return item
  }
  board.writeObjects(source)
  let payload = try #require(Board.snapshot(board))
  #expect(payload.files == files)
  Board.write(payload, board: board)
  let restored = try #require(Board.snapshot(board))
  #expect(restored.items == payload.items)
  board.clearContents()
  let rich = NSPasteboardItem()
  rich.setString("Hello", forType: .string)
  rich.setData(Data("<b>Hello</b>".utf8), forType: .html)
  rich.setData(Data(#"{\rtf1\ansi Hello}"#.utf8), forType: .rtf)
  board.writeObjects([rich])
  let saved = try #require(Board.snapshot(board))
  #expect(saved.items.first?.count == 3)
  Board.write(saved, board: board)
  #expect(Board.snapshot(board)?.items == saved.items)
  Board.write(saved, plain: true, board: board)
  #expect(board.data(forType: .html) == nil)
  #expect(board.string(forType: .string) == "Hello")
}

@Test func thumbnailLifecycle() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let data = try #require(
    Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
  let payload = ClipPayload(items: [["public.png": data]], text: "")
  let rows = try await store.insert(payload, config: ClipConfig())
  let clip = try #require(rows.first)
  #expect(clip.kind == .image)
  let preview = try await store.previewData(clip.id, large: false)
  #expect(!preview.isEmpty)
  let folder = try await store.folder(clip.id)
  let saved = try await store.recordOCR(clip, text: "test")
  #expect(saved)
  try await store.erase([clip.id])
  let late = try await store.recordOCR(clip, text: "stale")
  #expect(!late)
  #expect(!FileManager.default.fileExists(atPath: folder.path))
}

@Test @MainActor func visionReadsFixture() async throws {
  let image = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 200,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  let context = try #require(NSGraphicsContext(bitmapImageRep: image))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: 900, height: 200).fill()
  NSString(string: "SAMPLE TEXT").draw(
    at: NSPoint(x: 80, y: 55),
    withAttributes: [
      .font: NSFont.systemFont(ofSize: 90, weight: .medium), .foregroundColor: NSColor.black,
    ])
  NSGraphicsContext.restoreGraphicsState()
  let bytes = try #require(image.representation(using: .png, properties: [:]))
  for accurate in [false, true] {
    let result = try await Task.detached { try Media.recognize(bytes, accurate: accurate) }.value
    #expect(result.contains("SAMPLE TEXT"))
  }
}
