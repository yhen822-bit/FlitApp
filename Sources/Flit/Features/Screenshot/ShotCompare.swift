import AppKit
import SwiftUI

extension Strings {
  static let compareShots = "对比钉图"
  static let compareSwap = "交换"
  static let compareDiff = "高亮差异"
  static let compareThreshold = "阈值"
  static let compareFit = "适应窗口"
  static let compareSplit = "分隔线"
  static let compareHint = "左上角像素对齐 · 拖动画面或按 ← → 调整分隔线"
  static let compareLegend = "粉红为差异，橙色为单图区域"
  static let compareHelp = "预乘 sRGB 的红、绿、蓝或透明度任一通道差值大于阈值时高亮"
  static let compareLimit = "画布超过 2400 万像素或单边超过 65536 像素，仅支持滑动对比"
  static let compareFailure = "无法生成高亮图，请尝试较小的钉图"
  static let compareWorking = "正在计算差异…"
  static func compareLabel(_ image: CGImage, baseline: Bool, index: Int) -> String {
    let role = baseline ? "左侧基准" : "右侧对照"
    return "\(role) · 图 \(index)   \(image.width) × \(image.height) px"
  }
}

@MainActor
final class ShotCompare: NSObject, NSWindowDelegate {
  static let shared = ShotCompare()
  private var window: NSWindow?

  func show(baseline: CGImage, comparison: CGImage) {
    window?.close()
    let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
      defer: false)
    panel.title = Strings.compareShots
    panel.level = .floating
    panel.isReleasedWhenClosed = false
    panel.isRestorable = false
    panel.delegate = self
    let host = NSHostingView(rootView: ShotCompareView(
      pair: ShotComparePair(baseline: baseline, comparison: comparison)))
    host.sizingOptions = []
    panel.contentView = host
    panel.contentMinSize = NSSize(width: 720, height: 340)
    panel.center()
    window = panel
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  func windowWillClose(_ notification: Notification) {
    guard let closing = notification.object as? NSWindow, closing === window else { return }
    closing.contentView = nil
    window = nil
  }
}

struct ShotCompareCanvas: View {
  let pair: ShotComparePair
  let overlay: CGImage?
  let scale: CGFloat
  let fraction: Double
  var swapped = false
  var showsHandle = true

  private func layer(_ image: CGImage) -> some View {
    Image(decorative: image, scale: 1)
      .resizable().interpolation(.none)
      .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
  }

  var body: some View {
    let width = CGFloat(pair.width) * scale
    let height = CGFloat(pair.height) * scale
    let cut = CGFloat(pair.boundary(fraction)) * scale
    ZStack(alignment: .topLeading) {
      Color.clear.frame(width: width, height: height)
      layer(swapped ? pair.comparison : pair.baseline)
        .frame(width: cut, height: height, alignment: .topLeading).clipped()
      layer(swapped ? pair.baseline : pair.comparison)
        .offset(x: -cut)
        .frame(width: width - cut, height: height, alignment: .topLeading).clipped()
        .offset(x: cut)
      if let overlay { layer(overlay) }
      if showsHandle {
        Rectangle().fill(.white).frame(width: 2, height: height)
          .shadow(color: .black, radius: 2)
          .overlay {
            Image(systemName: "arrow.left.and.right").foregroundStyle(.white)
              .padding(6).background(.blue, in: Capsule())
          }
          .offset(x: cut - 1)
      }
    }
    .frame(width: width, height: height, alignment: .topLeading)
  }
}

private struct ShotCompareView: View {
  let pair: ShotComparePair
  @Environment(\.displayScale) private var displayScale
  @State private var fraction = 0.5
  @State private var swapped = false
  @State private var zoom = 0
  @State private var highlight = false
  @State private var threshold = 0.0
  @State private var overlay: CGImage?
  @State private var error: String?
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Text(Strings.compareLabel(swapped ? pair.comparison : pair.baseline,
          baseline: true, index: swapped ? 2 : 1))
        Spacer()
        Button(Strings.compareSwap, systemImage: "arrow.left.arrow.right") { swapped.toggle() }
        Spacer()
        Text(Strings.compareLabel(swapped ? pair.baseline : pair.comparison,
          baseline: false, index: swapped ? 1 : 2))
      }.font(.headline)
      GeometryReader { proxy in
        let fit = min(proxy.size.width / CGFloat(pair.width), proxy.size.height / CGFloat(pair.height))
        let scale = zoom == 0 ? fit : CGFloat(zoom) / 100 / displayScale
        ScrollView([.horizontal, .vertical]) {
          ShotCompareCanvas(pair: pair, overlay: highlight ? overlay : nil,
            scale: scale, fraction: fraction, swapped: swapped)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
              focused = true
              fraction = min(1, max(0, value.location.x / (CGFloat(pair.width) * scale)))
            })
            .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.leftArrow) { fraction = max(0, fraction - 0.01); return .handled }
        .onKeyPress(.rightArrow) { fraction = min(1, fraction + 0.01); return .handled }
      }
      HStack {
        Slider(value: $fraction, in: 0...1, step: 0.01) { Text(Strings.compareSplit) }
        Text("\(Int((fraction * 100).rounded()))%").monospacedDigit().frame(width: 45)
        Picker("", selection: $zoom) {
          Text(Strings.compareFit).tag(0)
          ForEach([25, 50, 100, 200, 400, 800], id: \.self) { Text("\($0)%").tag($0) }
        }.labelsHidden().frame(width: 120)
      }
      HStack {
        Toggle(Strings.compareDiff, isOn: $highlight)
        Slider(value: $threshold, in: 0...255, step: 1) { Text(Strings.compareThreshold) }
          .frame(width: 200).disabled(!highlight).help(Strings.compareHelp)
        Text("\(Int(threshold))").monospacedDigit().frame(width: 30)
        Spacer()
        Text(highlight ? (error ?? (overlay == nil ? Strings.compareWorking : Strings.compareLegend))
          : Strings.compareHint).font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding()
    .onAppear { focused = true }
    .task(id: highlight ? Int(threshold) : -1) {
      overlay = nil
      error = nil
      guard highlight else { return }
      do {
        try await Task.sleep(for: .milliseconds(120))
        let result = try await ShotCompareDifference.shared.render(pair, threshold: UInt8(threshold))
        try Task.checkCancellation()
        overlay = result
      } catch ShotCompareDifference.Failure.tooLarge {
        if !Task.isCancelled { error = Strings.compareLimit }
      } catch {
        if !Task.isCancelled { self.error = Strings.compareFailure }
      }
    }
  }
}
