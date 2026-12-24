enum Strings {
  static let launcherSection = "启动器"
  static let keyboardHint = "选择一项录制快捷键，按 Esc 取消。"
  static let emptyHistory = "还没有剪贴板记录"
  static let emptyLinks = "还没有快捷链接"
  static let more = "更多操作"
  static let openItem = "打开"
  static let linkExample = #"https://example.org/?q={argument name="关键词"}"#
  static let iconField = "SF Symbol"
  static let historyStorage = "记录与保留"
  static let textRecognition = "图像文字识别"
  static let appSelectionHint = "勾选应用以显示在搜索结果中"
  static let back = "返回"
  static let version = "版本"

  static let useClipboard = "使用剪贴板文本打开"
  static let clipboardWarning = "剪贴板文本将传给以下链接或应用，可能被网站或浏览器历史记录保存。"
  static let clipboardUnavailable = "剪贴板已变更、受保护或没有可用文本。"
  static let compact = "紧凑模式"
  static let loginItem = "登录时启动 Flit"
  static let approveLogin = "等待批准，打开系统登录项设置"
  static let loginFailed = "无法设置登录项，请检查应用安装位置和系统登录项设置。"
  static let edit = "编辑"
  static let editActions = ["a": "全选", "c": "拷贝", "v": "粘贴", "x": "剪切", "z": "撤销"]
  static let settings = "设置…"
  static let settingsTitle = "Flit 设置"
  static let quit = "退出 Flit"
  static let general = "通用"
  static let permissions = "权限"
  static let accessibility = "辅助功能"
  static let postEvents = "模拟粘贴"
  static let enabled = "已授权"
  static let disabled = "未授权"
  static let requestPaste = "请求模拟粘贴权限"
  static let recheck = "重新检查"
  static let retryHint = "若已开启，请重新检查。仍未授权时，从菜单栏退出 Flit，再打开同一份应用。"
  static var permissionHint: String {
    switch ControlSettings() {
    case .accessibility: "请在「隐私与安全性 → 辅助功能」中允许 Flit 控制电脑。"
    case .deviceControl: "请在「隐私与安全性 → 设备控制和数据访问」中检查 Flit 的开关。"
    case .split: "请按系统提示在「隐私与安全性」中检查「系统与 App 保护覆盖」或「无障碍」。授权范围可能因目标 App 而异。"
    }
  }
  static let systemSettings = "打开系统设置"
  static let storage = "本地存储"
  static let loading = "正在打开数据库…"
  static let ready = "数据库已就绪"
  static let failed = "无法打开本地数据库，已保留原数据。请检查磁盘空间和文件权限。"
}

extension Strings {
  static let launcher = "打开启动器"
  static let search = "搜索应用、快捷链接和命令"
  static let showInLauncher = "在启动器中显示"
  static let linkCommands = "快捷链接管理"
  static let partialVisibility = "部分显示（沿用旧设置）。关闭将全部隐藏，再开启将全部显示。"
  static let smartRanking = "智能排序"
  static let clearLearning = "清除学习记录"
  static let learningHint = "根据近期成功选择调整同组结果。仅在本机保留短词摘要，最长 90 天。关闭后暂停学习，清除也会重置常用应用。"
  static let commandVisibilityHint = "仅控制内置命令。应用、已保存的快捷链接、全局快捷键和菜单栏入口不受影响。"
  static let commands = "命令"
  static let run = "执行"
  static let empty = "没有找到匹配项"
  static let actions = "操作"
  static let retry = "重试"
  static let conflict = "快捷键已被占用或无法注册"
  static let recording = "按下组合键，Esc 取消"
  static let clear = "清除"
  static let reset = "恢复默认"
  static let record = "录制"
  static let screen = "所在屏幕"
  static let screens = ["鼠标所在屏", "前台窗口所在屏", "主屏"]
  static let launcherLayout = "位置与行数"
  static let horizontalOffset = "水平偏移"
  static let verticalOffset = "垂直偏移"
  static let visibleRows = "候选行数"
  static let layoutHint = "偏移按所选屏幕的可用宽高计算。下次唤起生效，空间不足时自动调整位置和行数。"
  static func offset(_ value: Int, horizontal: Bool) -> String {
    if value == 0 { return horizontal ? "居中 0%" : "原位 0%" }
    let direction = horizontal ? (value < 0 ? "左移" : "右移") : (value < 0 ? "下移" : "上移")
    return "\(direction) \(abs(value))%"
  }
  static func rowCount(_ value: Int) -> String { "\(value) 行" }
  static let shortcuts = "快捷键"
}

