import CoreImage
import Foundation
import Testing

@testable import Flit

struct SelectionToolsTests {
  typealias Tools = SelectionTools

  @Test func kindsAndRecommendations() async throws {
    let examples: [(String, Tools.Kind, Tools.Action?)] = [
      ("你好", .text, nil), ("Hello world", .english, nil),
      ("https://example.invalid/abc", .url, .openURL), ("www.example.invalid/a b", .english, nil),
      ("www.example.invalid/abc", .url, .openURL), ("192.0.2.1", .ip, .lookupIP),
      ("2001:db8::1", .ip, .lookupIP), ("~/example file", .path, .revealPath),
      ("/tmp/example", .path, .revealPath), ("[1,2]", .json, nil),
      ("1700000000", .seconds, .milliseconds), ("1700000000123", .milliseconds, .seconds),
      ("2024-02-29", .date, .seconds), ("#fa0", .color, nil), ("RGB(12, 0, 1)", .color, nil),
      ("SGVsbG8=", .base64, nil), ("2+3", .expression, nil), ("2 km", .units, .convertUnits),
      ("1920x1080", .units, .convertUnits), ("%E4%BD%A0%E5%A5%BD", .encoded, nil),
    ]
    for (input, kind, action) in examples {
      let analysis = try await Tools.analyze(input)
      #expect(analysis.kind == kind)
      #expect(analysis.recommendations.first == action)
      if let action { _ = try await Tools.perform(action, on: input) }
    }
    let actions = Tools.Action.allCases
    #expect(Set(actions.map(\.id)).count == actions.count)
    #expect(actions.allSatisfy { !$0.title.isEmpty })
  }

  @Test func mostUsefulValue() async throws {
    let values: [(String, String)] = [
      ("3+4", "7"), ("(2850-2600)/2600*100", "9.6153846153846153846153846153846153846"),
      ("0.1 + 0.2", "0.3"), ("199打8.5折", "折后价 169.15"), ("12000 年利率 3.25%", "一年利息 390"),
      ("2 km", "2000 m"), ("2 km in miles", "1.2427423844747 mi"), ("72°F", "22.222222222222 °C"),
      ("30°C", "86 °F"), ("100 Mbps", "12.5 MB/s"), ("0xff", "255"),
      ("{\"name\":\"Flit\",\"tags\":[1,2]}", "{\n  \"name\": \"Flit\",\n  \"tags\": [\n    1,\n    2\n  ]\n}"),
      ("{\n  \"name\": \"Flit\"\n}", "{\"name\":\"Flit\"}"), ("#FF8800", "rgb(255, 136, 0)"),
      ("rgb(12, 0, 1)", "#0C0001"), ("#fa0", "rgb(255, 170, 0)"),
      ("https://example.invalid/docs/search?q=flit#top", "example.invalid"),
      ("www.example.invalid/path", "www.example.invalid"), ("SGVsbG8=", "Hello"), ("QUJD", "ABC"),
      ("%E4%BD%A0%E5%A5%BD", "你好"), ("\\u4e2d\\u6587", "中文"),
    ]
    for (input, expected) in values {
      let analysis = try await Tools.analyze(input)
      #expect(analysis.inlineResult == expected, "for \(input.prefix(24))")
    }
    let color = try await Tools.analyze("#fa0")
    #expect(color.swatch?.hex == "#FFAA00")
    let compact = try await Tools.analyze("{\"name\":\"Flit\"}")
    #expect(compact.recommendations.isEmpty)
    let all = try await Tools.perform(.convertUnits, on: "2 km")
    guard case .text(let rows) = all else {
      Issue.record("Missing conversions")
      return
    }
    #expect(rows.contains("2000 m") && rows.contains("mi") && rows.contains("\n"))
    let escaped = try await Tools.analyze("https://example.com/a%20b?q=%E4%B8%AD")
    #expect(escaped.recommendations == [.urlDecode, .openURL])
    let address = try #require(URL(string: "https://www.example.invalid/path"))
    #expect(try await Tools.perform(.openURL, on: "www.example.invalid/path") == .openURL(address))
  }

