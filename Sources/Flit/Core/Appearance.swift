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
    return self.background(.background.opacity(0.32), in: shape)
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

enum GlassSurface {
  case launcher, settings
  var radius: CGFloat { self == .launcher ? PanelMetrics.radius : 16 }

  func tintOpacity(dark: Bool, increasedContrast: Bool) -> CGFloat {
    if increasedContrast { return dark ? 0.66 : 0.62 }
    switch self {
    case .launcher: return dark ? 0.48 : 0.15
    case .settings: return dark ? 0.48 : 0.21
    }
  }
}

// Only the background is filtered. The search field and controls stay fully opaque.
final class FrostedSurface: NSView {
  private let sheen: PanelSheen
  init(_ surface: GlassSurface) {
    sheen = PanelSheen(surface)
    super.init(frame: .zero)
    if #available(macOS 26, *) {
      // Clear glass alone can reveal fine detail when the window becomes key.
      let frost = NSHostingView(rootView: Rectangle().fill(.ultraThinMaterial))
      frost.sizingOptions = []
      install(frost)
      let lens = NSGlassEffectView()
      lens.style = .clear
      lens.cornerRadius = surface.radius
      install(lens)
    } else {
      let blur = NSVisualEffectView()
      blur.blendingMode = .behindWindow
      blur.material = .sidebar
      blur.state = .active
      install(blur)
    }
    install(sheen)
  }

  var increasedContrast: Bool {
    get { sheen.increasedContrast }
    set { sheen.increasedContrast = newValue }
  }

  required init?(coder: NSCoder) { nil }

  private func install(_ view: NSView) {
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view)
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct SettingsBackdrop: NSViewRepresentable {
  func makeNSView(context: Context) -> FrostedSurface {
    FrostedSurface(.settings)
  }
  func updateNSView(_ view: FrostedSurface, context: Context) {
    view.increasedContrast = context.environment.colorSchemeContrast == .increased
  }
}

private final class PanelSheen: NSView {
  let surface: GlassSurface
  var increasedContrast = false {
    didSet { if oldValue != increasedContrast { needsDisplay = true } }
  }
  init(_ surface: GlassSurface) {
    self.surface = surface
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { nil }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext, !bounds.isEmpty else { return }
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let base = dark ? NSColor(srgbRed: 0.025, green: 0.04, blue: 0.09, alpha: 1) : .white
    let radius = surface.radius
    let opacity = surface.tintOpacity(dark: dark, increasedContrast: increasedContrast)
    NSGradient(colors: [
      base.withAlphaComponent(opacity + 0.055),
      base.withAlphaComponent(opacity),
      base.withAlphaComponent(opacity - 0.015),
    ])?.draw(in: bounds, angle: -45)

    let light = NSColor.white
    let glint = NSGradient(
      starting: light.withAlphaComponent(dark ? 0.16 : 0.31),
      ending: light.withAlphaComponent(0))
    context.saveGState()
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).addClip()
    for corner in [
      NSPoint(x: bounds.minX, y: bounds.maxY), NSPoint(x: bounds.maxX, y: bounds.minY),
    ] {
      glint?.draw(
        fromCenter: corner, radius: 0, toCenter: corner, radius: radius * 3.5, options: [])
    }
    context.restoreGState()

    // Catch light on opposite arcs, fading to a hairline on the straight sides.
    let edge = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.9, dy: 0.9),
      xRadius: radius - 0.9, yRadius: radius - 0.9)
    context.saveGState()
    context.addPath(edge.cgPath)
    context.setLineWidth(1.8)
    context.replacePathWithStrokedPath()
    context.clip()
    let highlights: [CGFloat] = [1, 0.38, 0.075, 0.20, 0.92]
    NSGradient(colors: highlights.map { NSColor.white.withAlphaComponent($0) })?
      .draw(in: bounds, angle: -38)
    context.restoreGState()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}
