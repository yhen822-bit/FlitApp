import Foundation

// Line cleanups for text copied with hard wraps or stray spacing.
enum SelectionToolsText {
  private static let listMarker = #"^(?:[-*+•·–—]|\d{1,3}[.)]|[a-zA-Z][.)]|[（(]\d{1,3}[)）])\s+"#

  /// Joins the lines inside each prose paragraph, removing only the whitespace
  /// around each break. Blank lines and list items keep their own lines, and a
  /// paragraph keeps its indentation. An indented continuation line marks
  /// preformatted text such as code, which keeps its structure. CJK text joins
  /// directly, other scripts join with a space.
  static func mergeLines(_ input: String) -> String {
    struct Block {
      var lines: [Substring]
      var prose: Bool
      var single: Bool
      var gap: Bool
    }
    var blocks: [Block] = []
    var gap = false
    // "\r\n" is one grapheme, so line endings are normalized before splitting.
    for raw in lines(input) {
      let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty {
        gap = !blocks.isEmpty
        continue
      }
      let marker = line.range(of: listMarker, options: .regularExpression) != nil
      if blocks.isEmpty || gap || marker || blocks[blocks.count - 1].single {
        blocks.append(Block(lines: [raw], prose: !marker, single: marker, gap: gap))
      } else {
        var block = blocks[blocks.count - 1]
        if raw.first == " " || raw.first == "\t" { block.prose = false }
        block.lines.append(raw)
        blocks[blocks.count - 1] = block
      }
      gap = false
    }
    guard blocks.contains(where: { $0.prose && $0.lines.count > 1 }) else { return trimTrailing(input) }
    var output = ""
    for (index, block) in blocks.enumerated() {
      if index > 0 { output += block.gap ? "\n\n" : "\n" }
      // Only the whitespace around a break goes; each block keeps its own indentation.
      let head = trimmed(block.lines[0], leading: false)
      if block.prose, block.lines.count > 1 {
        output += block.lines.dropFirst().map { trimmed($0) }.reduce(into: head) { text, line in
          if let last = text.last, let first = line.first, !wide(last), !wide(first) { text += " " }
          text += line
        }
      } else {
        // Preformatted and single-line blocks keep their indentation.
        output += block.lines.map { trimmed($0, leading: false) }.joined(separator: "\n")
      }
    }
    return output
  }

  private static func lines(_ input: String) -> [Substring] {
    input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)
  }

  private static func trimmed(_ line: Substring, leading: Bool = true) -> String {
    let kept = leading ? String(line).trimmingCharacters(in: .whitespacesAndNewlines) : String(line)
    return kept.replacingOccurrences(of: #"[ \t\r]+$"#, with: "", options: .regularExpression)
  }

  private static func wide(_ character: Character) -> Bool {
    !character.isWhitespace && (character.unicodeScalars.first.map { $0.value > 0x2E7F } ?? false)
  }

  /// Collapses spacing without removing line breaks or indentation: runs of
  /// spaces or tabs after a character become one space, line ends are trimmed
  /// and runs of blank lines become a single blank line.
  static func cleanWhitespace(_ input: String) -> String {
    var output: [String] = []
    var blank = false
    for raw in lines(input) {
      let line = raw.replacingOccurrences(of: #"(?<=\S)[ \t]{2,}"#, with: " ", options: .regularExpression)
        .replacingOccurrences(of: #"[ \t]+(\r?)$"#, with: "$1", options: .regularExpression)
      if line.trimmingCharacters(in: .whitespaces).isEmpty {
        if !output.isEmpty, !blank {
          output.append("")
          blank = true
        }
      } else {
        blank = false
        output.append(line)
      }
    }
    while let last = output.last, last.isEmpty { output.removeLast() }
    let joined = output.joined(separator: "\n")
    return joined.isEmpty ? "" : joined + (input.hasSuffix("\n") ? "\n" : "")
  }

  private static func trimTrailing(_ input: String) -> String {
    lines(input).map { trimmed($0, leading: false) }.joined(separator: "\n")
  }
}
