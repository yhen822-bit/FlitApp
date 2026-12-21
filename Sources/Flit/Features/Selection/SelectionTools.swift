import Foundation
import NaturalLanguage

enum SelectionTools {
  static let maxBytes = 65_536
  static let qrLimit = 2_000

  enum Failure: LocalizedError {
    case invalid, tooLong, tooDeep, arithmetic

    var errorDescription: String? {
      switch self {
      case .invalid: "格式无效或不支持此转换"
      case .tooLong: "内容过长"
      case .tooDeep: "嵌套层数过多"
      case .arithmetic: "无法计算或结果超出范围"
      }
    }
  }

  enum Kind: Sendable {
    case text, english, url, ip, path, json, seconds, milliseconds, date, color, base64, expression, units
    case encoded
  }

  enum Action: String, CaseIterable, Identifiable, Sendable {
    case openURL, lookupIP, revealPath, qr, calculate, hex, rgb, localDate, utc, seconds, milliseconds
    case uppercase, lowercase, capitalize, removeSpaces, removeBlankLines, fullWidth, halfWidth
    case camel, snake, kebab, prettyJSON, compactJSON
    case urlEncode, urlDecode, base64Encode, base64Decode, unicodeEncode, unicodeDecode
    case mergeLines, cleanWhitespace, convertUnits

    static let prefix = "selection.tools."
    var id: String { Self.prefix + rawValue }
    init?(id: String) {
      guard id.hasPrefix(Self.prefix) else { return nil }
      self.init(rawValue: String(id.dropFirst(Self.prefix.count)))
    }
    var title: String {
      switch self {
      case .openURL: "打开网址"
      case .lookupIP: "用浏览器打开 IP 地址"
      case .revealPath: "在访达中显示"
      case .qr: "生成二维码"
      case .calculate: "计算"
      case .hex: "转为 HEX"
      case .rgb: "转为 RGB"
      case .localDate: "转为本地日期（" + TimeZone.current.identifier + "）"
      case .utc: "转为日期（UTC）"
      case .seconds: "转为 Unix 秒"
      case .milliseconds: "转为 Unix 毫秒"
      case .uppercase: "转大写"
      case .lowercase: "转小写"
      case .capitalize: "单词首字母大写"
      case .removeSpaces: "去除空格"
      case .removeBlankLines: "去除空行"
      case .fullWidth: "转全角"
      case .halfWidth: "转半角"
      case .camel: "转小驼峰"
      case .snake: "转下划线"
      case .kebab: "转短横线"
      case .prettyJSON: "美化 JSON"
      case .compactJSON: "压缩 JSON"
      case .urlEncode: "URL 编码"
      case .urlDecode: "URL 解码"
      case .base64Encode: "Base64 编码"
      case .base64Decode: "Base64 解码"
      case .unicodeEncode: "Unicode 编码"
      case .unicodeDecode: "Unicode 解码"
      case .mergeLines: "合并断行"
      case .cleanWhitespace: "清理空白"
      case .convertUnits: "全部换算结果"
      }
    }
  }

  struct Color: Equatable, Sendable {
    let red, green, blue: UInt8
    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    var rgb: String { "rgb(\(red), \(green), \(blue))" }
  }

  enum Output: Equatable, Sendable {
    case text(String), qrPNG(Data), openURL(URL), revealPath(String), ip(String)
  }

  struct Analysis: Sendable {
    let kind: Kind
    /// Actions tied to this content that are valid for it and change it, most useful first.
    let recommendations: [Action]
    /// The value of the most useful action.
    let inlineResult: String?
    /// The catalog action whose conversion `inlineResult` is. The value is only
    /// shown while that action is offered, so hiding the action hides the result.
    let resultAction: Action?
    let swatch: Color?
    /// Dominant language of prose, or the language of one known English word,
    /// when one was determined.
    let language: String?
    /// Text actions that succeed on this input and produce something different.
    let applicable: Set<Action>
  }

  static func analyze(_ input: String) async throws -> Analysis {
    try validate(input)
    let result = try recognize(input)
    try Task.checkCancellation()
    return result
  }

  static func perform(_ action: Action, on input: String) async throws -> Output {
    try validate(input)
    let result = try convert(action, input)
    try Task.checkCancellation()
    return result
  }

