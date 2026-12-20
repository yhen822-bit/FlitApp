import Foundation
import Vision

extension Strings {
  static let readShot = "本机识别文字"
  static let stopReadingShot = "停止识别文字"
}

// Keep rendering and Vision in the same cancellable, non-main-actor task.
// Only the fresh, cropped composite may cross into the selection service.
enum ShotOCR {
  typealias Reader = @Sendable (Data) async throws -> SelectionServicesLocal.OCRResult

  // Avoid shrinking the entire scrolling capture to the clipboard reader's 4096 px limit.
  // Only the final composite is decoded, so no tile can recover a covered pixel.
  static func recognize(_ data: Data, accurate: Bool) throws -> String {
    let image = try Media.decode(data, maxSize: nil)
    guard image.height > 4096, image.width <= 4096 else {
      return try Media.recognize(data, accurate: accurate)
    }
    var fragments: [Fragment] = []
    for start in stride(from: 0, to: image.height, by: 2048) {
      try Task.checkCancellation()
      try autoreleasepool {
        let end = min(image.height, start + 2048)
        let top = max(0, start - 128), bottom = min(image.height, end + 128)
        let rect = CGRect(x: 0, y: top, width: image.width, height: bottom - top)
        guard let tile = image.cropping(to: rect) else { throw SelectionServicesError.ocr }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: tile, options: [:]).perform([request])
        // The overlap supplies context. Each band owns only centers within its half-open range.
        for item in request.results ?? [] {
          let box = item.boundingBox
          let y = CGFloat(top) + (1 - box.midY) * rect.height
          guard y >= CGFloat(start), y < CGFloat(end),
            let text = item.topCandidates(1).first?.string else { continue }
          fragments.append(Fragment(x: box.minX, y: y, height: box.height * rect.height, text: text))
        }
      }
    }
    return joined(fragments)
  }

  struct Fragment {
    let x: CGFloat
    let y: CGFloat
    let height: CGFloat
    let text: String
  }

  // Vision can split a line into several observations and return them column first.
  static func joined(_ fragments: [Fragment]) -> String {
    var lines: [String] = []
    var row: [Fragment] = []
    func line() -> String { row.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }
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

  static func run(image: ShotImage, history: MarkHistory, crop: CGRect, reader: Reader) async throws
    -> SelectionServicesLocal.OCRResult
  {
    try Task.checkCancellation()
    let pixels = try image.flattened(history.marks, selection: crop)
    try Task.checkCancellation()
    let data = try ShotImage.encodePNG(pixels)
    try Task.checkCancellation()
    let result = try await reader(data)
    try Task.checkCancellation()
    return result
  }
}
