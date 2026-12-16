import Foundation
import CoreGraphics

enum ScrollFailure: Error {
  case target, permission, alignment, limit, stationary
}

// Normalize row stride and color representation before comparing physical pixels.
struct ScrollFrame: Equatable, Sendable {
  let width: Int
  let height: Int
  let bytes: Data

  init(_ image: CGImage) throws {
    width = image.width
    height = image.height
    guard width >= 32, height >= 64, width <= 8_000_000 / height else {
      throw ScrollFailure.limit
    }
    let context = try ShotImage.bitmap(width, height)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let base = context.data else { throw ScrollFailure.limit }
    let stride = width * 4
    var data = Data(capacity: stride * height)
    for row in 0..<height {
      if row % 128 == 0 { try Task.checkCancellation() }
      data.append(base.advanced(by: row * context.bytesPerRow).assumingMemoryBound(to: UInt8.self),
                  count: stride)
    }
    bytes = data
  }

  // KMP over whole rows. Follow the failure link to reject a second plausible overlap.
  func advance(from previous: Self) throws -> Int {
    guard width == previous.width, height == previous.height else { throw ScrollFailure.alignment }
    if self == previous { return 0 }
    let stride = width * 4
    return try bytes.withUnsafeBytes { (pattern: UnsafeRawBufferPointer) in
      try previous.bytes.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
        var links = [Int](repeating: 0, count: height + 1)
        func match(_ buffer: UnsafeRawBufferPointer, _ row: Int, _ count: Int) -> Int {
          var length = count
          while memcmp(pattern.baseAddress! + length * stride,
                       buffer.baseAddress! + row * stride, stride) != 0 {
            if length == 0 { return 0 }
            length = links[length]
          }
          return length + 1
        }
        var overlap = 0
        for row in 0..<height {
          if row % 128 == 0 { try Task.checkCancellation() }
          if row > 0 { links[row + 1] = match(pattern, row, links[row]) }
          overlap = match(source, row, overlap)
        }
        let minimum = height / 3
        guard overlap >= minimum, links[overlap] < minimum else { throw ScrollFailure.alignment }
        return height - overlap
      }
    }
  }
}

struct ScrollStitch {
  private var previous: ScrollFrame
  private var data: Data
  private(set) var height: Int
  private let pixelLimit: Int

  init(_ first: ScrollFrame, pixelLimit: Int = 32_000_000) {
    previous = first
    data = first.bytes
    height = first.height
    self.pixelLimit = pixelLimit
  }

  mutating func append(_ frame: ScrollFrame) throws -> Bool {
    let rows = try frame.advance(from: previous)
    guard rows > 0 else { return false }
    guard height + rows <= min(32_000, pixelLimit / frame.width) else { throw ScrollFailure.limit }
    data.append(frame.bytes.suffix(rows * frame.width * 4))
    height += rows
    previous = frame
    return true
  }

  func result() throws -> ShotImage {
    try Task.checkCancellation()
    guard height > previous.height else { throw ScrollFailure.stationary }
    guard let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(width: previous.width, height: height, bitsPerComponent: 8,
        bitsPerPixel: 32, bytesPerRow: previous.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw ScrollFailure.limit }
    return try ShotImage(image)
  }
}