extension Strings {
  static let apps = "应用"
  static let openFailed = "无法打开应用"
}

extension Strings {
  static let directories = "附加搜索目录"
  static let addFolder = "添加目录…"
  static let remove = "移除"
  static let resetRank = "重置排名"
  static let searchApps = "搜索应用"
  static let invalidAlias = "别名只能使用小写英文字母和数字，且不能重复。留空可清除。"
  static let cancel = "取消"
  static let save = "保存"
  static let alias = "设置别名…"
  static let saveFailed = "未能保存更改，请检查本地存储。"
  static let forceWarning = "强制退出可能丢失未保存的更改。"
  static let uninstall = "卸载…"
  static let uninstallHint = "请先退出要卸载的应用。下一步将列出完整路径供确认。"
  static let scanLeftovers = "检查用户资源库中与应用标识符同名的残留"
  static let review = "查看清单"
  static let uninstallBlocked = "无法核实应用，或应用仍在运行。请退出应用并重新选择。"
  static let moveToTrash = "移到废纸篓"
  static let trashHint = "将移动下列应用。仅勾选的残留会一并移动，可能包含个人数据或其他版本共用的设置。"
  static let trashFailed = "以下项目未能移到废纸篓"
  static let appActions = [
    "打开", "在 Finder 中显示", "显示包内容", "拷贝 Bundle ID", "拷贝路径", alias, "隐藏", "退出", "强制退出", uninstall,
  ]
}

extension Strings {
  static let links = "快捷链接"
  static let createLink = "新建快捷链接…"
  static let shortcode = "启动器短码"
  static let shortcodeHint = "选填，如 gh。短码后按空格填参数，按回车打开。"
  static let enterArguments = "填写参数"
  static let spaceKey = "空格"
  static let codeConflict = "短码与其他链接短码或应用别名重复，请换一个。"
  static let editLink = "编辑快捷链接"
  static let name = "名称"
  static let template = "链接或路径"
  static let pasteLink = "从剪贴板填入"
  static let systemDefault = "系统默认"
  static let openWith = "打开方式"
  static let hidden = "在启动器中隐藏"
  static let visible = "在启动器中显示"
  static let fetchIcons = "从 HTTPS 站点获取图标"
  static let invalidLink = "请检查名称、链接和参数格式。参数最多 3 个，不能插入域名或查询键。"
  static let duplicateLink = "名称已存在，请使用其他名称。"
  static let importLinks = "导入 JSON…"
  static let exportLinks = "导出 JSON…"
  static let importFailed = "导入失败，请检查文件、版本和链接格式。原有数据已保留。"
  static let missingArgument = "请填写必填参数"
  static let openLinkFailed = "无法打开链接，请检查路径和关联应用。"
  static let delete = "删除"
  static let linkActions = ["打开", "用其他应用打开…", "编辑…", "复制一份", "拷贝链接", "拷贝名称", hidden, delete]
  static let arguments = "参数"
}

