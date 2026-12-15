import SwiftUI

enum PanelMetrics {
  static let header: CGFloat = 68
  static let footer: CGFloat = 48
  static let row: CGFloat = 48
  static let section: CGFloat = 28
  static let inset: CGFloat = 10
  static let radius: CGFloat = 28

  static func height(groups: [String], preview: Bool, available: CGFloat) -> CGFloat {
    let limit = min(available, 480)
    guard !preview else { return limit }
    var total = header + footer + 2 * inset
    var previous: String?
    for group in groups {
      let next = total + row + (previous == group ? 0 : section)
      guard next <= limit else { break }
      total = next
      previous = group
    }
    return min(limit, max(210, total))
  }
}

extension View {
  @ViewBuilder func flitGlass(radius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if #available(macOS 26, *) {
      self.glassEffect(.regular, in: shape)
    } else {
      self.background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.09)))
    }
  }

  func insetSurface(_ radius: CGFloat = 16) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return self.background(.background.opacity(0.6), in: shape)
      .clipShape(shape).overlay(shape.strokeBorder(.primary.opacity(0.07)))
  }
}

struct KeyCap: View {
  let key: String
  init(_ key: String) { self.key = key }
  var body: some View {
    Text(key).font(.system(size: 12, weight: .medium, design: .rounded))
      .padding(.horizontal, 5).frame(minWidth: 22, minHeight: 21)
      .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.08)))
      .fixedSize()
  }
}

struct SymbolTile: View {
  let symbol: String
  let color: Color
  var size: CGFloat = 30
  var body: some View {
    Image(systemName: symbol).font(.system(size: size * 0.52, weight: .medium))
      .foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.29))
      .overlay(RoundedRectangle(cornerRadius: size * 0.29).strokeBorder(.white.opacity(0.22)))
      .accessibilityHidden(true)
  }
}

struct SectionTitle: View {
  let text: String
  let symbol: String
  var body: some View {
    Label(text, systemImage: symbol).font(.headline).foregroundStyle(.primary)
      .textCase(nil).symbolRenderingMode(.hierarchical)
  }
}

struct EmptyResults: View {
  let symbol: String
  let title: String
  var body: some View {
    VStack(spacing: 9) {
      Image(systemName: symbol).font(.system(size: 28, weight: .light))
      Text(title).font(.body.weight(.medium))
    }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// The system supplies the refraction. Keep the edge reflection outside the content hierarchy.
final class PanelSheen: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let base = dark ? NSColor.black : .white
    let aqua = NSColor(srgbRed: 0.19, green: 0.78, blue: 0.96, alpha: dark ? 0.17 : 0.12)
    let iris = NSColor(srgbRed: 0.48, green: 0.38, blue: 1, alpha: dark ? 0.16 : 0.1)
    NSGradient(colors: [aqua, base.withAlphaComponent(0.06), iris])?.draw(in: bounds, angle: -28)
    let edge = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.65, dy: 0.65),
      xRadius: PanelMetrics.radius, yRadius: PanelMetrics.radius)
    edge.lineWidth = 1.3
    NSColor.white.withAlphaComponent(dark ? 0.19 : 0.48).setStroke()
    edge.stroke()
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}
