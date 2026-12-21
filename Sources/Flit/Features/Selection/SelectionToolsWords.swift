import Foundation

/// The system's English word list (`/usr/share/dict/words`), loaded once and kept
/// as one sorted blob. It answers whether a token is an ordinary English word.
struct SelectionWordList: Sendable {
  static let system = "/usr/share/dict/words"
  static let english = SelectionWordList(path: system)

  /// Lowercase headwords in byte order, without separators.
  private let text: [UInt8]
  /// Where each word starts in `text`, followed by `text.count`.
  private let starts: [UInt32]

  init() {
    text = []
    starts = [0]
  }

  init(path: String) {
    (text, starts) = Self.load(path)
  }

  private static func load(_ path: String) -> ([UInt8], [UInt32]) {
    guard let data = FileManager.default.contents(atPath: path) else { return ([], [0]) }
    var text: [UInt8] = []
    var starts: [UInt32] = [0]
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      let bytes = raw.bindMemory(to: UInt8.self)
      text.reserveCapacity(bytes.count)
      var index = 0
      while index < bytes.count {
        let start = index
        while index < bytes.count, bytes[index] != 10 { index += 1 }
        // The list is alphabetical ignoring case, so its lowercase entries are in
        // byte order. Only those are common words; capitalized entries are names
        // and words that never appear in a sentence uncapitalized.
        if start < index, bytes[start..<index].allSatisfy({ (97...122).contains($0) }) {
          text.append(contentsOf: bytes[start..<index])
          starts.append(UInt32(text.count))
        }
        index += 1
      }
    }
    return (text, starts)
  }

  /// `word` is lowercase ASCII letters.
  func contains(_ word: String) -> Bool {
    let needle = Array(word.utf8)
    guard !needle.isEmpty, needle.allSatisfy({ (97...122).contains($0) }) else { return false }
    let count = starts.count - 1
    var low = 0
    var high = count
    while low < high {
      let mid = (low + high) / 2
      if text[Int(starts[mid])..<Int(starts[mid + 1])].lexicographicallyPrecedes(needle) {
        low = mid + 1
      } else {
        high = mid
      }
    }
    // The system list keeps a few neighbors in the wrong order, such as "pliers".
    for index in max(0, low - 2)..<min(count, low + 3) where matches(needle, at: index) {
      return true
    }
    return false
  }

  private func matches(_ needle: [UInt8], at index: Int) -> Bool {
    text[Int(starts[index])..<Int(starts[index + 1])] == needle[...]
  }
}
