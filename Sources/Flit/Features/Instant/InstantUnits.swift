import Foundation

enum InstantUnits {
  typealias Row = (label: String, value: String)

  static func evaluate(_ input: String, now: Date, timeZone: TimeZone) -> [Row] {
    guard input.utf8.prefix(257).count <= 256 else { return [] }
    let text = input.trimmingCharacters(in: .whitespaces)
    guard let first = text.first, !text.contains(where: \.isNewline) else { return [] }
    if first == "#" || first == "r" || first == "R" {
      guard let color = SelectionTools.parseColor(text) else { return [] }
      let hex: Row = ("HEX", color.hex)
      let rgb: Row = ("RGB", color.rgb)
      return first == "#" ? [rgb, hex] : [hex, rgb]
    }
    guard first.isNumber || "+-.".contains(first) else { return [] }
    if let match = text.wholeMatch(of: /([1-9][0-9]{1,5}) *[×xX] *([1-9][0-9]{1,5})(?: *px)?/),
       let width = Int(match.1), let height = Int(match.2) {
      var a = width
      var b = height
      while b != 0 { (a, b) = (b, a % b) }
      return [("宽高比", "\(width / a):\(height / a)"), ("像素数", String(width * height))]
    }

    let separator = text.firstMatch(of: #/转为?|换算成|换算为|等于多少|等于|是多少|->|→| (?i:to) /#)?.range
      ?? text.range(of: " in ", options: [.caseInsensitive, .backwards])
    let source = separator.map { text[..<$0.lowerBound].trimmingCharacters(in: .whitespaces) } ?? text
    let target = separator.map { text[$0.upperBound...].trimmingCharacters(in: .whitespaces) }
    guard target != "" else { return [] }
    if let radix = radixRows(source, target: target) { return radix }
    guard let match = source.wholeMatch(of: /([+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)) *(.*)/),
          match.1.count <= 24, let number = Double(match.1),
          let from = unit(String(match.2), explicit: target != nil) else { return [] }
    let standard = (number - from.origin) * from.scale
    guard from.dimension != .temperature || standard >= -273.15 - 1e-12 else { return [] }
    return (target.map { [$0] } ?? from.suggestions).compactMap { name in
      guard let to = unit(name, explicit: true), from.dimension == to.dimension,
            from.symbol != to.symbol else { return nil }
      var value = standard / to.scale + to.origin
      if from.dimension == .temperature && abs(value) < 1e-12 { value = 0 }
      guard value.isFinite else { return nil }
      // Keep exact IEC integers such as 1 PiB in bytes copyable without rounding.
      let formatted = Int64(exactly: value).map { String($0) } ?? String(format: "%.14g", value)
      return (to.symbol, formatted + " " + to.symbol)
    }
  }

  private static func unit(_ name: String, explicit: Bool) -> Unit? {
    if explicit && (name == "C" || name == "F") { return units["°" + name] }
    if !explicit && ["K", "分", "日", "时", "码"].contains(name) { return nil }
    if let unit = units[name] { return unit }
    guard name.count > 2, name.allSatisfy({ $0.isLetter || $0 == " " }) else { return nil }
    let word = name.lowercased()
    if word.hasSuffix("bps") { return nil }
    return units[word]
  }

  private static let bases = [
    (10, "", ["dec", "decimal", "十进制"]),
    (16, "0x", ["hex", "hexadecimal", "十六进制"]),
    (2, "0b", ["bin", "binary", "二进制"]),
    (8, "0o", ["oct", "octal", "八进制"]),
  ]

  private static func radixRows(_ source: String, target: String?) -> [Row]? {
    let lower = source.lowercased()
    let prefix = bases.first { !$0.1.isEmpty && lower.hasPrefix($0.1) }
    guard prefix != nil || target != nil else { return nil }
    let base = prefix?.0 ?? 10
    let digits = lower.dropFirst(prefix?.1.count ?? 0)
    guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
          let number = UInt64(digits, radix: base) else { return nil }
    return bases.compactMap { radix, marker, names in
      guard radix != base, target.map({ names.contains($0.lowercased()) || $0 == "\(radix)进制" }) ?? true
      else { return nil }
      return ("\(radix) 进制", marker + String(number, radix: radix, uppercase: true))
    }
  }
}
