import CoreGraphics
import Foundation

struct ShotComparePair: Sendable {
  let baseline: CGImage
  let comparison: CGImage

  var width: Int { max(baseline.width, comparison.width) }
  var height: Int { max(baseline.height, comparison.height) }

  func boundary(_ fraction: Double) -> Int {
    Int((Double(width) * min(1, max(0, fraction))).rounded())
  }
}

// Serialize renders across replacements. Only the transparent overlay persists.
// Two scratch strips use at most 4 MiB together, independent of image height.
actor ShotCompareDifference {
  static let shared = ShotCompareDifference()
  enum Failure: Error { case tooLarge, allocation }

  static func checkSize(width: Int, height: Int) throws {
    guard width > 0, height > 0, max(width, height) <= 65_536,
      width <= 24_000_000 / height
    else { throw Failure.tooLarge }
  }

  func render(_ pair: ShotComparePair, threshold: UInt8) throws -> CGImage {
    try Task.checkCancellation()
    let width = pair.width, height = pair.height
    try Self.checkSize(width: width, height: height)
    let rows = min(height, 524_288 / width, 256)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure.allocation }
    func bitmap(_ count: Int) throws -> CGContext {
      guard let context = CGContext(data: nil, width: width, height: count,
        bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { throw Failure.allocation }
      context.setBlendMode(.copy)
      context.interpolationQuality = .none
      return context
    }
    let overlay = try bitmap(height), first = try bitmap(rows), second = try bitmap(rows)
    guard let output = overlay.data?.assumingMemoryBound(to: UInt8.self),
      let a = first.data?.assumingMemoryBound(to: UInt8.self),
      let b = second.data?.assumingMemoryBound(to: UInt8.self)
    else { throw Failure.allocation }

    for top in stride(from: 0, to: height, by: rows) {
      try Task.checkCancellation()
      // Bitmap memory starts at the top. Place the source at its original
      // size and let the context clip the strip, including the last short one.
      func draw(_ image: CGImage, into context: CGContext) {
        guard top < image.height else { return }
        context.draw(image, in: CGRect(x: 0, y: rows + top - image.height,
          width: image.width, height: image.height))
      }
      draw(pair.baseline, into: first)
      draw(pair.comparison, into: second)
      for row in 0..<min(rows, height - top) {
        if row % 8 == 0 { try Task.checkCancellation() }
        let y = top + row
        let left = y < pair.baseline.height ? pair.baseline.width : 0
        let right = y < pair.comparison.height ? pair.comparison.width : 0
        let overlap = min(left, right)
        let target = output.advanced(by: y * width * 4)
        for x in 0..<width {
          let offset = x * 4
          let source = row * width * 4 + offset
          let pixel = target.advanced(by: offset)
          if x < overlap {
            // Largest absolute channel delta in premultiplied sRGB, including alpha.
            let changed = abs(Int(a[source]) - Int(b[source])) > threshold
              || abs(Int(a[source+1]) - Int(b[source+1])) > threshold
              || abs(Int(a[source+2]) - Int(b[source+2])) > threshold
              || abs(Int(a[source+3]) - Int(b[source+3])) > threshold
            pixel[0] = changed ? 192 : 0
            pixel[1] = changed ? 12 : 0
            pixel[2] = changed ? 86 : 0
            pixel[3] = changed ? 192 : 0
          } else if x < max(left, right) {
            pixel[0] = 192
            pixel[1] = 134
            pixel[2] = 0
            pixel[3] = 192
          } else {
            pixel.update(repeating: 0, count: 4)
          }
        }
      }
    }
    try Task.checkCancellation()
    guard let result = overlay.makeImage() else { throw Failure.allocation }
    return result
  }
}
