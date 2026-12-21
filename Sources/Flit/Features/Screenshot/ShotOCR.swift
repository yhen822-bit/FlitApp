import Foundation
import Vision

extension Strings {
  static let readShot = "本机识别文字"
  static let stopReadingShot = "停止识别文字"
}

enum ShotOCRFailure: Error, Equatable, LocalizedError {
  case unrecognized

  var errorDescription: String? {
    switch self {
    case .unrecognized: "未能识别图片中的文字。"
    }
  }
}

struct ShotOCRText: Equatable, Sendable {
  let text: String
}

// Keep rendering and Vision in the same cancellable, non-main-actor task.
enum ShotOCR {
  typealias Reader = @Sendable (Data) async throws -> ShotOCRText

  // Crop and mark in source coordinates. Rendering just the current tile avoids a second
  // full-size bitmap and a PNG encode/decode round trip for very long or wide captures.
  private static func recognize(_ image: ShotImage, history: MarkHistory, crop: CGRect) throws -> String {
    let width = Int(crop.width), height = Int(crop.height)
    guard width > 0, height > 0, width <= 16_384, height <= 32_000, width <= 64_000_000 / height else {
      throw ShotOCRFailure.unrecognized
    }
    let step = 2048
    let single = max(width, height) <= step
    var fragments: [Fragment] = []
    let bounds = CGRect(origin: .zero, size: crop.size)
    for y in stride(from: 0, to: height, by: step) {
      for x in stride(from: 0, to: width, by: step) {
        try Task.checkCancellation()
        try autoreleasepool {
          let core = CGRect(x: x, y: y, width: step, height: step).intersection(bounds)
          let area = core.insetBy(dx: -256, dy: -128).intersection(bounds)
          let source = CGRect(x: crop.minX + area.minX, y: crop.maxY - area.maxY,
            width: area.width, height: area.height)
          let tile = try image.flattened(history.marks, selection: source)
          try Task.checkCancellation()
          let request = VNRecognizeTextRequest()
          request.recognitionLevel = .accurate
          request.automaticallyDetectsLanguage = true
          try VNImageRequestHandler(cgImage: tile, options: [:]).perform([request])
          // Keep a small tolerance for Vision's box drift near a seam. Resolve duplicate
          // observations by position, never by the text, which may legitimately repeat.
          for item in request.results ?? [] {
            let normalized = item.boundingBox
            let box = CGRect(x: area.minX + normalized.minX * area.width,
              y: area.minY + (1 - normalized.maxY) * area.height,
              width: normalized.width * area.width, height: normalized.height * area.height)
            let center = CGPoint(x: box.midX, y: box.midY)
            guard core.insetBy(dx: -12, dy: -12).contains(center),
              let text = item.topCandidates(1).first?.string else { continue }
            fragments.append(Fragment(x: box.minX, y: box.midY, height: box.height,
              text: text, width: box.width))
          }
        }
      }
    }
    try Task.checkCancellation()
    // Preserve Vision's original reading order for ordinary screenshots.
    return single ? fragments.map(\.text).joined(separator: "\n") : joined(fragments)
  }

  struct Fragment {
    let x: CGFloat
    let y: CGFloat
    let height: CGFloat
    let text: String
    var width: CGFloat = 0
  }

  // Vision can split a line into several observations and return them column first.
  static func joined(_ fragments: [Fragment]) -> String {
    var lines: [String] = []
    var row: [Fragment] = []
    func line() -> String {
      // Prefer an intact observation over smaller pieces from the neighboring tile.
      var words: [Fragment] = []
      for piece in row.sorted(by: { $0.width > $1.width }) {
        if !words.contains(where: {
          let overlap = min($0.x + $0.width, piece.x + piece.width) - max($0.x, piece.x)
          return overlap > 0.7 * piece.width
        }) { words.append(piece) }
      }
      return words.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ")
    }
    for fragment in fragments.sorted(by: { $0.y < $1.y }) {
      if let first = row.first, fragment.y - first.y > min(first.height, fragment.height) / 2 {
        lines.append(line())
        row.removeAll(keepingCapacity: true)
      }
      row.append(fragment)
    }
    if !row.isEmpty { lines.append(line()) }
    return lines.joined(separator: "\n")
  }

  static func run(image: ShotImage, history: MarkHistory, crop: CGRect, reader: Reader? = nil) async throws
    -> ShotOCRText
  {
    try Task.checkCancellation()
    let region = crop.integral.intersection(image.bounds)
    guard !region.isEmpty else { throw ShotOCRFailure.unrecognized }
    guard let reader else {
      let text = try recognize(image, history: history, crop: region)
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw ShotOCRFailure.unrecognized
      }
      return ShotOCRText(text: text)
    }
    // A supplied PNG consumer still receives one fully composited image.
    let pixels = try image.flattened(history.marks, selection: region)
    try Task.checkCancellation()
    let data = try ShotImage.encodePNG(pixels)
    try Task.checkCancellation()
    let result = try await reader(data)
    try Task.checkCancellation()
    return result
  }

  /// Recognizes one fully composited PNG on this device. Nothing is sent anywhere.
  static func read(
    png: Data, accurate: Bool = true,
    reader: @Sendable (Data, Bool) throws -> String = Media.recognize
  ) async throws -> ShotOCRText {
    try Task.checkCancellation()
    let text: String
    do { text = try reader(png, accurate) }
    catch {
      try Task.checkCancellation()
      throw ShotOCRFailure.unrecognized
    }
    try Task.checkCancellation()
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ShotOCRFailure.unrecognized
    }
    return ShotOCRText(text: text)
  }
}
