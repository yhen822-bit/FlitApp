import AppKit
import SwiftUI
import Testing

@testable import Flit

struct ShotRedactionTests {
  private func sample() throws -> CGImage {
    let ctx = try ShotImage.bitmap(820, 360)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 820, height: 360))
    let font = CTFontCreateWithName("Helvetica" as CFString, 38, nil)
    for (index, text) in ["Demo account", "demo@example.invalid", "138 0000 0000", "Internal note"].enumerated() {
      let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
      ctx.textPosition = CGPoint(x: 48, y: 280 - index * 74)
      CTLineDraw(CTLineCreateWithAttributedString(string), ctx)
    }
    return try #require(ctx.makeImage())
  }

  @Test func coordinatesAndExport() async throws {
    let source = try sample()
    var draft = ShotRedaction(source: source)
    draft.add(CGRect(x: -2, y: 10, width: 62, height: 20), scale: 0.5)
    let item = try #require(draft.candidates.first)
    #expect(item.rect == CGRect(x: 0, y: 300, width: 120, height: 40))
    #expect(draft.preview(item.rect, scale: 2) == CGRect(x: 0, y: 40, width: 240, height: 80))
    draft.toggle(item.id)
    let empty = try await draft.confirm()
    #expect(empty == nil)
    draft.toggle(item.id)
    let output = try await draft.confirm()
    let result = try #require(output)
    #expect(result.masks == [item.rect])
    let png = try ShotImage(result.image).png([])
    let provider = try #require(CGDataProvider(data: png as CFData))
    let decoded = try #require(CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    #expect(try await result.verifies(decoded))
    #expect(try await !result.verifies(source))
  }

  @Test func wrappedValuesAndTiles() throws {
    let lines = ["138 0000", "0000", "demo@", "example.invalid", "ordinary"].enumerated().map {
      ShotRedaction.Line(text: $0.element, rect: CGRect(x: 10, y: 200 - $0.offset * 30, width: 100, height: 20))
    }
    #expect(try ShotRedaction.matches(lines).count == 4)
    let starts = ShotRedaction.starts(32000)
    #expect(starts.last! + 2048 >= 32000)
    #expect(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 == 1792 })
    let tile = CGRect(x: 1792, y: 28000, width: 2000, height: 2000)
    let rect = ShotRedaction.original(CGRect(x: 0.5, y: 0.25, width: 0.25, height: 0.5), tile: tile)
    #expect(rect == CGRect(x: 2792, y: 28500, width: 500, height: 1000))
  }

  @Test func longImage() async throws {
    let bitmap = try ShotImage.bitmap(64, 32_000)
    var draft = ShotRedaction(source: try #require(bitmap.makeImage()))
    draft.add(CGRect(x: 5, y: 31_600, width: 50, height: 400), scale: 1)
    let output = try await draft.confirm()
    let result = try #require(output)
    #expect(result.masks == [CGRect(x: 5, y: 0, width: 50, height: 400)])
    #expect(try await result.verifies(result.image))
    let oversized = try ShotImage.bitmap(64, 32_001)
    let invalid = ShotRedaction(source: try #require(oversized.makeImage()))
    await #expect(throws: ShotRedaction.Failure.size) { try await invalid.scan() }
  }

  @Test func cancelled() async throws {
    let draft = ShotRedaction(source: try sample())
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await draft.scan()
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @Test func vision() async throws {
    let draft = try await ShotRedaction(source: sample()).scan()
    #expect(!draft.candidates.contains { $0.rect.contains(CGPoint(x: 110, y: 290)) })
    #expect(draft.candidates.contains { $0.rect.contains(CGPoint(x: 110, y: 218)) })
    #expect(draft.candidates.contains { $0.rect.contains(CGPoint(x: 110, y: 144)) })
  }

  @MainActor @Test func syntheticReview() async throws {
    guard let directory = ProcessInfo.processInfo.environment["SHOT_REDACTION_PREVIEW"] else { return }
    var draft = try await ShotRedaction(source: sample()).scan()
    if let item = draft.candidates.last { draft.toggle(item.id) }
    draft.add(CGRect(x: 40, y: 263, width: 260, height: 52), scale: 1)
    for scheme in [ColorScheme.light, .dark] {
      let view = ShotRedactionReview(draft, recognize: false) { _ in }
        .frame(width: 860, height: 460).background(.background).environment(\.colorScheme, scheme)
      let host = NSHostingView(rootView: view)
      host.frame = CGRect(x: 0, y: 0, width: 860, height: 460)
      host.layoutSubtreeIfNeeded()
      let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let data = try #require(rep.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("ShotRedaction-\(scheme).png"))
    }
  }
}