  private static func validate(_ input: String) throws {
    try Task.checkCancellation()
    guard input.utf8.prefix(maxBytes + 1).count <= maxBytes else { throw Failure.tooLong }
    guard !input.isEmpty else { throw Failure.invalid }
  }

  /// Everything the engines know about one selection, computed once.
  private struct Findings {
    let value: String
    let now: Date
    let color: Color?
    let stamp: Timestamp?
    /// `stamp` when a bare number falls inside the window that excludes order numbers.
    let recent: Timestamp?
    let math: (label: String, value: String)?
    var units: [(label: String, value: String)] = []
    var json: (pretty: String?, compact: String?)?
    var applicable = Set<Action>()

    var resolution: Bool {
      value.rangeOfCharacter(from: .newlines) == nil
        && value.wholeMatch(of: /[0-9]{3,6} *[×xX] *[0-9]{3,6}(?: *px)?/) != nil
    }
  }

  private static func examine(_ input: String) -> Findings {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let now = Date()
    let color = parseColor(value)
    var findings = Findings(
      value: value, now: now, color: color, stamp: timestamp(value), recent: recent(value, now: now),
      math: InstantMath.evaluate(value, now: now, timeZone: .current).first)
    // A rejected color such as "#123" must not come back through the units engine.
    findings.units = color == nil ? InstantUnits.evaluate(value, now: now, timeZone: .current) : []
    if value.hasPrefix("{") || value.hasPrefix("[") {
      findings.json = (try? SelectionToolsJSON.format(input, pretty: true),
        try? SelectionToolsJSON.format(input, pretty: false))
    }
    var result = Set<Action>()
    for action in Action.allCases {
      if Task.isCancelled { break }
      // Encoding always produces new text, and the QR code is not text. The
      // kind-specific conversions are judged from the engine results below.
      switch action {
      case .openURL, .lookupIP, .revealPath, .qr, .base64Encode, .unicodeEncode: continue
      case .hex, .rgb, .calculate, .convertUnits, .prettyJSON, .compactJSON, .localDate, .utc, .seconds,
        .milliseconds: continue
      default: break
      }
      if case .text(let text) = try? convert(action, input), text != input { result.insert(action) }
    }
    if let color {
      if color.hex != value { result.insert(.hex) }
      if color.rgb != value { result.insert(.rgb) }
    }
    if let stamp = findings.stamp {
      if stamp.local != value { result.insert(.localDate) }
      if stamp.utc != value { result.insert(.utc) }
      if NSDecimalNumber(decimal: Decimal(stamp.ms) / 1000).stringValue != value { result.insert(.seconds) }
      if String(stamp.ms) != value { result.insert(.milliseconds) }
    }
    if findings.math != nil { result.insert(.calculate) }
    if !findings.units.isEmpty { result.insert(.convertUnits) }
    if let pretty = findings.json?.pretty, pretty != input { result.insert(.prettyJSON) }
    if let compact = findings.json?.compact, compact != input { result.insert(.compactJSON) }
    findings.applicable = result
    return findings
  }

