import SwiftUI

extension Strings {
  static let shotColors = ["红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "白色", "黑色"]
}

// The SwiftUI control supplies the actual bounds, including disabled controls.
// This background never intercepts a click or becomes first responder.
final class ShotHintAnchor: NSView {
  var label = ""
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct HintBackground: NSViewRepresentable {
  let label: String
  func makeNSView(context: Context) -> ShotHintAnchor { ShotHintAnchor() }
  func updateNSView(_ view: ShotHintAnchor, context: Context) { view.label = label }
}

extension View {
  func shotHint(_ label: String) -> some View {
    background(HintBackground(label: label)).accessibilityLabel(label)
  }
}

struct ShotHint: Equatable {
  let label: String
  let frame: CGRect

  @MainActor private static func title(_ label: String) -> NSAttributedString {
    NSAttributedString(string: label, attributes: [
      .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
    ])
  }

  @MainActor init(_ label: String, x: CGFloat, toolbar: CGRect, bounds: CGRect) {
    self.label = label
    let width = ceil(Self.title(label).size().width) + 22
    let height: CGFloat = 29
    let below = toolbar.minY - height - 6
    let y = below >= bounds.minY + 4 ? below : toolbar.maxY + 6
    frame = CGRect(
      x: max(bounds.minX + 4, min(round(x - width / 2), bounds.maxX - width - 4)),
      y: min(bounds.maxY - height - 4, y), width: width, height: height)
  }

  @MainActor func draw() {
    let path = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
    NSColor(white: 0.1, alpha: 0.97).setFill()
    path.fill()
    NSColor.white.withAlphaComponent(0.3).setStroke()
    path.stroke()
    let text = Self.title(label)
    text.draw(at: CGPoint(x: frame.midX - text.size().width / 2,
      y: frame.midY - text.size().height / 2))
  }
}
