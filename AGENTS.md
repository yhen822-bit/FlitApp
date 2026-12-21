# Flit 开发约定

## 开始与恢复

产品行为和验收以 [SPEC.md](SPEC.md) 为准，执行顺序和验证记录见 [PROGRESS.md](PROGRESS.md)。launcher-prompt.md 仅保留为原始资料。用户明确要求优先。

收到开发任务时先核对现有代码、工具链和进度。用不超过 30 行说明模块、API、依赖和风险，然后从第一个未完成的里程碑继续，按顺序推进用户授权的范围。纯评审或文档任务只处理指定内容。遇到普通细节自行采用合理默认并记录假设。无法验证时记录原因，继续独立工作。

## 工程约束

- 应用名 Flit，Bundle ID `org.yhen.flit`，在打包脚本中集中配置。仓库文件、打包产物和示例不得硬编码个人用户名或本机绝对路径。
- 机器：Apple Silicon，macOS 26.7.4，Swift 6.3.3。只有 Command Line Tools，没有完整 Xcode，`xcodebuild` 不可用。
- 技术栈：Swift 6（strict concurrency）+ SwiftUI（界面）+ AppKit（面板、菜单栏、粘贴板、热键）。不用 Electron / Tauri / Flutter。
- 工程：Swift Package，一个可执行 target + 一个单测 target。`.app` 由 `scripts/build-app.sh` 生成（目录结构、Info.plist、拷贝可执行文件、`codesign` 签名），输出到 `build/`。Info.plist 里 `LSUIElement = YES`（不显示 Dock 图标）。
- 签名：正式构建只用 `scripts/signing.sh` 固定的发布证书、Bundle ID 和 designated requirement，不得回退到其他身份或 ad-hoc，也不接受环境变量或本地配置覆盖。没有私钥的本机开发用 `scripts/build-app.sh --local`（输出 `build/local`，不写回执，不进发布）。README 里说明：ad-hoc 签名重新构建后可能需要在「系统设置 → 隐私与安全性 → 辅助功能」重新勾选。
- 最低系统 macOS 14.0；更高版本才有的 API 用 `#available` 包裹并提供降级。
- 依赖：最多 3 个成熟的 SPM 小依赖（例如 SQLite 用 GRDB.swift、设置存储用 Defaults），其余用系统框架。每引入一个直接依赖在 README 写一句理由。
- 不启用 App Sandbox，不考虑上架 App Store。
- 代码、命名、注释用英文。用户可见文案集中管理，遵循 SPEC.md 的语言要求。
- 仅使用公开 API。热键统一通过 Carbon 注册和注销，录制控件复用同一个注册服务。
- 优先简单的原生实现。不得用占位页面、空方法、硬编码结果冒充功能。避免无关重构，保护用户改动和已有行为。
- 建议模块为 Core（Hotkey、FrontmostAppTracker、Permissions、Storage、FuzzyMatching）和 Features 下的 Launcher、Apps、Clipboard、Quicklinks、WindowManagement、Settings。按实际复用需求拆分。

## 并发与数据

- UI、面板协调及要求主线程的 AppKit 操作由 @MainActor 管理。Carbon 回调只转发事件。按 API 隔离要求读取粘贴板，传递可安全跨域的值快照。
- 文件扫描、哈希、数据库 I/O、图片处理、OCR 不得阻塞主线程。隔离可能阻塞的 AX 请求，设置超时并处理目标退出。丢弃过期搜索结果。
- 不得关闭并发检查或仅为消除诊断使用 @unchecked Sendable、nonisolated(unsafe)。必要例外须说明安全依据。
- 按 SPEC.md 处理敏感内容与迁移。测试使用临时目录、独立数据库和虚构数据，避免覆盖真实历史、偏好或剪贴板。

## 每个里程碑的交付

1. 同步编写测试，执行 `swift build`、`swift test`、`scripts/build-app.sh`。检查打包产物并启动 build/Flit.app 做冒烟测试，回归已完成的核心路径。不得通过删需求、弱化测试或关闭安全检查换取通过。
2. 更新 PROGRESS.md，逐项标记状态。记录改动、命令退出码与实际输出摘要、运行观察、未验证项和复现步骤、已知问题、假设与下一步。失败后保留原因及复测结果。向用户汇报本阶段结果。
3. 工具链、授权或硬件不足时，分开报告构建、单测、打包、运行及人工验收结果。没有证据的项目保留待验证状态。指定实现不可行时优先满足产品行为，记录调整原因，遵守公开 API 等硬约束。
4. 全部 P0 验收通过后才进入 P1。最终逐项列出完成、未完成、未验证内容。README 应覆盖安装、签名、授权、隐私限制、快捷键和手动验收步骤。
