import Foundation

/// A value computed from the selection by the same local engines the launcher uses.
struct SelectionValue: Equatable, Sendable, Identifiable {
  let label: String
  let text: String
  let symbol: String
  var color: InstantColor? = nil
  var id: String { label + "\u{1F}" + text }
}

enum SelectionResults {
  /// At most two rows, in the launcher's order: time and units before arithmetic,
  /// unless an explicit expression or a small product asks for arithmetic first.
  static func evaluate(
    _ text: String, now: Date = .now, timeZone: TimeZone = .current
  ) -> [SelectionValue] {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty, query.utf8.count <= 256 else { return [] }
    let forced = query.first == "="
    let small = query.contains("×") && !query.hasSuffix("px")
      && query.wholeMatch(of: /[0-9]{3,6} *× *[0-9]{3,6}/) == nil
    let math: InstantResults.Engine = { input, date, zone in
      InstantMath.evaluate(input, now: date, timeZone: zone)
    }
    let ordered: [InstantResults.Provider] =
      forced || small
      ? [("equal", math), ("clock", InstantTime.evaluate),
        ("arrow.left.arrow.right", InstantUnits.evaluate)]
      : [("clock", InstantTime.evaluate), ("arrow.left.arrow.right", InstantUnits.evaluate),
        ("equal", math)]
    let input = forced ? String(query.dropFirst()).trimmingCharacters(in: .whitespaces) : query
    for (symbol, engine) in ordered {
      let rows = engine(input, now, timeZone)
      guard !rows.isEmpty else { continue }
      let color = InstantColor.parse(query)
      return rows.prefix(2).map {
        SelectionValue(label: $0.label, text: $0.value, symbol: symbol, color: color)
      }
    }
    return []
  }
}

/// Text actions of the bar. Every one runs in this process; none reads the
/// pasteboard, opens a link or touches the source application.
enum SelectionAction: String, CaseIterable, Identifiable, Sendable {
  case uppercase, lowercase, camel, snake, kebab, mergeLines, cleanWhitespace
  case jsonPretty, jsonCompact, base64Decode, base64Encode, urlDecode, urlEncode
  case halfWidth, fullWidth

  var id: String { rawValue }

  var title: String {
    switch self {
    case .uppercase: "转大写"
    case .lowercase: "转小写"
    case .camel: "驼峰命名"
    case .snake: "下划线命名"
    case .kebab: "短横线命名"
    case .mergeLines: "合并断行"
    case .cleanWhitespace: "清理空白"
    case .jsonPretty: "格式化 JSON"
    case .jsonCompact: "压缩 JSON"
    case .base64Decode: "Base64 解码"
    case .base64Encode: "Base64 编码"
    case .urlDecode: "URL 解码"
    case .urlEncode: "URL 编码"
    case .halfWidth: "转半角"
    case .fullWidth: "转全角"
    }
  }

  var symbol: String {
    switch self {
    case .uppercase: "textformat.size"
    case .lowercase: "textformat.size.smaller"
    case .camel: "textformat"
    case .snake: "textformat.subscript"
    case .kebab: "textformat.superscript"
    case .mergeLines: "arrow.merge"
    case .cleanWhitespace: "eraser"
    case .jsonPretty, .jsonCompact: "curlybraces"
    case .base64Decode, .urlDecode: "lock.open"
    case .base64Encode, .urlEncode: "lock"
    case .halfWidth: "arrow.right.to.line"
    case .fullWidth: "arrow.left.and.right.square"
    }
  }

  /// Lower comes first when the bar picks its two content slots. Anything at or
  /// above `overflowRank` is only offered in the More list.
  var rank: Int {
    switch self {
    case .jsonPretty, .jsonCompact: 1
    case .base64Decode, .urlDecode: 2
    case .camel, .snake, .kebab: 3
    case .mergeLines, .cleanWhitespace: 4
    case .uppercase, .lowercase: 5
    case .halfWidth, .fullWidth, .base64Encode, .urlEncode: SelectionAction.overflowRank
    }
  }

