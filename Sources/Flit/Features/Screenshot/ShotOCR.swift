import Foundation

extension Strings {
  static let readShot = "本机识别文字"
  static let stopReadingShot = "停止识别文字"
}

// Keep rendering and Vision in the same cancellable, non-main-actor task.
// Only the fresh, cropped composite may cross into the selection service.
enum ShotOCR {
  typealias Reader = @Sendable (Data) async throws -> SelectionServicesLocal.OCRResult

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
