import Foundation

struct WindowWidths: Sendable, Equatable {
  static let sideKey = "windowSideWidths"
  static let centerKey = "windowCenterWidths"
  static let side = WindowWidths(["50", "33⅓", "66⅔"])!
  static let center = WindowWidths(["60", "50", "80"])!

  let fields: [String]
  var stored: String { fields.joined(separator: ",") }
  var sequence: String { fields.map { $0 + "%" }.joined(separator: " → ") }

  init?(_ fields: [String]) {
    guard fields.count == 3 else { return nil }
    var normalized: [String] = []
    for field in fields {
      let text = field.trimmingCharacters(in: .whitespaces)
      if text == "33⅓" || text == "66⅔" {
        normalized.append(text)
      } else {
        guard let value = Int(text), (1...100).contains(value) else { return nil }
        normalized.append(String(value))
      }
    }
    self.fields = normalized
  }

  init(stored: String?, fallback: Self) {
    self = stored.flatMap { Self($0.components(separatedBy: ",")) } ?? fallback
  }

  func width(_ available: CGFloat, step: Int, command: WindowCommand) -> CGFloat {
    let value: CGFloat
    switch fields[step % 3] {
    case "33⅓": value = available / 3
    case "66⅔": value = available * 2 / 3
    case let text: value = available * CGFloat(Int(text)!) / 100
    }
    switch command {
    case .left: return floor(value)
    case .right: return ceil(value)
    default: return round(value)
    }
  }
}