  static let overflowRank = 6

  /// Whether the action changes `text`, so the bar only offers what it can do.
  func applies(to text: String) -> Bool { run(text) != nil }

  /// The converted text, or nil when the action does not change anything.
  func run(_ text: String) -> String? {
    switch self {
    case .uppercase: Self.changed(text, text.uppercased())
    case .lowercase: Self.changed(text, text.lowercased())
    case .camel: Self.words(text).map(Self.camel)
    case .snake: Self.words(text).map { $0.map { $0.lowercased() }.joined(separator: "_") }
    case .kebab: Self.words(text).map { $0.map { $0.lowercased() }.joined(separator: "-") }
    case .mergeLines: Self.merge(text)
    case .cleanWhitespace: Self.clean(text)
    case .jsonPretty, .jsonCompact: Self.json(text, pretty: self == .jsonPretty)
    case .base64Decode: Self.base64(text)
    case .base64Encode: Data(text.utf8).base64EncodedString()
    case .urlDecode:
      text.contains("%")
        ? text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding : nil
    case .urlEncode:
      text.addingPercentEncoding(withAllowedCharacters: Self.unreserved)?
        .replacingOccurrences(of: "%20", with: "+")
    case .halfWidth: Self.width(text, full: false)
    case .fullWidth: Self.width(text, full: true)
    }
  }

  private static func changed(_ text: String, _ result: String) -> String? {
    result == text ? nil : result
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  /// Words of a name or phrase: letters and digits split at spaces, underscores,
  /// dashes and capital letters. Nil for anything else, so prose with punctuation
  /// and text without Latin letters keep their case tools only.
  private static func words(_ text: String) -> [String]? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline),
      trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " " || $0 == "_" || $0 == "-") }),
      trimmed.contains(where: \.isLetter)
    else { return nil }
    var words: [String] = []
    var current = ""
    var previousLower = false
    var previousDigit = false
    for char in trimmed {
      if char == " " || char == "_" || char == "-" {
        if !current.isEmpty { words.append(current); current = "" }
        previousLower = false
        previousDigit = false
      } else if char.isUppercase, previousLower || previousDigit && !char.isNumber {
        // A word boundary keeps internal capitals together: "URLSession" is one word.
        words.append(current)
        current = String(char)
        previousLower = false
        previousDigit = false
      } else {
        current.append(char)
        previousLower = char.isLowercase
        previousDigit = char.isNumber
      }
    }
    if !current.isEmpty { words.append(current) }
    return words.isEmpty ? nil : words
  }

  private static func camel(_ words: [String]) -> String {
    zip(words.indices, words).map { index, word in
      index == 0 ? word.lowercased() : word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }.joined()
  }

  /// Lines joined without the line breaks of a copied paragraph. Latin words keep a
  /// space between them; anything else, such as Chinese, joins directly.
  static func merge(_ text: String) -> String? {
    guard text.contains("\n") else { return nil }
    var result = ""
    for raw in text.components(separatedBy: .newlines) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      if let last = result.last, let first = line.first, last.isASCII,
        last.isLetter || last.isNumber, first.isASCII, first.isLetter || first.isNumber
      {
        result += " "
      }
      result += line
    }
    return result.isEmpty || result == text ? nil : result
  }

  /// Tabs and repeated spaces become one space, trailing whitespace and repeated
  /// blank lines go; line breaks themselves stay.
  static func clean(_ text: String) -> String? {
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    var lines = normalized.components(separatedBy: "\n").map { line in
      line.split(omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        .joined(separator: " ")
    }
    while lines.last == "" { lines.removeLast() }
    var kept: [String] = []
    for line in lines where !(line.isEmpty && kept.last == "") { kept.append(line) }
    let result = kept.joined(separator: "\n")
    return result == text ? nil : result
  }

  private static func json(_ text: String, pretty: Bool) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.first == "{" || trimmed.first == "[", let data = trimmed.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data),
      JSONSerialization.isValidJSONObject(object),
      let output = try? JSONSerialization.data(
        withJSONObject: object,
        options: pretty ? [.prettyPrinted, .withoutEscapingSlashes] : [.withoutEscapingSlashes]),
      let result = String(data: output, encoding: .utf8)
    else { return nil }
    return result == text ? nil : result
  }

  /// Strict Base64 of UTF-8 text with a printable result. The guards keep ordinary
  /// words such as "test" from decoding into bytes.
  private static func base64(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 8, trimmed.count % 4 == 0, !trimmed.contains("\n"),
      trimmed.allSatisfy({
        $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=")
      }),
      let data = Data(base64Encoded: trimmed), let result = String(data: data, encoding: .utf8)
    else { return nil }
    let printable = result.filter { scalar in
      scalar == "\n" || scalar == "\t" || scalar == "\r"
        || !CharacterSet.controlCharacters.contains(scalar.unicodeScalars.first!)
    }
    guard printable.count == result.count, result.contains(where: { $0.isLetter || $0.isNumber })
    else { return nil }
    return result
  }

  /// Full-width forms (U+FF01–U+FF5E, ideographic space) map to ASCII and back.
  private static func width(_ text: String, full: Bool) -> String? {
    var result = ""
    for scalar in text.unicodeScalars {
      if full {
        if scalar.value == 0x20 { result.unicodeScalars.append("\u{3000}") }
        else if (0x21...0x7E).contains(scalar.value) {
          result.unicodeScalars.append(Unicode.Scalar(scalar.value + 0xFEE0)!)
        } else { result.unicodeScalars.append(scalar) }
      } else {
        if scalar.value == 0x3000 { result.unicodeScalars.append(" ") }
        else if (0xFF01...0xFF5E).contains(scalar.value) {
          result.unicodeScalars.append(Unicode.Scalar(scalar.value - 0xFEE0)!)
        } else { result.unicodeScalars.append(scalar) }
      }
    }
    return result == text ? nil : result
  }
}