extension Strings {
  static let chromeBookmarks = "Chrome 书签"
  static let searchBookmarks = "在启动器中搜索 Chrome 书签"
  static let bookmarkIndex = "书签索引"
  static let bookmarksHint =
    "自动识别本机 Chrome 配置，只读书签和同配置的网站图标。索引仅存于内存，不联网、不读取历史，关闭即清空。"
  static let bookmarkAuthorize = "授权访问…"
  static let bookmarkConfirm = "允许访问"
  static let bookmarkConfirmHint = "请直接确认当前文件夹，Flit 将重新扫描书签。不要选择子文件夹。"
  /// The search is off and every launch reads once it is on.
  static let bookmarkAccessHint = "开启时会尝试读取，macOS 可能询问是否允许。"
  /// The search is off and a launch does not read.
  static let bookmarkOnDemandAccessHint =
    "开启后不会立即读取：在启动器里选「读取 Chrome 书签」或点「立即重新扫描」才开始，macOS 的权限提示如果出现也在那时。"
  /// The command of the launcher by which a session that waits asks for its bookmarks.
  static let bookmarkRead = "读取 Chrome 书签"
  /// Reading on demand, on unless the user turns it off.
  static let bookmarkOnDemand = "启动时不读取，需要时再读取"
  static let bookmarkOnDemandHint =
    "开启后，启动时不访问 Chrome 配置文件夹。要搜索书签，先在启动器里选「读取 Chrome 书签」，或在这里点「立即重新扫描」；读取完成后，本次运行里的搜索照常出现书签。macOS 的权限提示如果出现，也在那时。选择配置文件夹只记住所选路径，到读取时才检查；「授权访问…」同样会读取。每次启动重新等待，索引只在内存中。"
  static let bookmarkDeniedHint =
    "已暂停自动扫描。点「授权访问…」会先重新扫描当前文件夹：已能读取就直接恢复，仍被拒绝才需要确认文件夹。是否放行由 macOS 决定，不保证长期有效；受管理的设备可能需要管理员放行。"
  static let bookmarkPartialDeniedHint =
    "已跳过被拒绝的来源，其他配置仍会更新。点「授权访问…」会先重新扫描当前文件夹：已能读取就直接恢复，仍被拒绝才需要确认文件夹，或在权限调整后立即重新扫描。"
  /// The user has not yet chosen how a launch reads, as after an update from a version that
  /// never asked.
  static let bookmarkUnchosenHint =
    "此前没有选择过这个开关，没有选择时启动也不读取。要每次启动自动读取，关闭它即可。"
  static let bookmarkFallback = "在 Chrome 打开 chrome://version，按「个人资料路径」选择最后一级文件夹。选择后只读取该配置，本机保留文件夹引用。"
  static let bookmarkManual = "仅所选配置"
  static let bookmarkAutomatic = "自动识别"
  static let bookmarkSelect = "选择配置文件夹…"
  static let bookmarkReset = "恢复自动识别"
  static let bookmarkRescan = "立即重新扫描"
  static let bookmarkScanning = "正在扫描…"
  static let bookmarksOff = "已关闭"
  static let bookmarksLoading = "正在读取…"
  static let bookmarksWaiting = "尚未读取，在启动器选「读取 Chrome 书签」"
  static let bookmarksMissing = "未找到 Chrome 配置文件夹"
  static let bookmarksNoFiles = "配置中未找到 Bookmarks 或 AccountBookmarks"
  static let bookmarksDenied = "访问被拒绝，无法确定具体限制"
  static let bookmarksLinked = "不支持符号链接，请使用实际文件夹和文件"
  static let bookmarksInvalid = "配置路径或书签文件类型无效"
  static let bookmarksEncrypted = "仅发现加密书签副本，无法索引"
  static let bookmarksUnreadable = "读取或解析失败，无法确定是否与权限有关"
  static func bookmarksReady(_ count: Int, _ profiles: Int) -> String {
    "已索引 \(count) 条书签 · \(profiles) 个配置文件"
  }
  static let bookmarksPartial = "部分来源暂时无法读取"
  static let bookmarksTruncated = "书签文件超出大小、深度或条数限制"
  static let bookmarkOpenChrome = "在 Chrome 中打开"
  static let bookmarkOpenBrowser = "用默认浏览器打开"
  static let bookmarkCopyLink = "拷贝链接"
  static let bookmarkCopyName = "拷贝名称"
}

