import CoreImage
import Foundation

extension SelectionTools {
  static func convert(_ action: Action, _ input: String) throws -> Output {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    switch action {
    case .openURL:
      if let url = webAddress(value) { return .openURL(url) }
    case .lookupIP:
      if isIP(value) { return .ip(value) }
    case .revealPath:
      if isPath(input) { return .revealPath(input) }
    case .qr:
      guard input.utf8.count <= qrLimit else { throw Failure.tooLong }
      let filter = CIFilter(name: "CIQRCodeGenerator", parameters: [
        "inputMessage": Data(input.utf8), "inputCorrectionLevel": "M",
      ])
      if let image = filter?.outputImage {
        let padded = image.composited(over: CIImage(color: .white).cropped(
          to: image.extent.insetBy(dx: -4, dy: -4)))
        if let data = CIContext().pngRepresentation(
          of: padded.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
          format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        { return .qrPNG(data) }
      }
    case .calculate: return .text(try SelectionToolsMath.evaluate(value))
    case .hex, .rgb:
      if let color = parseColor(value) { return .text(action == .hex ? color.hex : color.rgb) }
    case .localDate, .utc, .seconds, .milliseconds:
      guard let stamp = timestamp(value) else { throw Failure.invalid }
      if action == .localDate { return .text(stamp.local) }
      if action == .utc { return .text(stamp.utc) }
      if action == .milliseconds { return .text(String(stamp.ms)) }
      return .text(NSDecimalNumber(decimal: Decimal(stamp.ms) / 1000).stringValue)
    case .uppercase: return .text(input.uppercased())
    case .lowercase: return .text(input.lowercased())
    case .capitalize: return .text(input.capitalized)
    case .removeSpaces: return .text(input.components(separatedBy: .whitespaces).joined())
    case .removeBlankLines:
      var output = ""
      input.enumerateSubstrings(in: input.startIndex..., options: .byLines) { line, _, range, _ in
        if let line, !line.trimmingCharacters(in: .whitespaces).isEmpty { output += input[range] }
      }
      return .text(output)
    case .fullWidth, .halfWidth:
      if let text = input.applyingTransform(.fullwidthToHalfwidth, reverse: action == .fullWidth) {
        return .text(text)
      }
    case .camel, .snake, .kebab:
      let spaced = input.replacingOccurrences(
        of: #"([A-Z])([A-Z][a-z])"#, with: "$1 $2", options: .regularExpression
      ).replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
      let words = spaced.lowercased().split { $0.isWhitespace || $0 == "-" || $0 == "_" }
      guard let first = words.first else { throw Failure.invalid }
      if action == .camel {
        return .text(String(first) + words.dropFirst().map {
          $0.prefix(1).uppercased() + $0.dropFirst()
        }.joined())
      }
      return .text(words.joined(separator: action == .snake ? "_" : "-"))
    case .prettyJSON, .compactJSON:
      return .text(try SelectionToolsJSON.format(input, pretty: action == .prettyJSON))
    case .urlEncode:
      let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
      if let encoded = input.addingPercentEncoding(withAllowedCharacters: safe) { return .text(encoded) }
    case .urlDecode:
      if let decoded = input.removingPercentEncoding { return .text(decoded) }
    case .base64Encode: return .text(Data(input.utf8).base64EncodedString())
    case .base64Decode:
      if let decoded = decode64(input) { return .text(decoded) }
    case .unicodeEncode:
      var encoded = ""
      for (index, unit) in input.utf16.enumerated() {
        if index % 512 == 0 { try Task.checkCancellation() }
        encoded += String(format: "\\u%04X", unit)
      }
      return .text(encoded)
    case .unicodeDecode: return .text(try unicodeDecode(input))
    case .mergeLines:
      let merged = SelectionToolsText.mergeLines(input)
      guard merged != input else { throw Failure.invalid }
      return .text(merged)
    case .cleanWhitespace:
      let cleaned = SelectionToolsText.cleanWhitespace(input)
      guard cleaned != input else { throw Failure.invalid }
      return .text(cleaned)
    case .convertUnits:
      let rows = InstantUnits.evaluate(value, now: Date(), timeZone: .current)
      guard !rows.isEmpty else { throw Failure.invalid }
      return .text(rows.map(\.value).joined(separator: "\n"))
    }
    throw Failure.invalid
  }

  static func decode64(_ input: String) -> String? {
    guard let data = Data(base64Encoded: input), data.base64EncodedString() == input else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func unicodeDecode(_ input: String) throws -> String {
    var units = input.utf16.makeIterator()
    var output: [UInt16] = []
    while let unit = units.next() {
      guard unit == 92 else { output.append(unit); continue }
      guard units.next() == 117 else { throw Failure.invalid }
      var value: UInt16 = 0
      for _ in 0..<4 {
        guard let code = units.next(), code < 128, let scalar = UnicodeScalar(code),
          let digit = Character(scalar).hexDigitValue else { throw Failure.invalid }
        value = value * 16 + UInt16(digit)
      }
      output.append(value)
    }
    let text = String(decoding: output, as: UTF16.self)
    guard text.utf16.elementsEqual(output) else { throw Failure.invalid }
    return text
  }
}