/// What the compact bar offers for one text: a fixed Copy cell, up to two content
/// slots and a More list with everything else.
struct SelectionBarModel: Equatable, Sendable {
  enum Item: Equatable, Sendable, Identifiable {
    case value(SelectionValue), action(SelectionAction)

    var id: String {
      switch self {
      case .value(let value): "value:" + value.id
      case .action(let action): "action:" + action.id
      }
    }
    var title: String {
      switch self {
      case .value(let value): value.text
      case .action(let action): action.title
      }
    }
    var symbol: String {
      switch self {
      case .value(let value): value.symbol
      case .action(let action): action.symbol
      }
    }
    var color: InstantColor? {
      if case .value(let value) = self { value.color }
      else { nil }
    }
    /// One sentence for the hover tip.
    var hint: String {
      switch self {
      case .value(let value): "\(value.label)，点击复制结果"
      case .action(let action): "\(action.title)，点击复制结果"
      }
    }
  }

  let slots: [Item]
  let menu: [Item]
  var more = false

  static func make(text: String, values: [SelectionValue]? = nil) -> SelectionBarModel {
    let values = values ?? SelectionResults.evaluate(text)
    let applicable = SelectionAction.allCases.filter { $0.applies(to: text) }
      .sorted { $0.rank == $1.rank ? $0.rawValue < $1.rawValue : $0.rank < $1.rank }
    // Encoders and width changes are always possible; they wait in More.
    let everything = values.map(Item.value)
      + applicable.filter { $0.rank < SelectionAction.overflowRank }.map(Item.action)
    let overflow = applicable.filter { $0.rank >= SelectionAction.overflowRank }.map(Item.action)
    let slots = Array(everything.prefix(2))
    return SelectionBarModel(slots: slots, menu: everything.filter { !slots.contains($0) } + overflow)
  }

  /// Tapping a slot or a menu row copies this text.
  func output(_ item: Item, text: String) -> String? {
    switch item {
    case .value(let value): value.text
    case .action(let action): action.run(text)
    }
  }
}
