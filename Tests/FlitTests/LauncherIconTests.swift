import AppKit
import Testing

@testable import Flit

private func fixtureIcon() -> NSImage {
  let image = NSImage(size: NSSize(width: 32, height: 32))
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
  image.addRepresentation(bitmap)
  return image
}

@Test @MainActor func launcherIconLookupDoesNotBlockInputOrPublishCancelledWork() async throws {
  // Hold the metadata lookup until the main actor cancels the obsolete request.
  // A bounded wait makes a regression fail instead of wedging the suite.
  let (started, signal) = AsyncStream<Void>.makeStream()
  let release = DispatchSemaphore(value: 0)
  let icons = LauncherIcons { _ in
    #expect(!Thread.isMainThread)
    signal.yield()
    #expect(release.wait(timeout: .now() + 5) == .success)
    return fixtureIcon()
  }
  let request = Task { await icons.image(for: "synthetic") }
  for await _ in started { break }
  request.cancel()
  release.signal()
  #expect(await request.value == nil)
}

@Test @MainActor func launcherIconCachesRenderedImageByPath() async throws {
  let icons = LauncherIcons { _ in
    fixtureIcon()
  }
  let first = try #require(await icons.image(for: "first"))
  let next = try #require(await icons.image(for: "second"))
  #expect(first !== next)
  #expect(await icons.image(for: "first") === first)
}
