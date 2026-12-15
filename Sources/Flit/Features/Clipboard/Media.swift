import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Vision

extension ClipPayload {
  var imageData: Data? {
    for item in items {
      for key in ["public.png", "public.tiff", "public.jpeg", "public.heic"] {
        if let data = item[key] { return data }
      }
    }
    return nil
  }

  var files: [String] {
    items.compactMap {
      guard let bytes = $0["public.file-url"],
        let url = URL(dataRepresentation: bytes, relativeTo: nil),
        url.isFileURL
      else { return nil }
      return url.path
    }
  }

  func plainText() -> String {
    if !text.isEmpty { return text }
    if !files.isEmpty { return files.joined(separator: "\n") }
    for item in items {
      if let data = item["public.rtf"],
        let rich = NSAttributedString(rtf: data, documentAttributes: nil)
      {
        return rich.string
      }
      if let data = item["public.html"], let html = String(data: data, encoding: .utf8) {
        // Strip markup locally without initiating web requests.
        return html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
          .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
          .replacingOccurrences(of: "&amp;", with: "&")
      }
    }
    return ""
  }
}

enum Media {
  static func png(_ data: Data, maxSize: Int? = nil) throws -> Data {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      throw HistoryError.removed
    }
    let image: CGImage?
    if let maxSize {
      let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSize,
      ]
      image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
    } else {
      image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    let result = NSMutableData()
    guard let image,
      let out = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil)
    else {
      throw HistoryError.removed
    }
    CGImageDestinationAddImage(out, image, nil)
    guard CGImageDestinationFinalize(out) else { throw HistoryError.removed }
    return result as Data
  }

  static func qrCodes(_ data: Data) throws -> String {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(data: data, options: [:]).perform([request])
    return request.results?.compactMap(\.payloadStringValue).joined(separator: "\n") ?? ""
  }

  static func recognize(_ data: Data, accurate: Bool) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = accurate ? .accurate : .fast
    request.automaticallyDetectsLanguage = true
    try VNImageRequestHandler(data: data, options: [:]).perform([request])
    return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
      ?? ""
  }
}

extension Storage {
  func recordOCR(_ clip: Clip, text: String) throws -> Bool {
    guard var current = try history().first(where: { $0.id == clip.id }), current.date == clip.date
    else { return false }
    current.ocr = text
    current.scanned = true
    try save([clip.id: current], scope: "clips")
    return true
  }

  func previewData(_ id: String, large: Bool) throws -> Data {
    let thumb = try folder(id).appending(path: "thumbnail.png")
    if !large, let data = try? Data(contentsOf: thumb) { return data }
    guard let image = try payload(id).imageData else { throw HistoryError.removed }
    let data = try Media.png(image, maxSize: large ? 1400 : 96)
    if !large { try data.write(to: thumb, options: .atomic) }
    return data
  }
}

struct ClipImage: View {
  let store: Storage
  let id: String
  let large: Bool
  @State private var image: NSImage?
  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        Image(systemName: "photo")
      }
    }.task(id: id) {
      image = nil
      if let data = try? await store.previewData(id, large: large), !Task.isCancelled {
        image = NSImage(data: data)
      }
    }
  }
}

extension Clipboard {
  func scheduleOCR() {
    guard config.recognize, let store else {
      ocrTask?.cancel()
      ocrTask = nil
      return
    }
    guard ocrTask == nil else { return }
    ocrTask = Task {
      var attempted = Set<String>()
      while !Task.isCancelled, config.recognize,
        let clip = entries.first(where: {
          $0.kind == .image && $0.scanned != true && !attempted.contains($0.id)
        })
      {
        attempted.insert(clip.id)
        do {
          guard let data = try await store.payload(clip.id).imageData else { continue }
          let accurate = config.accurate
          let text = try await Task.detached(priority: .utility) {
            try Media.recognize(data, accurate: accurate)
          }.value
          guard !Task.isCancelled, config.recognize else { break }
          if try await store.recordOCR(clip, text: text) { entries = try await store.history() }
        } catch { message = Strings.clipError }
      }
      if !Task.isCancelled { ocrTask = nil }
    }
  }

  func media(_ action: ClipAction, clip: Clip) {
    let urls = clip.paths.map { URL(fileURLWithPath: $0) }
    if action == .openFiles {
      for url in urls { NSWorkspace.shared.open(url) }
      return
    }
    if action == .reveal {
      NSWorkspace.shared.activateFileViewerSelecting(urls)
      return
    }
    var output: URL?
    if action == .saveImage {
      let dialog = NSSavePanel()
      dialog.allowedContentTypes = [.png]
      dialog.nameFieldStringValue = "Flit.png"
      NSApp.activate()
      guard dialog.runModal() == .OK else { return }
      output = dialog.url
    }
    Task {
      do {
        guard let data = try await store?.payload(clip.id).imageData else {
          throw HistoryError.removed
        }
        let accurate = config.accurate
        if action == .copyText || action == .copyQR {
          let text = try await Task.detached {
            try action == .copyQR ? Media.qrCodes(data) : Media.recognize(data, accurate: accurate)
          }.value
          guard !text.isEmpty else {
            Dialog.message(action == .copyQR ? Strings.noQR : Strings.noText)
            return
          }
          Board.copy(text)
        } else {
          let destination = output
          let png = try await Task.detached {
            let bytes = try Media.png(data)
            if let destination { try bytes.write(to: destination, options: .atomic) }
            return bytes
          }.value
          if destination == nil { Board.write(ClipPayload(items: [["public.png": png]], text: "")) }
        }
      } catch { Dialog.message(Strings.clipError) }
    }
  }
}
