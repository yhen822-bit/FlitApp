import Foundation

struct LauncherPreferences: Equatable {
  static let key = "launcherLayout"
  static let offsets = -50...50
  static let rowCounts = 1...20
  var horizontal = 0
  var vertical = 7
  var rows = 10

  static func read(from defaults: UserDefaults = Preferences.current) -> Self {
    let stored = defaults.dictionary(forKey: key)
    func integer(_ name: String, in range: ClosedRange<Int>) -> Int? {
      guard let value = stored?[name] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
        let number = value as? Int, range.contains(number)
      else { return nil }
      return number
    }
    var result = Self()
    if let x = integer("horizontal", in: offsets) { result.horizontal = x }
    if let y = integer("vertical", in: offsets) { result.vertical = y }
    if let count = integer("rows", in: rowCounts) { result.rows = count }
    return result
  }

  func save(to defaults: UserDefaults = Preferences.current) {
    if self == Self() {
      defaults.removeObject(forKey: Self.key)
    } else {
      defaults.set(
        ["horizontal": horizontal, "vertical": vertical, "rows": rows], forKey: Self.key)
    }
  }
}

struct LauncherLayout {
  static let row: CGFloat = 40
  private static let compactHeader: CGFloat = 60
  let frame: CGRect
  let header: CGFloat
  let collapsed: Bool

  @MainActor
  init(
    in screen: CGRect, results: Results, compact: Bool, emptyQuery: Bool,
    preferences: LauncherPreferences = LauncherPreferences()
  ) {
    collapsed = compact && emptyQuery && results.mainSearch
    header = collapsed ? Self.compactHeader : PanelMetrics.header
    let width = min(680, max(0, floor(screen.width - 20)))
    let bottom = ceil(screen.minY + 10)
    let centeredX = screen.midX - width / 2
    let x: CGFloat
    let top: CGFloat
    if results.history {
      x = centeredX.rounded()
      top = min(screen.maxY - 10, screen.midY + min(270, screen.height * 0.37))
    } else {
      let preferredX = centeredX + screen.width * CGFloat(preferences.horizontal) / 100
      x = min(floor(screen.maxX - 10 - width), max(ceil(screen.minX + 10), preferredX.rounded()))
      // The previous six-row panel opened 42 pt above center. Anchor the search field
      // to the usual two-group opening, independent of subsequent result counts.
      let body = PanelMetrics.chrome + Self.row * CGFloat(preferences.rows)
      let opening = body + CGFloat(min(2, preferences.rows)) * PanelMetrics.section
      // Keep the same field center when the compact header grows on the first keystroke.
      let offset = compact ? 270 + (PanelMetrics.header - Self.compactHeader) / 2 : 42 + opening / 2
      let preferredTop = screen.midY + offset + screen.height * CGFloat(preferences.vertical) / 100
      // Reserve space for apps, links and commands even when opening near the bottom.
      let fullHeight = body + CGFloat(min(3, preferences.rows)) * PanelMetrics.section
      let expandedTop = min(
        floor(screen.maxY - 10), max(bottom + fullHeight, preferredTop.rounded()))
      top = expandedTop - (PanelMetrics.header - header) / 2
    }

    let height: CGFloat
    if collapsed {
      height = header
    } else if results.mainSearch {
      height = PanelMetrics.listHeight(
        groups: results.rows.prefix(preferences.rows).map(\.group), row: results.rowHeight,
        limit: max(0, top - bottom))
    } else {
      let filters = results.showsFilters ? Results.filterHeight : 0
      height =
        PanelMetrics.height(
          groups: results.rows.prefix(9).map(\.group), preview: results.preview != nil,
          available: screen.height - 20 - filters) + filters
    }
    frame = CGRect(
      x: x, y: max(bottom, top - height).rounded(),
      width: width, height: height)
  }
}
