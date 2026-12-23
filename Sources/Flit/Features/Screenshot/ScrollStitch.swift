import Foundation
import CoreGraphics

enum ScrollEdge: CaseIterable, Hashable, Sendable { case top, bottom, left, right }

enum ScrollFailure: Error, Equatable {
  case target, permission, alignment, limit, stationary, dimensions, unstable, ambiguous
  // The sides of the selection that stayed put while its centre moved.
  case edges(Set<ScrollEdge>)
}

// Normalize row stride and color representation before comparing physical pixels.
struct ScrollFrame: Equatable, Sendable {
  let width: Int
  let height: Int
  let bytes: Data
  // Rows whose body columns differ from the row above at all. A flat stretch, blank or
  // solid, compares equal at every offset: it can neither prove an offset nor refute or
  // incriminate one; a gradient does change from row to row and still counts.
  private let changing: [Bool]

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
    changing = Self.changes(width: width, height: height, bytes: data)
  }

  private static func changes(width: Int, height: Int, bytes: Data) -> [Bool] {
    let margin = width / 10
    let count = (width - 2 * margin) * 4
    return bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      return (0..<height).map { row in
        guard row > 0 else { return false }
        let a = (row * width + margin) * 4
        let b = a - width * 4
        return memcmp(raw.baseAddress! + a, raw.baseAddress! + b, count) != 0
      }
    }
  }

  // The only difference left out is sparse rounding noise: a compositor may dither a few
  // percent of the pixels by a few levels when the same content is drawn at another scroll
  // position (Safari: up to three levels in four percent of the pixels), and Safari shades
  // the top of the page under its toolbar by up to three levels once it has scrolled. A
  // one-level change across the whole viewport can be a real one-row scroll on a gradient,
  // so the share stays small and every larger difference still fails the comparison. The
  // share counts pixels, not channels: a shade moves all three of a pixel's channels.
  private static let noiseLevel = 3
  private static let noiseShare = 100 / 8
  private static func budget(rows: Int, columns: Int) -> Int { max(1, rows * columns / noiseShare) }

  // Rows `y0`..<`y1` of two frames, from column `x0` to `x1`: whether they differ beyond
  // the noise budget, which each differing pixel uses up. Alpha is never noise.
  private static func differs(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer, width: Int, shift: Int,
    _ y0: Int, _ y1: Int, _ x0: Int, _ x1: Int, budget: inout Int
  ) throws -> Bool {
    for y in y0..<y1 {
      if y % 64 == 0 { try Task.checkCancellation() }
      let i = (y * width + x0) * 4, j = (y * width + x0) * 4 + shift * width * 4
      if memcmp(a.baseAddress! + i, b.baseAddress! + j, (x1 - x0) * 4) == 0 { continue }
      for pixel in 0..<(x1 - x0) {
        let p = i + pixel * 4, q = j + pixel * 4
        if a[p] == b[q], a[p + 1] == b[q + 1], a[p + 2] == b[q + 2] {
          if a[p + 3] != b[q + 3] { return true }
          continue
        }
        guard budget > 0, a[p + 3] == b[q + 3], abs(Int(a[p]) - Int(b[q])) <= noiseLevel,
          abs(Int(a[p + 1]) - Int(b[q + 1])) <= noiseLevel, abs(Int(a[p + 2]) - Int(b[q + 2])) <= noiseLevel
        else { return true }
        budget -= 1
      }
    }
    return false
  }

  private func matches(_ other: Self, shift: Int, inset: Bool = false) throws -> Bool {
    let rows = height - shift
    let dx = inset ? width / 10 : 0
    let dy = inset ? rows / 5 : 0
    var budget = Self.budget(rows: rows - 2 * dy, columns: width - 2 * dx)
    return try bytes.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      try other.bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        try !Self.differs(a, b, width: width, shift: shift, dy, rows - dy, dx, width - dx, budget: &budget)
      }
    }
  }

  func isStill(comparedTo other: Self) throws -> Bool {
    guard width == other.width, height == other.height else { throw ScrollFailure.dimensions }
    return try matches(other, shift: 0)
  }

  private enum Sample { case contradicted, flat, textured }

  // Samples can only eliminate candidates. They also tell a flat window, which agrees
  // with every offset, from one that holds detail worth a full comparison.
  private func plausible(_ other: Self, shift: Int) -> Sample {
    let rows = height - shift
    let dx = width / 10
    let dy = rows / 5
    var textured = false
    return bytes.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      other.bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        for line in 0..<16 {
          let y = dy + (rows - 2 * dy) * line / 16
          for column in 0..<16 {
            let x = dx + (width - 2 * dx) * column / 16
            let i = (y * width + x) * 4
            let j = i + shift * width * 4
            for channel in 0..<3 {
              let value = Int(a[i + channel])
              if x > 0, value != Int(a[i + channel - 4]) { textured = true }
              if y > 0, value != Int(a[i + channel - width * 4]) { textured = true }
              if abs(value - Int(b[j + channel])) > Self.noiseLevel { return .contradicted }
            }
          }
        }
        return textured ? .textured : .flat
      }
    }
  }

  // Whether a region shows vertical detail anywhere between its rows.
  private func hasDetail(_ rows: Int, from offset: Int = 0) -> Bool {
    (max(1, offset + 1)..<min(height, offset + rows)).contains { changing[$0] }
  }

  // Which sides of the overlap differ at an offset whose centre matched. The centre
  // leaves out the outer fifth of the rows and tenth of the columns on every side; each
  // side is its own band, so a scrollbar is not also reported as a top or bottom.
  private func conflicted(_ other: Self, shift: Int) -> Set<ScrollEdge> {
    let rows = height - shift
    let dx = width / 10, dy = rows / 5
    var edges = Set<ScrollEdge>()
    bytes.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
      other.bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        func differs(_ y0: Int, _ y1: Int, _ x0: Int, _ x1: Int) -> Bool {
          var budget = Self.budget(rows: y1 - y0, columns: x1 - x0)
          return (try? Self.differs(a, b, width: width, shift: shift, y0, y1, x0, x1, budget: &budget)) ?? true
        }
        if differs(0, dy, dx, width - dx) { edges.insert(.top) }
        if differs(rows - dy, rows, dx, width - dx) { edges.insert(.bottom) }
        if differs(dy, rows - dy, 0, dx) { edges.insert(.left) }
        if differs(dy, rows - dy, width - dx, width) { edges.insert(.right) }
      }
    }
    return edges
  }

  // How far the content moved up since the previous frame, or 0 when it did not move.
  // Every verdict rests on a region that holds detail: a candidate must match the whole
  // overlap, a repeated offset must repeat content, and only one offset whose body
  // matches while its edges do not counts as a fixed bar or a scrollbar.
  func advance(from previous: Self) throws -> Int {
    let stationary = try isStill(comparedTo: previous)
    var candidate: Int?
    // Bound full scans: of windows that hold detail, and of flat ones, which can be
    // many on a spacious page but each stops at its first differing row. A slow gradient
    // passes the samples at every offset within the noise level and fails each scan at
    // once, so the bound for detail must leave room for a few hundred of those.
    var textured = 256, flat = 4_096
    func charge(_ sample: Sample) throws {
      if sample == .textured {
        guard textured > 0 else { throw ScrollFailure.ambiguous }
        textured -= 1
      } else {
        guard flat > 0 else { throw ScrollFailure.ambiguous }
        flat -= 1
      }
    }
    var edges: (count: Int, shift: Int) = (0, 0)
    // A short overlap cannot win, but it can invalidate a longer periodic
    // alias. Also check for internal periods when the true overlap is tiny.
    for shift in 1...(height - height / 8) {
      if shift % 64 == 0 { try Task.checkCancellation() }
      let rows = height - shift
      if !stationary {
        let sample = plausible(previous, shift: shift)
        if sample != .contradicted {
          try charge(sample)
          if try matches(previous, shift: shift) {
            // A flat overlap agrees with every offset; only detail makes it evidence.
            if hasDetail(rows), previous.hasDetail(rows, from: shift) {
              guard candidate == nil else { throw ScrollFailure.ambiguous }
              candidate = shift
            }
          } else if rows >= height / 3, try matches(previous, shift: shift, inset: true),
            hasDetail(rows - 2 * (rows / 5), from: rows / 5)
          {
            edges = (edges.count + 1, shift)
          }
        }
      }
      if rows >= height / 3 {
        let own = plausible(self, shift: shift)
        if own != .contradicted {
          try charge(own)
          if try matches(self, shift: shift), hasDetail(rows) { throw ScrollFailure.ambiguous }
        }
        if !stationary {
          let earlier = previous.plausible(previous, shift: shift)
          if earlier != .contradicted {
            try charge(earlier)
            if try previous.matches(previous, shift: shift), previous.hasDetail(rows) {
              throw ScrollFailure.ambiguous
            }
          }
        }
      }
    }
    if stationary { return 0 }
    if let candidate {
      guard height - candidate >= height / 3 else { throw ScrollFailure.alignment }
      return candidate
    }
    // Repeated content agrees at several offsets; a conflict at exactly one.
    if edges.count == 1 { throw ScrollFailure.edges(conflicted(previous, shift: edges.shift)) }
    if edges.count > 1 { throw ScrollFailure.ambiguous }
    throw ScrollFailure.alignment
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