  @Test func resultsNameTheActionThatProducesThem() async throws {
    // Each value is the conversion of one catalog action; hiding that action must hide the value.
    let cases: [(String, Tools.Action)] = [
      ("3+4", .calculate), ("199打8.5折", .calculate), ("12000 年利率 3.25%", .calculate),
      ("2 km", .convertUnits), ("128 GB", .convertUnits), ("1920x1080", .convertUnits), ("72°F", .convertUnits),
      ("#FF8800", .rgb), ("#fa0", .rgb), ("rgb(12, 0, 1)", .hex),
      ("{\"name\":\"Flit\"}", .prettyJSON), ("{\n  \"name\": \"Flit\"\n}", .compactJSON),
      ("1700000000", .localDate), ("1700000000123", .localDate), ("2023-11-15T06:13:20+08:00", .localDate),
      ("SGVsbG8=", .base64Decode), ("%E4%BD%A0%E5%A5%BD", .urlDecode), ("\\u4e2d\\u6587", .unicodeDecode),
    ]
    for (input, action) in cases {
      let analysis = try await Tools.analyze(input)
      #expect(analysis.inlineResult != nil && analysis.resultAction == action, "for \(input.prefix(24))")
      #expect(analysis.applicable.contains(action), "for \(input.prefix(24))")
    }
    // A weekday, the host of an address and plain text are not the output of an action.
    for input in ["2024-06-01", "https://example.invalid/a", "www.example.invalid/path", "今天的会议纪要请见附件三", "12345"] {
      let analysis = try await Tools.analyze(input)
      if input == "2024-06-01" || input.hasPrefix("http") || input.hasPrefix("www") {
        #expect(analysis.inlineResult != nil, "for \(input)")
      }
      #expect(analysis.resultAction == nil, "for \(input)")
    }
    let hidden = try await Tools.analyze("rgb(12, 0, 1)")
    #expect(hidden.swatch != nil && hidden.recommendations.isEmpty)
  }

  @Test func plainContentIsNotMisjudged() async throws {
    let plain = [
      "12345", "138 0013 8000", "400-800-1234", "+86 138 0013 8000", "2024122100123456", "2024122100",
      "ORD-2024-12345", "9999999999", "0000000001", "3.14", "1.2.3", "$19.99", "¥1,299", "15:30",
      "#123", "#12345", "#99", "example.com", "index.html", "https://user@host/", "Item", "User", "test", "OK",
      "{bad", "true false", "2 apples and 3 oranges", "5 cats", "1h 30min", "call me at 3",
      "今天的会议纪要请见附件三", "def f(x):\n    return x\n", "192.0.2.256",
    ]
    for input in plain {
      let analysis = try await Tools.analyze(input)
      #expect(analysis.inlineResult == nil, "value for \(input.prefix(24))")
      #expect(analysis.recommendations.isEmpty, "recommendations for \(input.prefix(24))")
      #expect([Tools.Kind.text, .english].contains(analysis.kind), "kind \(analysis.kind) for \(input.prefix(24))")
    }
    // Short or code-like fragments make language recognition guess.
    for input in ["OK", "test", "1h 30min", "5 cats", "%E4%BD%A0%E5%A5%BD", "def f(x):\n    return x\n"] {
      #expect(try await Tools.analyze(input).language == nil, "language for \(input.prefix(24))")
    }
    let chinese = try await Tools.analyze("今天的会议纪要请见附件三，请查收。")
    #expect(chinese.language == "zh-Hans")
    let english = try await Tools.analyze("The quick brown fox jumps over the lazy dog")
    #expect(english.language == "en")
    let japanese = try await Tools.analyze("こんにちは、お元気ですか")
    #expect(japanese.language == "ja")
  }

