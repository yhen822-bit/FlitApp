import Foundation
import Testing

@testable import Flit

@Test func frequencyAndAliases() {
  let now = Date(timeIntervalSince1970: 1_700_000_000)
  var rank = Ranking()
  rank.record("A", query: " Al ", now: now.addingTimeInterval(-14 * 86400))
  #expect(rank.boost("A", query: "", now: now) == 0.5)
  #expect(rank.boost("A", query: "al", now: now) > rank.boost("A", query: "a", now: now))
  for _ in 0..<21 { rank.record("A", query: "x", now: now) }
  #expect(rank.history["A"]?.count == 20)
  #expect(rank.boost("A", query: "x", now: now) == 17)
  let aliasResult14 = rank.alias("al", for: "A")
  #expect(aliasResult14)
  let aliasResult15 = !rank.alias("al", for: "B")
  #expect(aliasResult15)
  let aliasResult16 = !rank.alias("Hi!", for: "B")
  #expect(aliasResult16)
  let aliasResult17 = rank.alias("", for: "A")
  #expect(aliasResult17)
  #expect(rank.aliases.isEmpty)
}

@Test func learningAndReset() {
  let now = Date(timeIntervalSince1970: 1_700_000_000)
  var rank = Ranking()
  let apps = ["Alpha", "Alpine"].map {
    IndexedApp(
      id: $0, name: $0, version: "1", url: URL(fileURLWithPath: "/" + $0), terms: [$0.lowercased()])
  }
  func best() -> String? {
    Fuzzy.search(rank.rows(apps), query: "al", ranking: rank, now: now).first?.title
  }
  #expect(best() == "Alpha")
  for _ in 0..<3 { rank.record("Alpine", query: "al", now: now) }
  #expect(best() == "Alpine")
  let aliasResult34 = rank.alias("al", for: "Alpha")
  #expect(aliasResult34)
  #expect(best() == "Alpha")
  rank.disabled.insert("Alpha")
  #expect(best() == "Alpine")
  rank = Ranking()
  #expect(best() == "Alpha")
}

@Test func groupTie() {
  let command = ResultRow(id: "c", title: "a", subtitle: "", symbol: "", group: Strings.commands)
  let app = ResultRow(id: "app:z", title: "a", subtitle: "", symbol: "", group: Strings.apps)
  #expect(Fuzzy.search([command, app], query: "a").first?.id == app.id)
}

@Test @MainActor func cachedRowsTrackCatalogChanges() {
  let catalog = AppCatalog()
  catalog.apps = (0..<12).map { i in
    IndexedApp(
      id: String(i), name: "Test " + String(i), version: "1",
      url: URL(fileURLWithPath: "/Applications/Test.app"), terms: ["test"])
  }
  #expect(catalog.candidates.count == 12)
  #expect(catalog.favorites.count == 8)
  catalog.ranking.record("11", query: "test")
  #expect(catalog.favorites.first?.id == "app:11")
  _ = catalog.ranking.alias("first", for: "11")
  #expect(catalog.favorites.first?.alias == "first")
  catalog.ranking.disabled.insert("11")
  #expect(!catalog.candidates.contains { $0.id == "app:11" })
  #expect(!catalog.favorites.contains { $0.id == "app:11" })
  catalog.apps = []
  #expect(catalog.favorites.isEmpty && catalog.candidates.isEmpty)
}

@Test @MainActor func sameNameAppsKeepTheirIdentities() throws {
  let catalog = AppCatalog()
  let twins = ["org.example.one", "org.example.two"].map {
    IndexedApp(id: $0, name: "Twin", version: "1",
      url: URL(fileURLWithPath: "/test/" + $0 + "/Twin.app"), terms: ["twin"])
  }
  catalog.apps = twins
  #expect(catalog.settingsName(twins[0]) == "Twin · org.example.one")
  #expect(catalog.settingsName(twins[1]) == "Twin · org.example.two")
  var rank = Ranking()
  let assigned = rank.alias("short", for: twins[0].id)
  try #require(assigned)
  let match = try #require(Fuzzy.search(rank.rows(twins), query: "short", ranking: rank).first)
  #expect(match.alias == "short" && match.subtitle == twins[0].id)
  catalog.apps = [twins[0]]
  #expect(catalog.settingsName(twins[0]) == "Twin")
}
