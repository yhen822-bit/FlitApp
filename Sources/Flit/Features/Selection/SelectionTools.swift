import Foundation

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
    case text, english, url, ip, path, json, seconds, milliseconds, date, color, base64, expression
  }

  enum Action: String, CaseIterable, Identifiable, Sendable {
    case openURL, lookupIP, revealPath, qr, calculate, hex, rgb, localDate, utc, seconds, milliseconds
    case uppercase, lowercase, capitalize, removeSpaces, removeBlankLines, fullWidth, halfWidth
    case camel, snake, kebab, prettyJSON, compactJSON
    case urlEncode, urlDecode, base64Encode, base64Decode, unicodeEncode, unicodeDecode

    var id: String { "selection.tools." + rawValue }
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
    let recommendations: [Action]
    let inlineResult: String?
    let swatch: Color?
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

  private static func recognize(_ input: String) throws -> Analysis {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    func result(_ kind: Kind, _ actions: [Action], _ preview: String? = nil, _ color: Color? = nil)
      -> Analysis
    {
      var options = actions
      if input.utf8.count <= qrLimit { options.append(.qr) }
      return Analysis(kind: kind, recommendations: options, inlineResult: preview, swatch: color)
    }
    if value.hasPrefix("{") || value.hasPrefix("[") {
      if let compact = try? SelectionToolsJSON.format(input, pretty: false) {
        return result(.json, [.prettyJSON, .compactJSON], compact)
      }
    }
    try Task.checkCancellation()
    if value.utf8.count <= 4096 {
      if webURL(value) != nil { return result(.url, [.openURL, .urlEncode]) }
      if isIP(value) { return result(.ip, [.lookupIP], value) }
      if isPath(input) { return result(.path, [.revealPath]) }
      if let color = parseColor(value) {
        let hex = value.hasPrefix("#")
        return result(.color, hex ? [.rgb, .hex] : [.hex, .rgb], hex ? color.rgb : color.hex, color)
      }
      if let stamp = timestamp(value) {
        switch stamp.kind {
        case .date: return result(.date, [.milliseconds, .seconds], String(stamp.ms))
        case .seconds: return result(.seconds, [.localDate, .milliseconds], stamp.local)
        default: return result(.milliseconds, [.localDate, .seconds], stamp.local)
        }
      }
      if let answer = try? SelectionToolsMath.evaluate(value) {
        return result(.expression, [.calculate], answer)
      }
    }
    try Task.checkCancellation()
    if let decoded = decode64(input), decoded.unicodeScalars.allSatisfy({
      !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
    }) {
      return result(.base64, [.base64Decode], decoded)
    }
    var actions: [Action] = []
    if input.contains("%"), input.removingPercentEncoding != nil { actions.append(.urlDecode) }
    if input.contains("\\u"), (try? unicodeDecode(input)) != nil { actions.append(.unicodeDecode) }
    let english = value.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) })
      && value.utf8.allSatisfy { $0 < 128 }
    actions += english ? [.uppercase, .lowercase, .capitalize, .camel, .snake, .kebab]
      : [.removeSpaces, .removeBlankLines, .halfWidth, .fullWidth]
    return result(english ? .english : .text, actions + [.urlEncode, .base64Encode, .unicodeEncode])
  }
}