extension Strings {
  static let clipboard = "剪贴板历史"
  static let clips = "剪贴板"
  static let clipKinds = ["文本", "链接", "邮件", "文件", "图片", "颜色"]
  static let pin = "置顶"
  static let unpin = "取消置顶"
  static let recent = "最近复制"
  static let pause = "暂停记录"
  static let excluded = "排除的应用"
  static let addApp = "添加应用…"
  static let retention = "保留时长"
  static let periods = ["1 天", "1 周", "1 个月", "3 个月", "不限"]
  static let capacity = "容量上限"
  static let clipFull = "历史容量不足，请取消部分置顶或提高容量上限。"
  static let paste = "粘贴"
  static let copy = "拷贝"
  static let plain = "粘贴为纯文本"
  static let rename = "重命名"
  static let deleteAll = "删除全部"
  static let deleteWarning = "将永久删除本机所有剪贴板历史，包括置顶条目。"
  static let cancelledPaste = "目标或剪贴板已改变，已取消自动粘贴。"
  static let copiedOnly = "已拷贝，可按 ⌘V 粘贴。请在 Flit 设置 → 通用中检查模拟粘贴权限。"
  static let all = "全部"
  static func fileCount(_ count: Int) -> String { "文件 · \(count) 项" }
  static let invalidFiles = "文件引用不完整或无法打开，请重新复制。"
  static let previewFailed = "图片损坏或尺寸过大，无法预览。"
  static let screenshotTerms = "截图 屏幕快照 screenshot image"
  static func missingFiles(_ missing: Int, _ total: Int, _ first: String) -> String {
    "共 \(total) 项，\(missing) 项已移动、删除或不可访问（\(first)）。操作已取消，请重新复制。"
  }
  static let truncated = "仅摘要"
  static let clipError = "无法读取或保存剪贴板历史。"
}

extension Strings {
  static let recognize = "自动识别图片文字"
  static let accurate = "准确"
  static let fast = "快速"
  static let recognition = "识别模式"
  static let saveImage = "存储为…"
  static let copyPNG = "拷贝为 PNG"
  static let copyQR = "识别并拷贝二维码内容"
  static let noQR = "没有识别到可读取的二维码"
  static let copyText = "拷贝图中文字"
  static let noText = "未识别到文字"
}

