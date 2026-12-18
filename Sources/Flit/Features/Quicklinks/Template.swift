import Foundation

enum LinkError: Error { case invalid, missing, version, duplicate }

struct Template: Sendable {
  struct Argument: Equatable, Sendable {
    var name: String
    var initial: String?
    var options: [String] = []
  }

  private enum Part: Sendable {
    case literal(String)
    case argument(Int)
    case clipboard
  }

  private(set) var usesClipboard = false
  private var parts: [Part] = []
  private(set) var arguments: [Argument] = []
  private let local: Bool
  private static let safe = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

  init(_ source: String) throws {
    local = source.hasPrefix("/") || source.hasPrefix("~/") || source == "~"
    var remaining = source[...]
    var literal = ""
    var prefix = ""
    while !remaining.isEmpty {
      if remaining.hasPrefix("{{") || remaining.hasPrefix("}}") {
        literal.append(remaining.removeFirst())
        remaining.removeFirst()
        continue
      }
      guard remaining.first != "}" else { throw LinkError.invalid }
      guard remaining.first == "{" else {
        literal.append(remaining.removeFirst())
        continue
      }
      parts.append(.literal(literal))
      prefix += literal
      literal = ""
      if !local { try Self.checkPosition(prefix) }
      if remaining.hasPrefix("{clipboard}") {
        remaining.removeFirst("{clipboard}".count)
        usesClipboard = true
        parts.append(.clipboard)
        prefix += "x"
        continue
      }
      let arg = try Self.parse(&remaining)
      if let existing = arguments.firstIndex(where: { $0.name == arg.name }) {
        guard arg == arguments[existing] || (arg.initial == nil && arg.options.isEmpty) else {
          throw LinkError.invalid
        }
        parts.append(.argument(existing))
      } else {
        guard arguments.count < 3 else { throw LinkError.invalid }
        parts.append(.argument(arguments.count))
        arguments.append(arg)
      }
      prefix += "x"
    }
    parts.append(.literal(literal))
    _ = try url(values: arguments.map { $0.options.first ?? "x" }, clipboard: "x")
  }

  private static func checkPosition(_ prefix: String) throws {
    guard let colon = prefix.firstIndex(of: ":") else { throw LinkError.invalid }
    let after = prefix[prefix.index(after: colon)...]
    if after.contains("#") { return }
    if let mark = after.firstIndex(of: "?") {
      guard
        after[mark...].split(separator: "&", omittingEmptySubsequences: false).last?.contains("=")
          == true
      else {
        throw LinkError.invalid
      }
    } else if after.hasPrefix("//") && !after.dropFirst(2).contains("/") {
      throw LinkError.invalid
    }
  }

  private static func parse(_ input: inout Substring) throws -> Argument {
    func spaces() { while input.first?.isWhitespace == true { input.removeFirst() } }
    func take(_ char: Character) throws {
      guard input.first == char else { throw LinkError.invalid }
      input.removeFirst()
    }
    func quoted() throws -> String {
      let start = input.startIndex
      try take("\"")
      while let char = input.popFirst() {
        if char == "\\" {
          guard input.popFirst() != nil else { throw LinkError.invalid }
        } else if char == "\"" {
          let bytes = input.base[start..<input.startIndex].utf8
          return try JSONDecoder().decode(String.self, from: Data(bytes))
        }
      }
      throw LinkError.invalid
    }
    guard input.hasPrefix("{argument") else { throw LinkError.invalid }
    input.removeFirst(9)
    var result = Argument(name: "")
    var keys = Set<String>()
    while input.first != "}" {
      guard input.first?.isWhitespace == true else { throw LinkError.invalid }
      spaces()
      if input.first == "}" { break }
      let key = String(input.prefix(while: { $0.isLetter }))
      guard keys.insert(key).inserted else { throw LinkError.invalid }
      input.removeFirst(key.count)
      spaces()
      try take("=")
      spaces()
      switch key {
      case "name": result.name = try quoted()
      case "default": result.initial = try quoted()
      case "options":
        try take("[")
        var seen = Set<String>()
        repeat {
          spaces()
          let value = try quoted()
          guard !value.isEmpty, seen.insert(value).inserted else { throw LinkError.invalid }
          result.options.append(value)
          spaces()
          if input.first == "]" {
            input.removeFirst()
            break
          }
          try take(",")
        } while true
      default: throw LinkError.invalid
      }
    }
    try take("}")
    guard !Fuzzy.normalize(result.name).isEmpty else { throw LinkError.invalid }
    if let initial = result.initial, !result.options.isEmpty, !result.options.contains(initial) {
      throw LinkError.invalid
    }
    return result
  }

