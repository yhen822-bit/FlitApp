import Foundation

extension Strings {
  static let instantResult = "即时结果"
  static let calculation = "计算"
  static let discounted = "折后价"
  static let annualInterest = "一年利息"
  static let copyAnswer = "复制结果"
}

enum InstantMath {
  static func evaluate(_ input: String, now: Date, timeZone: TimeZone)
    -> [(label: String, value: String)]
  {
    guard input.utf8.count <= 256, !Task.isCancelled else { return [] }
    var text = input.trimmingCharacters(in: .whitespaces)
    let forced = text.first == "="
    if forced {
      text.removeFirst()
      text = text.trimmingCharacters(in: .whitespaces)
    }
    guard let first = text.first, first.isNumber || "+-−(.本".contains(first) else { return [] }
    text = text.replacingOccurrences(of: "×", with: "*")
      .replacingOccurrences(of: "÷", with: "/")
      .replacingOccurrences(of: "−", with: "-")
      .replacingOccurrences(of: "％", with: "%")

    let expression: String
    let label: String
    if text.hasSuffix("折"), let match = text.wholeMatch(of: /([0-9]+(?:\.[0-9]+)?)(?:[ \t]*打[ \t]*|[ \t]+)([0-9](?:\.[0-9]+)?|10)[ \t]*折/) {
      expression = "\(match.1)*\(match.2)/10"
      label = Strings.discounted
    } else if text.contains("年利率"), let match = text.wholeMatch(of: /(?:本金[ \t]*)?([0-9]+(?:\.[0-9]+)?)[ \t]*年利率[ \t]*([0-9]+(?:\.[0-9]+)?)[ \t]*%(?:[ \t]*(?:一年|1年)?利息)?/) {
      expression = "\(match.1)*\(match.2)%"
      label = Strings.annualInterest
    } else {
      // Leave dates and phone numbers to other providers.
      if !forced, text.wholeMatch(of: /[0-9]{4}[-\/][0-9]{1,2}[-\/][0-9]{1,2}/) != nil
        || text.wholeMatch(of: /[0-9]{3,4}-[0-9]{3,4}-[0-9]{4}/) != nil
      {
        return []
      }
      expression = text
      label = Strings.calculation
    }
    guard let value = try? SelectionToolsMath.evaluate(expression, percentages: true) else { return [] }
    return [(label, value)]
  }
}