extension Strings {
  static let window = "窗口管理"
  static let missingWindow = "没有可操作的窗口"
  static let unsupported = "当前窗口不支持此调整"
  static let noUndo = "没有可恢复的调整"
  static let splitCrowded = "两个窗口的最小宽度加起来超过这一屏，已恢复到调整前"
  static let noPair = "没有和它左右相接的窗口"
  static let layoutTitle = "分屏布局"
  static let layoutRatio = "比例（当前窗口 : 另一侧）"
  static let layoutSide = "当前窗口放在"
  static let layoutOther = "另一侧的窗口"
  static let layoutKeep = "不改动另一侧"
  static let layoutNone = "这一屏的当前桌面上没有其他可调整的窗口"
  static let layoutCurrent = "当前窗口"
  static let layoutUnchanged = "另一侧不变"
  static let layoutApply = "应用"
  static let layoutChoose = "↑↓ 选择项目　←→ 调整　↩ 应用　esc 取消"
  static let layoutConfirmHint = "回车应用，esc 取消；应用之前窗口不会移动"
  static let layoutTargetGone = "当前窗口已经变化，没有做任何调整"
  static let layoutOtherGone = "所选的另一个窗口已经移动、变化或关闭，没有做任何调整"
  static let layoutLeft = "左侧"
  static let layoutRight = "右侧"
  static func layoutShare(_ share: Int) -> String { "当前窗口 \(share)%" }
  static let layoutSearching = "正在查找这一屏上的窗口…"
  static let layoutMoreAbove = "列表上移一行"
  static let layoutMoreBelow = "列表下移一行"
  static let layoutPosition = "位于屏幕"
  static func layoutSideChoice(_ side: String) -> String { "当前窗口放在" + side }
  static func layoutSummary(current: String, side: String, share: Int, other: String?, rest: Int) -> String {
    var text = "当前窗口" + (current.isEmpty ? "" : " " + current) + " 放在" + side + "，占 " + String(share) + "%"
    text += "；" + (other.map { "另一侧是 " + $0 + "，占 " + String(rest) + "%" } ?? layoutUnchanged)
    return text
  }
  static let needAccess = "请先授予辅助功能权限"
  static let edge = "屏幕边缘间距"
  static let gap = "窗口间距"
  static let animate = "短动画"
  static let noDisplay = "未检测到其他显示器"
  static let restoreNoScreen = "窗口原来所在的屏幕现在不在，没有做任何调整"
  static let windowTooLarge = "窗口缩到最小也比那一屏的可用区大，没有移动"
  static let recover = "放回屏幕"
  static func recoverOffer(_ count: Int) -> String {
    "屏幕已变化，" + String(count) + " 个 Flit 调整过的窗口落在屏幕外"
  }
  static func recovered(_ back: Int, _ left: Int) -> String {
    "已把 " + String(back) + " 个窗口放回屏幕" + (left > 0 ? "，" + String(left) + " 个没能放回" : "")
  }
  static let positionHint = "主屏左上角为原点，向右和向下为正，单位为点。"
  static let sizeHint = "输入宽度和高度，单位为点。"
  static let dimensions = ["宽度", "高度"]
  static let applyFrame = "应用"
  static let windowCommands = [
    ("左半屏", "Left Half"), ("右半屏", "Right Half"), ("上半屏", "Top Half"), ("下半屏", "Bottom Half"),
    ("最大化", "Maximize"), ("居中", "Center"), ("恢复", "Restore"),
    ("最大高度", "Maximize Height"), ("最大宽度", "Maximize Width"),
    ("左三分之一", "Left Third"), ("中三分之一", "Center Third"), ("右三分之一", "Right Third"),
    ("左上四分之一", "Top Left Quarter"), ("右上四分之一", "Top Right Quarter"),
    ("左下四分之一", "Bottom Left Quarter"), ("右下四分之一", "Bottom Right Quarter"),
    ("切换全屏", "Toggle Full Screen"), ("移到上一个显示器", "Previous Display"), ("移到下一个显示器", "Next Display"),
    ("左上六分之一", "Top Left Sixth"), ("中上六分之一", "Top Center Sixth"), ("右上六分之一", "Top Right Sixth"),
    ("左下六分之一", "Bottom Left Sixth"), ("中下六分之一", "Bottom Center Sixth"),
    ("右下六分之一", "Bottom Right Sixth"),
    ("合理尺寸", "Reasonable Size"), ("移动窗口…", "Move Window"), ("调整大小…", "Resize Window"),
    ("最小化当前显示器所有窗口", "Minimize All Windows"),
    ("定宽居中", "Fixed Width Center"), ("左右互换", "Swap Sides"),
    ("分屏布局", "Split Layout"), ("保存布局…", "Save Layout"), ("布局预设", "Layout Presets"),
  ]
  static let widthCycle = "宽度循环"
  static let sideWidths = "左右贴边"
  static let centerWidths = "定宽居中"
  static let widthHint = "按顺序循环并铺满可用高度。受应用最小宽度限制时，跳过相同尺寸。"
  static let widthError = "请输入 1 到 100 的整数百分比。"
  static let widthSteps = ["第一档", "第二档", "第三档"]
  static let legacyLayouts = "已绑定的旧布局"
  static let snapDragging = "拖拽到屏幕边缘时吸附"
  static let snapDraggingHint =
    "默认关闭，关闭时不监听任何鼠标或按键。开启后，把窗口拖到屏幕外围边缘时先显示预览，松开鼠标才贴靠：左右边缘各半屏，顶部铺满可用区域，顶部两角各四分之一，沿用宽度循环的第一档、边缘间距、窗口间距、最小宽度让位和「恢复」。拖离边缘或按 Esc 取消。单击、拖动文件或文字、调整大小都不触发；连着另一块屏幕的边缘不触发，窗口照常移过去。只在按住鼠标期间观察其他应用的左键事件和 Esc 键，不记录、不拦截，也不读取或更改系统的平铺设置；系统的贴边平铺开着时两个预览会同时出现，松开后自行移动的窗口交给系统。"
  static func snapRelease(_ title: String) -> String { "松开鼠标：" + title }
}