  func url(values: [String], clipboard: String? = nil) throws -> URL {
    var text = ""
    for part in parts {
      let value: String
      switch part {
      case .literal(let literal):
        text += literal
        continue
      case .clipboard:
        guard let clipboard, !clipboard.isEmpty else { throw LinkError.missing }
        value = clipboard
      case .argument(let i):
        let arg = arguments[i]
        let raw = values.indices.contains(i) ? values[i] : ""
        guard let argument = raw.isEmpty ? arg.initial : raw else { throw LinkError.missing }
        value = argument
        guard arg.options.isEmpty || arg.options.contains(value) else { throw LinkError.invalid }
      }
      if local {
        text += value
      } else if let encoded = value.addingPercentEncoding(withAllowedCharacters: Self.safe) {
        text += encoded
      } else {
        throw LinkError.invalid
      }
    }
    if local { return URL(fileURLWithPath: (text as NSString).expandingTildeInPath) }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme != "file",
      !["javascript", "data"].contains(scheme)
    else { throw LinkError.invalid }
    if ["https", "http"].contains(scheme), url.host?.isEmpty != false { throw LinkError.invalid }
    return url
  }
}

struct Quicklink: Codable, Sendable, Identifiable, Equatable {
  var id: String { name }
  var name = ""
  var link = ""
  var iconName: String?
  var openWith: String?
  var hidden = false
  var shortcode: String?
  var codeKey: String? {
    guard let shortcode else { return nil }
    let key = Fuzzy.normalize(shortcode)
    return key.isEmpty ? nil : key
  }

  func conflicts(with others: [Quicklink], aliases: Set<String>) -> Bool {
    guard let codeKey else { return false }
    return aliases.contains(codeKey) || others.contains { $0.codeKey == codeKey }
  }

  enum CodingKeys: CodingKey { case name, link, iconName, openWith, hidden, shortcode }
  init() {}
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    link = try c.decode(String.self, forKey: .link)
    iconName = try c.decodeIfPresent(String.self, forKey: .iconName)
    openWith = try c.decodeIfPresent(String.self, forKey: .openWith)
    shortcode = try c.decodeIfPresent(String.self, forKey: .shortcode)
    shortcode = codeKey
    hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
  }

  func validate() throws {
    guard !Fuzzy.normalize(name).isEmpty else { throw LinkError.invalid }
    _ = try Template(link)
  }
}

struct LinkArchive: Codable, Sendable {
  var schemaVersion = 1
  var items: [Quicklink]

  func merging(into existing: [Quicklink], aliases: Set<String> = []) throws -> [Quicklink] {
    guard schemaVersion == 1 else { throw LinkError.version }
    var used = Set(existing.map { Fuzzy.normalize($0.name) })
    var codes = aliases.union(existing.compactMap(\.codeKey))
    var merged = existing
    for var item in items {
      try item.validate()
      if let key = item.codeKey, !codes.insert(key).inserted { throw LinkError.duplicate }
      let base = item.name
      var number = 2
      while !used.insert(Fuzzy.normalize(item.name)).inserted {
        item.name = base + " " + String(number)
        number += 1
      }
      merged.append(item)
    }
    return merged
  }
}
