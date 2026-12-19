import Foundation
import Testing

@testable import Flit

// Reference the full sort and the original coverage checks independently of top-K pruning.
private struct FullRanking {
  let library: [(ResultRow, [BookmarkIndex.Word])]

  init(_ rows: [ResultRow]) {
    library = rows.map { ($0, $0.terms.map(BookmarkIndex.Word.init)) }
  }

  func matches(_ raw: String) -> [(ResultRow, Double)] {
    guard let query = BookmarkIndex.Query(raw) else { return [] }
    var scored: [(ResultRow, Double)] = []
    for (row, words) in library {
      let scores = words.compactMap { word -> Double? in
        return word.coverage.covers(query.coverage) ? word.score(query) : nil
      }
      if let best = scores.max() { scored.append((row, best - 5)) }
    }
    scored.sort {
      if $0.1 != $1.1 { return $0.1 > $1.1 }
      let order = $0.0.title.localizedStandardCompare($1.0.title)
      return order == .orderedSame ? $0.0.id < $1.0.id : order == .orderedAscending
    }
    return Array(scored.prefix(50))
  }
}

@Test(arguments: (0..<16).map { UInt64($0) + 0xC0FFEE }, [false, true])
func bookmarkTopKMatchesFullSort(initial: UInt64, composed: Bool) {
  var seed = initial
  func random(_ n: Int) -> Int {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int(seed >> 32) % n
  }
  let tokens = [
    "a", "A", "ab", "alpha", "01", "10", "-", ".", " ", "微信", "開放", "é",
    "e\u{301}", "İ", "Σ", "ß", "👩🏽‍💻", "🇨🇳", "가", "가", "　",
  ]
  func text() -> String {
    let value = (0...random(6)).map { _ in tokens[random(tokens.count)] }.joined()
    return composed ? value.precomposedStringWithCanonicalMapping : value
  }
  for size in [0, 1, 49, 50, 51, 103, 257] {
    var input: [BookmarkIndex.Entry] = []
    for i in 0..<size {
      let url = "https://site\(i % 7).example.invalid/\(i)"
      input.append(
        BookmarkFixture.entry(i % 3 == 0 ? "Alpha 2" : text(), url, profiles: ["Profile 10"]))
      if i % 4 == 0 {
        input.append(
          BookmarkFixture.entry(
            "微信 alias \(i)", url, profiles: ["Profile 2", "Default", "Profile 10"]))
      }
    }
    let index = BookmarkIndex(input)
    let rows = index.rows
    #expect(index.total == input.count && rows.count == size)
    for row in rows {
      let originals = input.filter { "bookmark:" + $0.bookmark.id == row.id }
      #expect(row.title == originals.first?.bookmark.title)
      #expect(row.terms == Set(originals.flatMap(\.terms)).sorted())
      let profiles = originals.count > 1 ? ["Default", "Profile 2", "Profile 10"] : ["Profile 10"]
      #expect(index.entry(forRow: row.id)?.profiles == profiles)
    }
    let queries =
      tokens + [
        "", "   ", "site", "https", "Alpha 2", "WX", "weixin", "alias", "👩🏽", "aa", "a2",
        "example.invalid", "  ALPHA ", String(repeating: "a", count: 100),
      ] + (0..<25).map { _ in text() }
    let reference = FullRanking(rows)
    for query in queries {
      let expected = reference.matches(query)
      let actual = index.matches(query)
      #expect(actual.map(\.0.id) == expected.map(\.0.id), "size \(size), query \(query)")
      #expect(actual.map(\.1) == expected.map(\.1))
    }
  }
}

@Test func bookmarkTopKLateWinnersAndCancellation() async {
  var input = (0..<120).map { BookmarkFixture.entry("A z", "https://example.invalid/\($0)") }
  for i in 0..<55 {
    input.append(BookmarkFixture.entry("Z", "https://example.invalid/z\(i)"))
  }
  let index = BookmarkIndex(input)
  let winners = index.matches("z")
  #expect(winners.count == 50 && winners.allSatisfy { $0.1 == 95 })
  #expect(winners.map(\.0.id) == FullRanking(index.rows).matches("z").map(\.0.id))
  let cancelled = await Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return index.matches("z")
  }.value
  #expect(cancelled.isEmpty)
}

@Test func cancelledBookmarkBuildDoesNotExposeRows() async {
  let entry = BookmarkFixture.entry("Example", "https://example.invalid/")
  let result = await Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return BookmarkIndex([entry])
  }.value
  #expect(result.isEmpty && result.matches("example").isEmpty)
  #expect(result.entry(forRow: BookmarkIndex.prefix + entry.bookmark.id) == nil)
}