extension Strings {
  static let features = "功能"
  static let startup = "启动"
  static let appKeyHint = "默认可搜索所有应用。按快捷键启动或激活应用，再按一次隐藏。"
  static let manageApps = "管理搜索与别名…"
  static let appHotkeys = "应用快捷键"
  static let emptyAppKeys = "尚未添加应用快捷键"
  static let done = "完成"
  static let selectAgain = "重新框选"
  static let selectHint = "拖动框选  ·  空格选窗口  ·  Esc 取消"
  static let doubleCopy = "双击拷贝"
  static let missingApp = "未找到应用"
  static let capture = "截图"
  static let takeShot = "截取屏幕区域"
  static let editPNG = "打开 PNG 编辑…"
  static let captureHint = "拖动框选，或按空格切换到窗口选择。原地标注，双击选区拷贝，按 Esc 取消。"
  static let screenAccess = "屏幕与系统录音"
  static let captureAccess = "请在系统设置中允许 Flit 录制屏幕，然后重新打开 Flit。"
  static let shotFailed = "无法读取或保存图片"
  static let screenshotTitle = "Flit 截图"
  static let tools = ["画笔", "箭头", "矩形", "椭圆", "文字", "序号", "马赛克", "实色遮挡"]
  static let undoMark = "撤销"
  static let redoMark = "重做"
  static let stroke = "线条粗细"
  static let ink = "标注颜色"
  static let typeHere = "输入文字后点击图片放置"
}

extension Strings {
  static let selectionBar = "划词"
  static let selectionEnabled = "启用划词浮条"
  static let selectionEnabledHint =
    "默认关闭，不沿用 0.5.15 及更早版本的划词设置。只在选区、前台应用和窗口都能核实时显示浮条；不抢焦点，不模拟复制，不读取剪贴板，不联网，也不记录选中的文字。"
  static let selectionTriggers = "触发方式"
  static let selectionHotkey = "按需显示浮条"
  static let selectionDrag = "拖选文字后显示"
  static let selectionDoubleClick = "双击选词后显示"
  static let selectionGestureHint =
    "快捷键随时可按；鼠标动作需单独打开。没有选区或应用不提供选区时会说明原因，并提供粘贴文字的入口。"
  static let selectionBundleID = "应用标识符（如 com.example.Editor）"
  static let selectionAdd = "添加"
  static let selectionExcludedHint = "这些应用中不读取、不提示。密码管理器始终排除。"
  static let selectionPrivacy = "隐私"
  static let selectionPrivacyHint =
    "算式、单位、时间和文字转换都在本机完成。点按单元格才会写入剪贴板；Esc、点击其他位置或切换应用会关闭浮条。"
  static let selectionNothing = "没有选中文字"
  static let selectionPermission = "需要辅助功能权限才能读取选中的文字"
  static let selectionUnsupported = "此应用不提供可读取的选区"
  static let selectionUnverified = "无法完整读取这个选区，请粘贴文字"
  static let selectionReading = "正在读取选区…"
  static let selectionCopy = "复制"
  static let selectionCopyHint = "复制选中的文字"
  static let selectionMore = "更多"
  static let selectionPaste = "粘贴文字…"
  static let selectionPasteHint = "不读取剪贴板：由你粘贴或输入文字"
  static let selectionInputPlaceholder = "按 ⌘V 粘贴，或输入文字"
  static let selectionPasteButton = "粘贴"
  static let selectionOpenSettings = "打开系统设置"
}

