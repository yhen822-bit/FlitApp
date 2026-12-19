import Foundation

// Validate the grammar and copy original tokens, including duplicate keys and number lexemes.
struct SelectionToolsJSON {
  private typealias Failure = SelectionTools.Failure
  private let source: [UInt8]
  private let pretty: Bool
  private var index = 0
  private var output: [UInt8] = []

  static func format(_ input: String, pretty: Bool) throws -> String {
    var parser = Self(source: Array(input.utf8), pretty: pretty)
    try parser.value(0)
    parser.skip()
    guard parser.index == parser.source.count else { throw Failure.invalid }
    return String(decoding: parser.output, as: UTF8.self)
  }

  private var byte: UInt8 { index < source.count ? source[index] : 0 }

  private mutating func skip() {
    while byte == 32 || byte == 9 || byte == 10 || byte == 13 { index += 1 }
  }

  private mutating func take(_ expected: UInt8) -> Bool {
    guard byte == expected else { return false }
    index += 1
    return true
  }

  private mutating func newline(_ depth: Int) throws {
    guard pretty else { return }
    guard output.count < 1_048_576 else { throw Failure.tooLong }
    output.append(10)
    output.append(contentsOf: repeatElement(32, count: depth * 2))
  }

  private mutating func string() throws {
    let start = index
    guard take(34) else { throw Failure.invalid }
    var escaped = false
    while !take(34) {
      guard byte >= 32 else { throw Failure.invalid }
      if take(92) {
        escaped = true
        guard byte >= 32 else { throw Failure.invalid }
      }
      index += 1
    }
    let token = source[start..<index]
    if escaped, (try? JSONDecoder().decode(String.self, from: Data(token))) == nil {
      throw Failure.invalid
    }
    output += token
  }

  private mutating func digits() throws {
    guard (48...57).contains(byte) else { throw Failure.invalid }
    while (48...57).contains(byte) { index += 1 }
  }

  private mutating func value(_ depth: Int) throws {
    try Task.checkCancellation()
    skip()
    if byte == 34 { return try string() }
    if byte == 123 || byte == 91 {
      guard depth < 64 else { throw Failure.tooDeep }
      let object = byte == 123
      let end: UInt8 = object ? 125 : 93
      output.append(byte)
      index += 1
      skip()
      if !take(end) {
        while true {
          try newline(depth + 1)
          if object {
            skip()
            try string()
            skip()
            guard take(58) else { throw Failure.invalid }
            output.append(58)
            if pretty { output.append(32) }
          }
          try value(depth + 1)
          skip()
          if take(end) { break }
          guard take(44) else { throw Failure.invalid }
          output.append(44)
        }
        try newline(depth)
      }
      output.append(end)
      return
    }
    let start = index
    if byte == 116 || byte == 102 || byte == 110 {
      let literal = byte == 116 ? "true" : (byte == 102 ? "false" : "null")
      guard source[index...].starts(with: literal.utf8) else { throw Failure.invalid }
      index += literal.utf8.count
    } else {
      _ = take(45)
      if !take(48) { try digits() }
      if take(46) { try digits() }
      if take(69) || take(101) {
        _ = take(43) || take(45)
        try digits()
      }
    }
    output += source[start..<index]
  }
}
