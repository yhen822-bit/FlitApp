import Foundation

// A color parsed from `#RGB`, `#RRGGBB` or `rgb(r, g, b)`.
struct InstantColor: Equatable, Sendable {
  let red, green, blue: UInt8
  var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
  var rgb: String { "rgb(\(red), \(green), \(blue))" }

  static func parse(_ value: String) -> InstantColor? {
    guard value.utf8.count <= 64 else { return nil }
    if value.hasPrefix("#") {
      let digits = value.dropFirst()
      guard [3, 6].contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isHexDigit })
      else { return nil }
      let expanded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
      guard let n = Int(expanded, radix: 16) else { return nil }
      return InstantColor(red: UInt8(n >> 16), green: UInt8(n >> 8 & 255), blue: UInt8(n & 255))
    }
    guard value.lowercased().hasPrefix("rgb("), value.hasSuffix(")") else { return nil }
    let parts = value.dropFirst(4).dropLast().split(separator: ",", omittingEmptySubsequences: false)
    let bytes = parts.compactMap { part -> UInt8? in
      let s = part.trimmingCharacters(in: .whitespaces)
      return s.allSatisfy({ $0.isASCII && $0.isNumber }) ? UInt8(s) : nil
    }
    guard parts.count == 3, bytes.count == 3 else { return nil }
    return InstantColor(red: bytes[0], green: bytes[1], blue: bytes[2])
  }
}