  @Test func singleEnglishWordsLeadWithTheirOwnLanguage() async throws {
    // One word from the system's word list is English by definition. Asked about
    // a single word, the recognizer calls "cache" French and "thread" Indonesian.
    for word in ["performance", "Performance", "translation", "cache", "queue", "thread", "socket", "hello"] {
      let analysis = try await Tools.analyze(word)
      #expect(analysis.language == "en", "language for \(word)")
      #expect(analysis.inlineResult == nil && analysis.recommendations.isEmpty, "result for \(word)")
    }
    // No guess: short, misspelled, foreign, abbreviated or identifier-like tokens,
    // names and anything with digits or punctuation stay without a language.
    for word in [
      "test", "Item", "User", "OK", "perfomance", "verwandtschaft", "beaucoup", "consiglio",
      "PERFORMANCE", "helloWorld", "useState", "ffaa00", "cafebabe", "don't", "well-known",
      "Monday", "Casey", "café", "你好", "performance.now", "0xABCDEF",
    ] {
      let analysis = try await Tools.analyze(word)
      #expect(analysis.language == nil, "language for \(word)")
    }
  }

  @Test func wordListReadsOnlyLowercaseHeadwords() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appending(path: "words").path
    #expect(!SelectionWordList(path: path + ".missing").contains("apple"))
    // Neighbors may be listed out of order, as the system list has "plies" before "pliers".
    try Data("Apple\nCasey\napple\n\nbanana\nplier\nplies\npliers\napple-1\n".utf8).write(
      to: URL(fileURLWithPath: path))
    let list = SelectionWordList(path: path)
    #expect(list.contains("apple") && list.contains("banana") && list.contains("pliers"))
    for word in ["Apple", "Casey", "", "apple-1", "apples", "appl", "pear"] {
      #expect(!list.contains(word), "\(word)")
    }
    // The system list decides for real words; names are only capitalized entries.
    for word in ["performance", "cache", "translation", "asynchronous", "pliers"] {
      #expect(SelectionWordList.english.contains(word), "\(word)")
    }
    for word in ["monday", "casey", "perfomance", "helloworld"] {
      #expect(!SelectionWordList.english.contains(word), "\(word)")
    }
  }

  @Test func bareNumbersAreTimestampsOnlyInsideAWindow() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(Tools.recent("1700000000", now: now) != nil)
    #expect(Tools.recent("1700000000123", now: now) != nil)
    #expect(Tools.recent("2024-06-01", now: now) != nil)
    #expect(Tools.recent("0", now: now) == nil)
    #expect(Tools.recent("2024122100", now: now) == nil)
    #expect(Tools.recent("2024122100123456", now: now) == nil)
    #expect(Tools.recent("9999999999", now: now) == nil)
    #expect(Tools.recent("0000000001", now: now) == nil)
    // The explicit conversion still handles any ten or thirteen digit value.
    #expect(Tools.timestamp("2024122100") != nil)
  }

  @Test func unchangedAndInvalidConversionsStayOutOfTheBar() async throws {
    let upper = try await Tools.analyze("HELLO")
    #expect(!upper.applicable.contains(.uppercase) && upper.applicable.contains(.lowercase))
    let camel = try await Tools.analyze("helloWorld")
    #expect(!camel.applicable.contains(.camel) && camel.applicable.contains(.snake))
    #expect(!camel.applicable.contains(.calculate) && !camel.applicable.contains(.hex))
    #expect(!camel.applicable.contains(.localDate) && !camel.applicable.contains(.prettyJSON))
    let compact = try await Tools.analyze("{\"a\":1}")
    #expect(compact.applicable.contains(.prettyJSON) && !compact.applicable.contains(.compactJSON))
    let pretty = try await Tools.analyze("{\n  \"a\": 1\n}")
    #expect(pretty.applicable.contains(.compactJSON) && !pretty.applicable.contains(.prettyJSON))
    let hex = try await Tools.analyze("#FF8800")
    #expect(!hex.applicable.contains(.hex) && hex.applicable.contains(.rgb))
    let rgb = try await Tools.analyze("rgb(12, 0, 1)")
    #expect(rgb.applicable.contains(.hex) && !rgb.applicable.contains(.rgb))
    let spaced = try await Tools.analyze("already  clean\n\n\n\nlines")
    #expect(spaced.applicable.contains(.cleanWhitespace) && spaced.applicable.contains(.removeBlankLines))
    let tidy = try await Tools.analyze("already clean")
    #expect(!tidy.applicable.contains(.cleanWhitespace) && !tidy.applicable.contains(.mergeLines))
    let code = try await Tools.analyze("def f(x):\n    return x\n")
    #expect(!code.applicable.contains(.mergeLines) && !code.applicable.contains(.cleanWhitespace))
  }

  @Test func lineCleanups() async throws {
    let wrapped = "划词工具栏在选中文字后显示，\n首排固定复制原文与更多操作，\n中间只保留与内容相关的动作。\n\n   不强行填满，   也不重复。\n无可靠推荐时只保留通用项。"
    #expect(try await Tools.perform(.mergeLines, on: wrapped) == .text(
      "划词工具栏在选中文字后显示，首排固定复制原文与更多操作，中间只保留与内容相关的动作。\n\n   不强行填满，   也不重复。无可靠推荐时只保留通用项。"))
    #expect(try await Tools.perform(.cleanWhitespace, on: wrapped) == .text(
      "划词工具栏在选中文字后显示，\n首排固定复制原文与更多操作，\n中间只保留与内容相关的动作。\n\n   不强行填满， 也不重复。\n无可靠推荐时只保留通用项。"))
    #expect(try await Tools.perform(.mergeLines, on: "First line\nsecond line\n\nthird\r\nfourth") == .text(
      "First line second line\n\nthird fourth"))
    let list = "- 第一项\n- 第二项\n\n第二段 first\nsecond line"
    #expect(try await Tools.perform(.mergeLines, on: list) == .text("- 第一项\n- 第二项\n\n第二段 first second line"))
    let code = "def f(x):\n    return x  \n"
    #expect(try await Tools.perform(.cleanWhitespace, on: code) == .text("def f(x):\n    return x\n"))
    let recommendations = try await Tools.analyze(wrapped).recommendations
    #expect(recommendations == [.mergeLines, .cleanWhitespace])
  }

  @Test func conversions() async throws {
    let examples: [(Tools.Action, String, String)] = [
      (.uppercase, "ab", "AB"), (.lowercase, "AB", "ab"), (.capitalize, "a b", "A B"),
      (.removeSpaces, " A　B\t\nC", "AB\nC"), (.removeBlankLines, "a\r\n \r\nb", "a\r\nb"),
      (.fullWidth, "Ab1", "Ａｂ１"), (.halfWidth, "Ａｂ１", "Ab1"),
      (.camel, "HTTPServer-id", "httpServerId"), (.snake, "helloWorld", "hello_world"),
      (.kebab, "Say_Hello", "say-hello"), (.hex, "rgb(255,0,8)", "#FF0008"),
      (.rgb, "#abc", "rgb(170, 187, 204)"), (.urlEncode, "a +/", "a%20%2B%2F"),
      (.utc, "1700000000123", "2023-11-14T22:13:20.123Z"),
      (.milliseconds, "2023-11-15T06:13:20.123+08:00", "1700000000123"),
      (.seconds, "1969-12-31 23:59:59.999Z", "-0.001"),
      (.seconds, "1970-01-01T00:00:00Z", "0"), (.calculate, "-(2+3) * 4 / 2 + 1", "-9"),
      (.calculate, "0.1 + 0.2", "0.3"), (.calculate, "8/4/2", "1"),
      (.mergeLines, "第一行\n第二行", "第一行第二行"), (.cleanWhitespace, "a   b  \n\n\n\nc", "a b\n\nc"),
    ]
    for (action, input, expected) in examples {
      #expect(try await Tools.perform(action, on: input) == .text(expected))
    }
    let result = try await Tools.analyze("#fa0")
    #expect(result.swatch?.hex == "#FFAA00")
    #expect(result.inlineResult == "rgb(255, 170, 0)")
  }

  @Test func encodingRoundTrips() async throws {
    let input = " 界😀\\uCAFE%+\n"
    for (encode, decode) in [(Tools.Action.unicodeEncode, Tools.Action.unicodeDecode),
      (.urlEncode, .urlDecode), (.base64Encode, .base64Decode)]
    {
      guard case .text(let text) = try await Tools.perform(encode, on: input) else {
        Issue.record("Missing encoded text")
        return
      }
      #expect(try await Tools.perform(decode, on: text) == .text(input))
    }
    guard case .qrPNG(let data) = try await Tools.perform(.qr, on: input) else {
      Issue.record("Missing QR data")
      return
    }
    #expect(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let image = try #require(CIImage(data: data))
    let reader = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil))
    let code = try #require(reader.features(in: image).first as? CIQRCodeFeature)
    #expect(code.messageString == input)
  }

  @Test func jsonPreservesTokens() async throws {
    let input = #"{"z":900719925474099312345,"z":[true,false,null,-0.123400e+600," 😃 \" \u4e00 "]}"#
    guard case .text(let pretty) = try await Tools.perform(.prettyJSON, on: input) else {
      Issue.record("Missing JSON")
      return
    }
    #expect(pretty.hasPrefix("{\n  \"z\": "))
    #expect(try await Tools.perform(.compactJSON, on: pretty) == .text(input))
  }

  @Test func rejectsMalformedAndExcessiveInputs() async {
    let invalid: [(Tools.Action, String)] = [
      (.prettyJSON, "[1,]"), (.compactJSON, "[01]"), (.compactJSON, #"{"a":"\uD800"}"#),
      (.compactJSON, "true false"), (.compactJSON, #"["\q"]"#), (.compactJSON, "1e"),
      (.prettyJSON, String(repeating: "[", count: 65) + String(repeating: "]", count: 65)),
      (.unicodeDecode, "\\uD800"), (.unicodeDecode, "\\u12"), (.base64Decode, "/w=="),
      (.base64Decode, "Zh=="), (.urlDecode, "%FF"), (.urlDecode, "%2"),
      (.calculate, "1/0"), (.calculate, "1+2;foo()"), (.calculate, "2 2+1"),
      (.calculate, String(repeating: "(", count: 34) + "1+1" + String(repeating: ")", count: 34)),
      (.utc, "2023-02-29"), (.utc, "2024-02-29T24:00:00Z"), (.hex, "rgb(256,0,0)"),
      (.lookupIP, "192.0.2.1\0junk"), (.lookupIP, "300.1.2.3"), (.openURL, "file:///tmp"),
      (.openURL, "javascript:foo()"), (.revealPath, "/a\nb"), (.qr, String(repeating: "a", count: 2001)),
      (.uppercase, String(repeating: "🟢", count: 16385)),
      (.mergeLines, "single line"), (.cleanWhitespace, "already clean"), (.convertUnits, "hello"),
    ]
    for (action, input) in invalid {
      do {
        _ = try await Tools.perform(action, on: input)
        Issue.record("Unexpected success for \(action) with fixture \(input.prefix(24))")
      } catch {}
    }
  }

  @Test func cancellationAndTiming() async throws {
    let fixture = String(repeating: "a", count: Tools.maxBytes)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await Tools.analyze(fixture)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let duration = try await ContinuousClock().measure {
      for _ in 0..<100 { _ = try await Tools.analyze("hello world") }
    }
    let paragraph = String(repeating: "划词工具栏在选中文字后显示，首排固定复制原文与更多操作。\n", count: 60)
    let large = try await ContinuousClock().measure { _ = try await Tools.analyze(fixture) }
    let text = try await ContinuousClock().measure { _ = try await Tools.analyze(paragraph) }
    print("SelectionTools debug benchmark, 100 short analyses \(duration), 64 KiB \(large), 4 KiB paragraph \(text)")
  }
}
