import SwiftUI

enum PanelMetrics {
  static let header: CGFloat = 68
  static let footer: CGFloat = 48
  static let row: CGFloat = 48
  static let section: CGFloat = 28
  static let inset: CGFloat = 12
  static let radius: CGFloat = 28
  static let chrome = header + footer + 2 * inset

  static func height(groups: [String], preview: Bool, available: CGFloat) -> CGFloat {
    let limit = min(available, 480)
    return preview ? limit : listHeight(groups: groups, row: row, limit: limit)
  }

  static func listHeight(groups: [String], row: CGFloat, limit: CGFloat) -> CGFloat {
    var total = chrome
    var previous: String?
    for group in groups {
      let next = total + row + (previous == group ? 0 : section)
      guard next <= limit else { break }
      total = next
      previous = group
    }
    return min(limit, total == chrome ? 210 : total)
  }
}

extension View {
  /// Floating glass. A bar that floats over other applications' windows passes
  /// `anchored`: its content keeps the appearance's colors, while plain glass
  /// takes its brightness from the window behind, so light icons would sit on a
  /// lightened bar over a bright window in dark mode (and the reverse in light mode).
  func flitGlass(radius: CGFloat, anchored: Bool = false) -> some View {
    modifier(FloatingSurface(radius: radius, anchored: anchored))
  }
}

private struct FloatingSurface: ViewModifier {
  let radius: CGFloat
  let anchored: Bool
  /// Share of the appearance's window color laid over anchored glass.
  private static let anchorOpacity = 0.85
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast

  @ViewBuilder func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if opaque || contrast == .increased {
      content.background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.16)))
    } else if #available(macOS 26, *) {
      // Glass follows the brightness of the window behind. The overlay keeps an
      // anchored bar dark in dark mode and light in light mode, whatever is behind.
      content.background(
        anchored ? Color(nsColor: .windowBackgroundColor).opacity(Self.anchorOpacity) : Color.clear, in: shape
      ).background { Color.clear.glassEffect(.regular, in: shape).allowsHitTesting(false) }
    } else {
      content.background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.09)))
    }
  }
}