extension Strings {
  static let saveLayoutTitle = "保存布局"
  static let layoutPresetsTitle = "布局预设"
  static let presetNameNeeded = "请给这个布局取一个名称"
  static func presetNameLong(_ limit: Int) -> String { "名称最多 \(limit) 个字" }
  static let presetNameTaken = "已经有同名的布局，请换一个名称"
  static func presetCountProblem(_ count: Int, _ least: Int, _ most: Int) -> String {
    count < least ? "再选 \(least - count) 个窗口" : "最多 \(most) 个窗口"
  }
  static func presetMost(_ most: Int) -> String { "最多 \(most) 个窗口" }
  static let presetNoIdentifier = "这个窗口的应用没有标识符，不能保存"
  static let presetName = "名称"
  static func presetWindows(_ least: Int, _ most: Int) -> String { "布局里的窗口（选 \(least) 到 \(most) 个）" }
  static func presetChosen(_ count: Int) -> String { "已选 \(count) 个" }
  static let presetNone = "还没有保存的布局。执行「保存布局」，把 2 到 3 个窗口现在的位置存下来。"
  static let presetSaveHint = "空格 勾选窗口　↓ 或 Tab 到名称　回车保存"
  static let presetKept = "只保存各窗口的位置和应用，不保存窗口标题、路径或内容"
  static func presetHas(_ count: Int) -> String { "\(count) 个窗口" }
  static func presetPlace(_ number: Int) -> String { "位置 \(number)" }
  static func presetAmbiguous(_ count: Int) -> String { "有 \(count) 个窗口可以放，请选择" }
  static let presetMissing = "没有找到这个应用的窗口，可以改选其他窗口"
  static func presetUnsettled(_ count: Int) -> String { "还有 \(count) 个位置没有确定窗口" }
  static let presetReady = "回车把各个窗口放到它的位置"
  static let presetListHint = "↑↓ 选择布局　回车查看　⌫ 删除　esc 取消"
  static let presetPlaceHint = "↑↓ 经过窗口即选定　回车应用　esc 返回布局列表"
  static func presetDeleting(_ name: String) -> String { "回车删除「\(name)」，其他键返回" }
  static let presetBack = "返回"
  static let presetChanged = "有窗口已经移动、变化或关闭，没有做任何调整"
  static let presetFailed = "有窗口放不到布局的位置，所有窗口已恢复到调整前"
  static let presetNoScreen = "保存这个布局时的屏幕现在不在，没有做任何调整"
  static func presetSaved(_ name: String) -> String { "已保存布局「\(name)」" }
  static func presetDeleted(_ name: String) -> String { "已删除布局「\(name)」" }
  static let presetSection = "布局预设"
  static let presetSectionHint =
    "每个布局记住 2 到 3 个窗口的位置和它们各自的应用，只存在本机；不保存窗口标题、路径或内容。在启动器执行「保存布局」存下当前的位置，执行「布局预设」查看并应用。应用时，同一个应用有多扇窗口就逐个指定，找不到的应用可以改选其他窗口或取消，不猜、不乱动；有一扇放不到位就全部恢复。"
  static let presetEmpty = "还没有保存的布局"
  static let presetNoneHow = "在启动器执行「保存布局」，把窗口现在的位置存下来"
  static let presetNoneRow = "这里还没有布局"
  static let presetNoneKeys = "esc 取消"
  static let presetApplyHint = "回车应用，esc 返回列表；应用之前窗口不会移动"
  static let presetSaveConfirmHint = "回车保存，esc 取消"
  static let presetLookIn = "查看"
  static func presetSavedCount(_ count: Int) -> String { "已保存 \(count) 个布局" }
  static let presetNamePlaceholder = "如：写作"
  static let presetDeleteHint = "回车查看各个位置　⌫ 删除这个布局"
  static let presetSavedList = "已保存的布局"
  static let presetPlaces = "布局里的位置和各自的窗口"
  static let presetMissingShort = "没有找到"
  static let presetChooseShort = "请选择"
  static func presetSummary(_ name: String, _ applications: [String]) -> String {
    "布局「\(name)」：" + applications.joined(separator: "、")
  }
}