  private static func recognize(_ input: String) throws -> Analysis {
    let findings = examine(input)
    let value = findings.value
    func result(
      _ kind: Kind, _ actions: [Action] = [], _ preview: String? = nil, via action: Action? = nil,
      _ color: Color? = nil, _ language: String? = nil
    ) -> Analysis {
      let tied = actions.filter { findings.applicable.contains($0) || [.openURL, .lookupIP, .revealPath].contains($0) }
      return Analysis(
        kind: kind, recommendations: tied, inlineResult: preview, resultAction: preview == nil ? nil : action,
        swatch: color, language: language, applicable: findings.applicable)
    }
    try Task.checkCancellation()
    if let json = findings.json {
      // Show the direction that changes the text; the other one repeats the selection.
      if value.contains("\n"), let compact = json.compact {
        return result(.json, [], compact, via: .compactJSON)
      } else if let pretty = json.pretty {
        return result(.json, [], pretty, via: .prettyJSON)
      }
    }
    if let host = webAddress(value)?.host { return result(.url, [.urlDecode, .openURL], host) }
    if isIP(value) { return result(.ip, [.lookupIP]) }
    if isPath(input) { return result(.path, [.revealPath]) }
    if let color = findings.color, believableColor(value) {
      return value.hasPrefix("#")
        ? result(.color, [], color.rgb, via: .rgb, color) : result(.color, [], color.hex, via: .hex, color)
    }
    if let answer = findings.units.first, findings.resolution {
      return result(.units, [.convertUnits], answer.value, via: .convertUnits)
    }
    if let stamp = findings.recent {
      switch stamp.kind {
      case .date:
        // The weekday is a local description, not the output of a catalog action.
        return value.count == 10
          ? result(.date, [.seconds, .milliseconds], stamp.describe(now: findings.now))
          : result(.date, [.seconds, .milliseconds], stamp.local, via: .localDate)
      case .seconds: return result(.seconds, [.milliseconds, .utc], stamp.local, via: .localDate)
      default: return result(.milliseconds, [.seconds, .utc], stamp.local, via: .localDate)
      }
    }
    if let answer = findings.math {
      return result(
        .expression, [], answer.label == Strings.calculation ? answer.value : "\(answer.label) \(answer.value)",
        via: .calculate)
    }
    if let answer = findings.units.first { return result(.units, [.convertUnits], answer.value, via: .convertUnits) }
    try Task.checkCancellation()
    if let decoded = decode64(input), looksEncoded(value), decoded.contains(where: \.isLetter), readable(decoded) {
      return result(.base64, [], decoded, via: .base64Decode)
    }
    // Whole-string escapes decode to one answer; anything mixed stays a menu action.
    if value.contains("%"), value.range(of: #"^[A-Za-z0-9\-._~%]+$"#, options: .regularExpression) != nil,
      let decoded = input.removingPercentEncoding, decoded != input
    {
      return result(.encoded, [], decoded, via: .urlDecode)
    }
    if value.range(of: #"^(\\u[0-9A-Fa-f]{4})+$"#, options: .regularExpression) != nil,
      let decoded = try? unicodeDecode(input)
    {
      return result(.encoded, [], decoded, via: .unicodeDecode)
    }
    let english = value.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) })
      && value.utf8.allSatisfy { $0 < 128 }
    // Multi-line text gets practical cleanups; case and naming conversions stay in More.
    let lines = value.contains("\n") ? [Action.mergeLines, .cleanWhitespace].filter { findings.applicable.contains($0) } : []
    return result(english ? .english : .text, lines, nil, nil, proseLanguage(value) ?? wordLanguage(value))
  }

  /// Language is reported only for text that reads as prose, or for one word the
  /// system's word list knows. Short or code-like fragments make the recognizer
  /// guess, and a wrong guess would lead with a translation nobody asked for.
  private static func proseLanguage(_ value: String) -> String? {
    let code: Set<Character> = ["{", "}", "[", "]", "(", ")", "=", ";", "<", ">", "_", "\\", "|", "@", "#", "$", "*", "~", "`"]
    let letters = value.unicodeScalars.filter { $0.properties.isAlphabetic }.count
    guard !value.contains(where: code.contains), letters >= 8 else { return nil }
    let words = value.split { $0.isWhitespace || $0.isNewline }.filter { $0.contains(where: \.isLetter) }.count
    guard words >= 2 || value.unicodeScalars.contains(where: { $0.value > 0x2E7F }) else { return nil }
    return NLLanguageRecognizer.dominantLanguage(for: value)?.rawValue
  }

  /// One English word, as a double-click selects it. The word list decides;
  /// asked about a single word, the recognizer guesses between languages. Short
  /// words belong to several languages, and capital letters inside the word mark
  /// an abbreviation or an identifier rather than a word from a sentence.
  private static func wordLanguage(_ value: String) -> String? {
    guard value.count >= 5, value.allSatisfy({ $0.isASCII && $0.isLetter }),
      !value.dropFirst().contains(where: \.isUppercase),
      SelectionWordList.english.contains(value.lowercased())
    else { return nil }
    return "en"
  }

  /// Decoded text is offered when it reads as ordinary letters: printable ASCII
  /// or CJK and fullwidth punctuation. Words that merely happen to decode often
  /// produce mixed scripts.
  private static func readable(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) || $0.value > 0x2E7F }
  }
}
