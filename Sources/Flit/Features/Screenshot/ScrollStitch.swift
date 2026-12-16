import Foundation
import CoreGraphics

enum ScrollFailure: Error {
  case target, permission, alignment, limit, stationary, dimensions, unstable, ambiguous, edges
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

  // Ignore sparse rounding noise only. A one-level change across the whole
  // viewport can be a real one-row scroll on a gradient.
  private func matches(_ other: Self, shift: Int, inset: Bool = false) throws -> Bool {
    let rows = height - shift
    let dx = inset ? width / 10 : 0
    let dy = inset ? rows / 5 : 0
    let count = (width - 2 * dx) * 4
    var budget = max(1, (rows - 2 * dy) * (width - 2 * dx) / 100)
    return try bytes.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      try other.bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        for y in dy..<(rows - dy) {
          if y % 64 == 0 { try Task.checkCancellation() }
          let i = (y * width + dx) * 4
          let j = i + shift * width * 4
          if memcmp(a.baseAddress! + i, b.baseAddress! + j, count) == 0 { continue }
          for x in 0..<count where a[i + x] != b[j + x] {
            guard budget > 0, x % 4 != 3, abs(Int(a[i + x]) - Int(b[j + x])) <= 2
            else { return false }
            budget -= 1
          }
        }
        return true
      }
    }
  }

  func isStill(comparedTo other: Self) throws -> Bool {
    guard width == other.width, height == other.height else { throw ScrollFailure.dimensions }
    return try matches(other, shift: 0)
  }

  // Samples can only eliminate candidates. Acceptance requires the entire
  // overlap, including both edges and the last row before the append seam.
  private func plausible(_ other: Self, shift: Int) -> Bool {
    let rows = height - shift
    return bytes.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      other.bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        for line in 0..<16 {
          let y = rows / 5 + (rows - 2 * (rows / 5)) * line / 16
          for column in 0..<16 {
            let x = width / 10 + (width - 2 * (width / 10)) * column / 16
            let i = (y * width + x) * 4
            let j = i + shift * width * 4
            for channel in 0..<3 where abs(Int(a[i + channel]) - Int(b[j + channel])) > 2 {
              return false
            }
          }
        }
        return true
      }
    }
  }

  // Require independent vertical detail in multiple bands of the body.
  // A moving scrollbar beside a blank page must not determine the offset.
  private func detailed(_ rows: Int, offset: Int = 0) throws -> Bool {
    let margin = width / 10
    let count = (width - 2 * margin) * 4
    return try bytes.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      var bands = 0
      for band in 0..<3 {
        let start = offset + rows * band / 3
        let i = (start * width + margin) * 4
        for y in (start + 1)..<(offset + rows * (band + 1) / 3) {
          if y % 64 == 0 { try Task.checkCancellation() }
          let j = (y * width + margin) * 4
          if memcmp(a.baseAddress! + i, a.baseAddress! + j, count) != 0,
            (0..<count).contains(where: { abs(Int(a[i + $0]) - Int(a[j + $0])) > 2 }) {
            bands += 1
            break
          }
        }
      }
      return bands >= 2
    }
  }

  func advance(from previous: Self) throws -> Int {
    let stationary = try isStill(comparedTo: previous)
    var candidate: Int?
    // Bound full scans even when every sample falls in an empty margin.
    var remaining = 64
    func chargeScan() throws {
      guard remaining > 0 else { throw ScrollFailure.ambiguous }
      remaining -= 1
    }
    var edgeMismatch = false
    // A short overlap cannot win, but it can invalidate a longer periodic
    // alias. Also check for internal periods when the true overlap is tiny.
    for shift in 1...(height - height / 8) {
      if shift % 64 == 0 { try Task.checkCancellation() }
      let rows = height - shift
      if !stationary, plausible(previous, shift: shift) {
        try chargeScan()
        if try matches(previous, shift: shift) {
          guard candidate == nil else { throw ScrollFailure.ambiguous }
          candidate = shift
        } else if rows >= height / 3, try matches(previous, shift: shift, inset: true),
          try detailed(rows) {
          edgeMismatch = true
        }
      }
      if rows >= height / 3 {
        if plausible(self, shift: shift) {
          try chargeScan()
          if try matches(self, shift: shift) { throw ScrollFailure.ambiguous }
        }
        if !stationary, previous.plausible(previous, shift: shift) {
          try chargeScan()
          if try previous.matches(previous, shift: shift) { throw ScrollFailure.ambiguous }
        }
      }
    }
    if stationary { return 0 }
    if edgeMismatch { throw ScrollFailure.edges }
    guard let candidate, height - candidate >= height / 3 else { throw ScrollFailure.alignment }
    guard try detailed(height - candidate),
      try previous.detailed(height - candidate, offset: candidate)
    else { throw ScrollFailure.ambiguous }
    return candidate
  }
}

struct ScrollStitch {
  private(set) var previous: ScrollFrame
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
