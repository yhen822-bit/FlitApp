import Foundation
import Vision

// All rectangles use original pixels, bottom-left origin, matching ShotImage.draw.
struct ShotRedaction: Sendable {
  struct Candidate: Identifiable, Sendable {
    let id = UUID()
    let rect: CGRect
    let manual: Bool
    var selected = true
  }

  struct Result: Sendable {
    let image: CGImage
    let masks: [CGRect]

    // Verify a decoded export in bounded strips without allocating another full bitmap.
    func verifies(_ decoded: CGImage) async throws -> Bool {
      guard decoded.width == image.width, decoded.height == image.height else { return false }
      for rect in masks {
        var top = decoded.height - Int(rect.maxY)
        let end = top + Int(rect.height)
        while top < end {
          try Task.checkCancellation()
          let rows = min(128, end - top)
          let width = Int(rect.width)
          let valid = try autoreleasepool {
            guard let crop = decoded.cropping(to: CGRect(x: Int(rect.minX), y: top, width: width, height: rows))
            else { return false }
            let ctx = try ShotImage.bitmap(width, rows)
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: rows))
            guard let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return false }
            for y in 0..<rows {
              for x in 0..<width {
                let i = y * ctx.bytesPerRow + x * 4
                if bytes[i] != 0 || bytes[i+1] != 0 || bytes[i+2] != 0 || bytes[i+3] != 255 { return false }
              }
            }
            return true
          }
          if !valid { return false }
          top += rows
        }
      }
      return true
    }
  }

  let source: CGImage
  private(set) var candidates: [Candidate] = []
  var bounds: CGRect { CGRect(x: 0, y: 0, width: source.width, height: source.height) }

  init(source: CGImage) { self.source = source }

  func preview(_ rect: CGRect, scale: CGFloat) -> CGRect {
    CGRect(x: rect.minX * scale, y: (bounds.height - rect.maxY) * scale,
           width: rect.width * scale, height: rect.height * scale)
  }

  mutating func add(_ drag: CGRect, scale: CGFloat) {
    guard scale.isFinite, scale > 0 else { return }
    let rect = CGRect(x: drag.minX / scale, y: bounds.height - drag.maxY / scale,
                      width: drag.width / scale, height: drag.height / scale)
    guard !rect.isEmpty else { return }
    let clipped = rect.integral.intersection(bounds)
    if !clipped.isEmpty { candidates.append(Candidate(rect: clipped, manual: true)) }
  }

  mutating func toggle(_ id: UUID) {
    guard let i = candidates.firstIndex(where: { $0.id == id }) else { return }
    candidates[i].selected.toggle()
  }

  func confirm() async throws -> Result? {
    try Task.checkCancellation()
    let masks = candidates.filter(\.selected).map(\.rect)
    guard !masks.isEmpty else { return nil }
    try checkSize()
    let ctx = try ShotImage.bitmap(source.width, source.height)
    ctx.draw(source, in: bounds)
    ctx.setShouldAntialias(false)
    ctx.setBlendMode(.copy)
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    for rect in masks {
      try Task.checkCancellation()
      ctx.fill(rect)
    }
    guard let image = ctx.makeImage() else { throw Failure.render }
    try Task.checkCancellation()
    return Result(image: image, masks: masks)
  }

  enum Failure: Error { case size, render, recognition }

  private func checkSize() throws {
    guard source.height > 0, source.width <= 16_384, source.height <= 32_000,
      source.width <= 64_000_000 / source.height else { throw Failure.size }
  }

  struct Line {
    let text: String
    let rect: CGRect
  }

  static func original(_ normalized: CGRect, tile: CGRect) -> CGRect {
    CGRect(x: tile.minX + normalized.minX * tile.width, y: tile.minY + normalized.minY * tile.height,
           width: normalized.width * tile.width, height: normalized.height * tile.height)
  }

  // Conservative full-line masks avoid relying on approximate character boxes.
  static func matches(_ lines: [Line]) throws -> [CGRect] {
    let pattern = try NSRegularExpression(pattern:
      #"(?i)(?:[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}|(?<!\d)(?:\+?86[-.]?)?1[3-9](?:[-.]?\d){9}(?!\d)|(?<!\d)\d{17}[\dx](?!\d))"#)
    let sorted = lines.sorted { $0.rect.midY > $1.rect.midY }
    let strings = sorted.map { $0.text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace } }
    // A complete address must not absorb an unrelated heading on the previous line.
    let complete = Set(strings.indices.filter { index in
      let text = strings[index]
      return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    })
    var hits = complete
    for i in sorted.indices {
      try Task.checkCancellation()
      guard !complete.contains(i) else { continue }
      let a = sorted[i].rect
      for j in (i + 1)..<min(i + 12, sorted.count) where !complete.contains(j) {
        let b = sorted[j].rect
        let h = max(a.height, b.height)
        if a.midY - b.midY > 2.5 * h { continue }
        let reversed = abs(a.midY - b.midY) < h / 2 && a.minX > b.minX
        let first = strings[reversed ? j : i]
        let value = first + strings[reversed ? i : j]
        let boundary = first.utf16.count
        if pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).contains(where: {
          $0.range.location < boundary && NSMaxRange($0.range) > boundary
        }) {
          hits.insert(i)
          hits.insert(j)
        }
      }
    }
    return hits.sorted().map { sorted[$0].rect.insetBy(dx: -4, dy: -4).integral }
  }

  // Tile positions use CGImage cropping coordinates (top-left).
  static func starts(_ length: Int) -> [Int] {
    var result = [0]
    while let last = result.last, last + 2048 < length { result.append(last + 1792) }
    return result
  }

  // A clipped suffix can still match the pattern (e.g. ".invali"). The next
  // tile may see just "invalid", which cannot independently trigger a mask.
  // Use original-pixel geometry only and never chain through unrelated columns.
  static func extendingSeam(_ box: CGRect, tile: CGRect, bounds: CGRect, observations: [CGRect]) -> CGRect {
    guard (tile.minX > bounds.minX && box.minX <= tile.minX + 8)
      || (tile.maxX < bounds.maxX && box.maxX >= tile.maxX - 8)
    else { return box.intersection(bounds) }

    var result = box
    for other in observations {
      let overlap = min(box.maxY, other.maxY) - max(box.minY, other.minY)
      let gap = max(box.minX - other.maxX, other.minX - box.maxX)
      guard overlap >= 0.5 * min(box.height, other.height),
        gap <= box.height / 2 else { continue }
      result = result.union(other.insetBy(dx: -4, dy: -4).integral)
    }
    return result.intersection(bounds)
  }

  func scan() async throws -> Self {
    try Task.checkCancellation()
    try checkSize()
    var draft = Self(source: source)
    for y in Self.starts(source.height) {
      var observations: [CGRect] = []
      var matches: [(tile: CGRect, boxes: [CGRect])] = []
      for x in Self.starts(source.width) {
        try Task.checkCancellation()
        try autoreleasepool {
          let crop = CGRect(x: x, y: y, width: min(2048, source.width - x), height: min(2048, source.height - y))
          guard let image = source.cropping(to: crop) else { throw Failure.render }
          let tile = preview(crop, scale: 1)
          let request = VNRecognizeTextRequest()
          request.recognitionLevel = .accurate
          request.recognitionLanguages = ["zh-Hans", "en-US"]
          request.usesLanguageCorrection = false
          do { try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request]) }
          catch { throw Failure.recognition }
          try Task.checkCancellation()
          let lines = (request.results ?? []).compactMap { observation -> Line? in
            guard let value = observation.topCandidates(1).first else { return nil }
            return Line(text: value.string, rect: Self.original(observation.boundingBox, tile: tile))
          }
          observations.append(contentsOf: lines.map(\.rect))
          matches.append((tile, try Self.matches(lines)))
        }
      }
      for (tile, boxes) in matches {
        for box in boxes {
          try Task.checkCancellation()
          let rect = Self.extendingSeam(box, tile: tile, bounds: bounds, observations: observations)
          guard !rect.isEmpty, !draft.candidates.contains(where: { $0.rect.contains(rect) }) else { continue }
          draft.candidates.append(Candidate(rect: rect, manual: false))
        }
      }
    }
    try Task.checkCancellation()
    return draft
  }
}
