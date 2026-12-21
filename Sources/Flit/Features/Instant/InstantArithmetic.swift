import Foundation

// Decimal arithmetic only. No identifiers, calls, assignment or runtime evaluation.
struct InstantArithmetic {
  enum Failure: Error, Equatable {
    case invalid, tooLong, tooDeep, arithmetic
  }

  private let bytes: [UInt8]
  private var index = 0
  private var operations = 0
  private var byte: UInt8 { index < bytes.count ? bytes[index] : 0 }

  static func normalize(_ input: String) -> String {
    guard !input.utf8.allSatisfy({ $0 < 128 }) else { return input }
    return input.replacingOccurrences(of: "×", with: "*")
      .replacingOccurrences(of: "÷", with: "/")
      .replacingOccurrences(of: "−", with: "-")
      .replacingOccurrences(of: "％", with: "%")
  }

  static func evaluate(_ input: String, forced: Bool = false) throws -> String {
    guard input.utf8.prefix(4097).count <= 4096 else { throw Failure.tooLong }
    try Task.checkCancellation()
    let text = normalize(input)
    // A failed date conversion must not turn a date or phone number into arithmetic.
    if !forced, text.wholeMatch(of: /[0-9]{4}[-\/]+[0-9]+(?:[-\/]+[0-9]+)+/) != nil
      || text.wholeMatch(of: /[0-9]{3,4}-[0-9]{3,4}-[0-9]{4}/) != nil
    {
      throw Failure.invalid
    }
    var parser = Self(bytes: Array(text.utf8))
    let result = try parser.expression(0, 0)
    guard parser.index == parser.bytes.count, parser.operations > 0 else { throw Failure.invalid }
    return NSDecimalNumber(decimal: result).stringValue
  }

  private mutating func skip() {
    while byte == 32 || byte == 9 { index += 1 }
  }

  private mutating func expression(_ minimum: Int, _ depth: Int) throws -> Decimal {
    guard depth <= 32 else { throw Failure.tooDeep }
    try Task.checkCancellation()
    skip()
    let negative = byte == 45
    if negative || byte == 43 { index += 1; skip() }
    var lhs: Decimal
    if byte == 40 {
      index += 1
      lhs = try expression(0, depth + 1)
      guard byte == 41 else { throw Failure.invalid }
      index += 1
    } else {
      let start = index
      while (48...57).contains(byte) { index += 1 }
      if byte == 46 {
        index += 1
        guard (48...57).contains(byte) else { throw Failure.invalid }
        while (48...57).contains(byte) { index += 1 }
      }
      guard index > start, index - start <= 38,
        let number = Decimal(string: String(decoding: bytes[start..<index], as: UTF8.self),
          locale: Locale(identifier: "en_US_POSIX")) else { throw Failure.invalid }
      lhs = number
    }
    if negative { lhs = -lhs }
    skip()
    if byte == 37 {
      var scaled = Decimal()
      guard NSDecimalMultiplyByPowerOf10(&scaled, &lhs, -2, .plain) == .noError,
        !scaled.isNaN else { throw Failure.arithmetic }
      lhs = scaled
      operations += 1
      index += 1
    }
    while true {
      skip()
      let op = byte
      let priority = op == 43 || op == 45 ? 1 : (op == 42 || op == 47 ? 2 : -1)
      guard priority >= minimum else { return lhs }
      operations += 1
      index += 1
      var rhs = try expression(priority + 1, depth + 1)
      var result = Decimal()
      let error: Decimal.CalculationError
      switch op {
      case 43: error = NSDecimalAdd(&result, &lhs, &rhs, .plain)
      case 45: error = NSDecimalSubtract(&result, &lhs, &rhs, .plain)
      case 42: error = NSDecimalMultiply(&result, &lhs, &rhs, .plain)
      default:
        guard rhs != 0 else { throw Failure.arithmetic }
        error = NSDecimalDivide(&result, &lhs, &rhs, .plain)
      }
      guard error == .noError || (op == 47 && error == .lossOfPrecision), !result.isNaN
      else { throw Failure.arithmetic }
      lhs = result
    }
  }
}