extension View {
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
      .lineLimit(1).truncationMode(.middle)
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

extension Section where Parent == SectionTitle, Content: View, Footer: View {
  init(
    _ title: String, symbol: String, @ViewBuilder content: () -> Content,
    @ViewBuilder footer: () -> Footer = { EmptyView() }
  ) {
    self.init(content: content, header: { SectionTitle(text: title, symbol: symbol) }, footer: footer)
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

  var rim: CGFloat { self == .launcher ? 5 : 3 }

  func tintOpacity(dark: Bool, increasedContrast: Bool) -> CGFloat {
    if increasedContrast { return dark ? 0.86 : 0.91 }
    switch self {
    case .launcher: return dark ? 0.56 : 0.68
    case .settings: return dark ? 0.52 : 0.38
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
      let lens = NSGlassEffectView()
      lens.style = .clear
      lens.cornerRadius = surface.radius
      install(lens)
      // Preserve the native lens at the perimeter and feather the blur under the text.
      let frost = NSHostingView(
        rootView: Rectangle().fill(.ultraThinMaterial).mask {
          RoundedRectangle(cornerRadius: surface.radius - surface.rim, style: .continuous)
            .padding(surface.rim).blur(radius: 4)
        })
      frost.sizingOptions = []
      install(frost)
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

private final class PanelSheen: NSView {
  let surface: GlassSurface
  var increasedContrast = false {
    didSet { if oldValue != increasedContrast { needsDisplay = true } }
  }
  private let reflection = CAGradientLayer()
  private let edgeMask = CAShapeLayer()

  init(_ surface: GlassSurface) {
    self.surface = surface
    super.init(frame: .zero)
    wantsLayer = true
    reflection.type = .radial
    reflection.colors = [NSColor.white.cgColor, NSColor.white.withAlphaComponent(0).cgColor]
    reflection.isHidden = true
    edgeMask.fillColor = nil
    edgeMask.strokeColor = NSColor.white.cgColor
    edgeMask.lineWidth = 2
    reflection.mask = edgeMask
    layer?.addSublayer(reflection)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [
          .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved,
        ], owner: self))
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(clearReflection),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }

  override func layout() {
    super.layout()
    reflection.frame = bounds
    edgeMask.frame = bounds
    let radius = surface.radius - 2
    edgeMask.path = CGPath(
      roundedRect: bounds.insetBy(dx: 2, dy: 2),
      cornerWidth: radius, cornerHeight: radius, transform: nil)
  }

  @objc private func clearReflection() { reflection.isHidden = true }
  override func mouseExited(with event: NSEvent) { clearReflection() }
  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseMoved(with event: NSEvent) {
    guard !bounds.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    else {
      clearReflection()
      return
    }
    let point = convert(event.locationInWindow, from: nil)
    let focus = CGPoint(x: point.x / bounds.width, y: point.y / bounds.height)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    reflection.startPoint = focus
    reflection.endPoint = CGPoint(x: focus.x + 160 / bounds.width, y: focus.y + 160 / bounds.height)
    reflection.isHidden = false
    CATransaction.commit()
  }
  required init?(coder: NSCoder) { nil }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext, !bounds.isEmpty else { return }
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let base = dark ? NSColor(srgbRed: 0.025, green: 0.04, blue: 0.09, alpha: 1) : .white
    let radius = surface.radius
    let opacity = surface.tintOpacity(dark: dark, increasedContrast: increasedContrast)
    // Keep a continuous surface without a second inset outline.
    NSGradient(colors: [
      base.withAlphaComponent(opacity + 0.035),
      base.withAlphaComponent(opacity - 0.035),
    ])?.draw(in: bounds, angle: -55)
    let light = NSColor.white
    let glint = NSGradient(
      starting: light.withAlphaComponent(dark ? 0.09 : 0.18),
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
      roundedRect: bounds.insetBy(dx: 0.55, dy: 0.55),
      xRadius: radius - 0.55, yRadius: radius - 0.55)
    context.saveGState()
    context.addPath(edge.cgPath)
    context.setLineWidth(1.1)
    context.replacePathWithStrokedPath()
    context.clip()
    let highlights: [CGFloat] = [1, 0.26, 0.06, 0.15, 0.75]
    NSGradient(colors: highlights.map { NSColor.white.withAlphaComponent($0) })?
      .draw(in: bounds, angle: -38)
    context.restoreGState()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

struct ChoiceSurface: View {
  let selected: Bool
  let hovered: Bool
  var radius: CGFloat = 12
  var marker = true
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let strong = contrast == .increased
    if selected {
      shape.fill(Color.accentColor.opacity(0.16))
        .overlay(shape.strokeBorder(strong ? Color.primary : Color.accentColor.opacity(0.26),
                                    lineWidth: strong ? 2 : 1))
        .overlay(alignment: .leading) {
          if marker {
            Capsule().fill(strong ? Color.primary : Color.accentColor)
              .frame(width: 3, height: 16).padding(.leading, 4)
          }
        }
    } else if hovered {
      shape.fill(.primary.opacity(strong ? 0.14 : 0.065))
    }
  }
}

struct HoverButton: ButtonStyle {
  var selected = false
  @State private var hovered = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(ChoiceSurface(selected: selected, hovered: enabled && hovered, radius: 9, marker: false))
      .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
      .onHover { hovered = $0 }
  }
}

extension NSPanel {
  static func notice<Content: View>(@ViewBuilder content: (NSPanel) -> Content) -> NSPanel {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    let view = NSHostingView(rootView: content(panel))
    panel.contentView = view
    panel.setContentSize(view.fittingSize)
    return panel
  }

  @discardableResult
  func showNotice(for seconds: Int) -> Task<Void, Never> {
    orderFrontRegardless()
    return Task {
      try? await Task.sleep(for: .seconds(seconds))
      if !Task.isCancelled { self.orderOut(nil) }
    }
  }
}
