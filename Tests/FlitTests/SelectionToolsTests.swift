import CoreImage
import Foundation
import Testing

@testable import Flit

struct SelectionToolsTests {
  typealias Tools = SelectionTools

  @Test func kindsAndRecommendations() async throws {
    let examples: [(String, Tools.Kind, Tools.Action)] = [
      ("你好", .text, .removeSpaces), ("Hello world", .english, .uppercase),
      ("https://example.invalid/abc", .url, .openURL), ("192.0.2.1", .ip, .lookupIP),
      ("2001:db8::1", .ip, .lookupIP), ("~/example file", .path, .revealPath),
      ("/tmp/example", .path, .revealPath), ("[1,2]", .json, .prettyJSON),
      ("1700000000", .seconds, .localDate), ("1700000000123", .milliseconds, .localDate),
      ("2024-02-29", .date, .milliseconds), ("#fa0", .color, .rgb),
      ("RGB(12, 0, 1)", .color, .hex), ("SGVsbG8=", .base64, .base64Decode),
      ("2+3", .expression, .calculate),
    ]
    for (input, kind, action) in examples {
      let analysis = try await Tools.analyze(input)
      #expect(analysis.kind == kind)
      #expect(analysis.recommendations.first == action)
      _ = try await Tools.perform(action, on: input)
    }
    let actions = Tools.Action.allCases
    #expect(Set(actions.map(\.id)).count == actions.count)
    #expect(actions.allSatisfy { !$0.title.isEmpty })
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
    let large = try await ContinuousClock().measure { _ = try await Tools.analyze(fixture) }
    print("SelectionTools debug benchmark, 100 short analyses \(duration), 64 KiB \(large)")
  }
}
