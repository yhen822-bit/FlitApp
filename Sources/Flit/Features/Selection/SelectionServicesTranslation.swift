import SwiftUI
import Translation

enum SelectionServicesError: Error, Equatable, LocalizedError {
  case oldSystem, missingPack, unsupported, translation, empty, multipleItems, denied, invalidTarget, opening, ocr

  var errorDescription: String? {
    switch self {
    case .oldSystem: "本地翻译需要 macOS 15 或更高版本。"
    case .missingPack: "请先在系统设置中手动下载这两种语言的翻译包。"
    case .unsupported: "系统不支持这组翻译语言，请更换语言。"
    case .translation: "本地翻译失败，请检查已安装的语言包。"
    case .empty: "没有可用文本。"
    case .multipleItems: "请只复制一项文本后再读取。"
    case .denied: "此操作尚未获准。"
    case .invalidTarget: "目标不可用或已更改，请重新确认。"
    case .opening: "无法打开目标。"
    case .ocr: "未能识别图片中的文字。"
    }
  }
}

struct SelectionServicesTranslation: Identifiable, Sendable {
  let id = UUID()
  let text: String
  let source: Locale.Language
  let target: Locale.Language

  func availability() async -> SelectionServicesError? {
    guard #available(macOS 15, *) else { return .oldSystem }
    switch await LanguageAvailability().status(from: source, to: target) {
    case .installed: return nil
    case .supported: return .missingPack
    case .unsupported: return .unsupported
    @unknown default: return .unsupported
    }
  }

  func run(
    check: () async -> SelectionServicesError?,
    translate: (String) async throws -> String
  ) async throws -> String {
    try Task.checkCancellation()
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw SelectionServicesError.empty
    }
    let failure = await check()
    try Task.checkCancellation()
    if let failure { throw failure }
    let result: String
    do { result = try await translate(text) }
    catch is CancellationError { throw CancellationError() }
    catch {
      try Task.checkCancellation()
      throw SelectionServicesError.translation
    }
    try Task.checkCancellation()
    guard !result.isEmpty else { throw SelectionServicesError.translation }
    return result
  }
}

// Mount only for an explicit request. Remove the host when the toolbar closes.
struct SelectionServicesTranslationHost: View {
  let request: SelectionServicesTranslation
  let receive: @MainActor (UUID, Result<String, SelectionServicesError>) -> Void

  var body: some View {
    Group {
      if #available(macOS 15, *) {
        InstalledHost(request: request, receive: receive).id(request.id)
      } else {
        Color.clear.task(id: request.id) {
          if !Task.isCancelled { receive(request.id, .failure(.oldSystem)) }
        }
      }
    }.frame(width: 0, height: 0)
  }

  @available(macOS 15, *)
  private struct InstalledHost: View {
    let request: SelectionServicesTranslation
    let receive: @MainActor (UUID, Result<String, SelectionServicesError>) -> Void
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
      Color.clear.task {
        let failure = await request.availability()
        guard !Task.isCancelled else { return }
        if let failure { receive(request.id, .failure(failure)) }
        else { configuration = .init(source: request.source, target: request.target) }
      }.translationTask(configuration, action: Self.action(request, receive))
    }

    private nonisolated static func action(
      _ request: SelectionServicesTranslation,
      _ receive: @escaping @MainActor (UUID, Result<String, SelectionServicesError>) -> Void
    ) -> (TranslationSession) async -> Void {
      { session in
        do {
          let value = try await request.run(check: request.availability) {
            try await session.translate($0).targetText
          }
          if !Task.isCancelled { await receive(request.id, .success(value)) }
        } catch is CancellationError { return }
        catch {
          if !Task.isCancelled {
            await receive(request.id, .failure(error as? SelectionServicesError ?? .translation))
          }
        }
      }
    }
  }
}
