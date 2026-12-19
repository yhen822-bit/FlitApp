import AppKit
import SwiftUI
import Testing
@testable import Flit

struct ShotCompareTests {
  private func image(_ width: Int, _ height: Int, _ pixel: (Int, Int) -> [UInt8]) throws -> CGImage {
    var bytes = [UInt8]()
    for y in 0..<height {
      for x in 0..<width { bytes += pixel(x, y) }
    }
    return try #require(CGImage(width: width, height: height, bitsPerComponent: 8,
      bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent))
  }

  private func bytes(_ image: CGImage) throws -> [UInt8] {
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
      bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
      count: image.width * image.height * 4))
  }

  @Test func differenceEveryPixel() async throws {
    let a = try image(7, 259) { _, _ in [0, 0, 0, 255] }
    let b = try image(9, 258) { x, y in
      var pixel: [UInt8] = [0, 0, 0, 255]
      let index = (x + y) % 4
      pixel[index] = index == 3 ? 244 : UInt8(x + 7)
      return pixel
    }
    for threshold: UInt8 in [0, 10, 11, 255] {
      let mask = try await ShotCompareDifference.shared.render(
        ShotComparePair(baseline: a, comparison: b), threshold: threshold)
      var expected = [UInt8]()
      for y in 0..<259 {
        for x in 0..<9 {
          if x < 7 && y < 258 {
            let delta = (x + y) % 4 == 3 ? 11 : x + 7
            expected += delta > threshold ? [192, 12, 86, 192] : [0, 0, 0, 0]
          } else {
            expected += x < 7 || y < 258 ? [192, 134, 0, 192] : [0, 0, 0, 0]
          }
        }
      }
      let actual = try bytes(mask)
      #expect(actual.elementsEqual(expected))
    }
  }

  @Test func limitsAndCancellation() async throws {
    #expect(throws: ShotCompareDifference.Failure.tooLarge) {
      try ShotCompareDifference.checkSize(width: Int.max, height: 3)
    }
    #expect(throws: ShotCompareDifference.Failure.tooLarge) {
      try ShotCompareDifference.checkSize(width: 5000, height: 5000)
    }
    let input = try image(2, 2) { _, _ in [0, 0, 0, 255] }
    let pair = ShotComparePair(baseline: input, comparison: input)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await ShotCompareDifference.shared.render(pair, threshold: 0)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @MainActor @Test func wipeEveryPixel() throws {
    let a = try image(6, 3) { x, y in [UInt8(40 * x), UInt8(90 * y), 0, 255] }
    let b = try image(4, 4) { x, y in [0, UInt8(70 * y), UInt8(60 * x), 255] }
    let pair = ShotComparePair(baseline: a, comparison: b)
    for swapped in [false, true] {
      for cut in [0, 2, 6] {
        let canvas = ShotCompareCanvas(pair: pair, overlay: nil, scale: 2,
          fraction: Double(cut) / 6, swapped: swapped, showsHandle: false)
        let result = try #require(ImageRenderer(content: canvas).cgImage)
        let actual = try bytes(result)
        var expected = [UInt8]()
        for row in 0..<8 {
          for column in 0..<12 {
            let x = column / 2, y = row / 2
            if (x < cut) != swapped {
              expected += y < 3 ? [UInt8(40 * x), UInt8(90 * y), 0, 255] : [0, 0, 0, 0]
            } else {
              expected += x < 4 ? [0, UInt8(70 * y), UInt8(60 * x), 255] : [0, 0, 0, 0]
            }
          }
        }
        #expect(actual == expected)
      }
    }
  }

  @MainActor @Test func syntheticPreview() async throws {
    guard let folder = ProcessInfo.processInfo.environment["FLIT_COMPARE_PREVIEW"] else { return }
    func card(_ x: Int, _ y: Int, shift: Int) -> [UInt8] {
      if x < 16 || y < 16 || x >= 304 || y >= 164 { return [28, 36, 53, 255] }
      if y < 52 { return [69, 94, 180, 255] }
      if x > 36 && x < 280 + shift && (70...81).contains(y) { return [55, 65, 81, 255] }
      if x > 36 && x < 140 && (94...105).contains(y) { return [140, 150, 165, 255] }
      if x > 210 + shift && x < 280 + shift && (120...146).contains(y) { return [0, 142, 118, 255] }
      return [243, 246, 252, 255]
    }
    let pair = ShotComparePair(baseline: try image(320, 180) { card($0, $1, shift: 0) },
      comparison: try image(330, 180) { card($0, $1, shift: -22) })
    let mask = try await ShotCompareDifference.shared.render(pair, threshold: 0)
    for enabled in [true, false] {
      let canvas = ShotCompareCanvas(pair: pair, overlay: enabled ? mask : nil,
        scale: 3, fraction: 0.5)
      let output = try #require(ImageRenderer(content: canvas).cgImage)
      let data = try #require(NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(enabled ? "diff.png" : "wipe.png"))
    }
  }
}
