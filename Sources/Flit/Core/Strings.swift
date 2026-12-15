enum Strings {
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
  static let permissionHint = "管理窗口和自动粘贴需要辅助功能权限。你随时可以在系统设置中更改授权。"
  static let systemSettings = "打开系统设置"
  static let storage = "本地存储"
  static let loading = "正在打开数据库…"
  static let ready = "数据库已就绪"
  static let failed = "无法打开本地数据库，已保留原数据。请检查磁盘空间和文件权限。"
}

extension Strings {
  static let launcher = "打开启动器"
  static let search = "搜索应用、快捷链接和命令"
  static let commands = "命令"
  static let run = "执行"
  static let empty = "没有找到匹配项"
  static let actions = "操作"
  static let conflict = "快捷键已被占用或无法注册"
  static let recording = "按下组合键，Esc 取消"
  static let clear = "清除"
  static let reset = "恢复默认"
  static let record = "录制"
  static let screen = "显示位置"
  static let screens = ["鼠标所在屏", "前台窗口所在屏", "主屏"]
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
  static let appActions = [
    "打开", "在 Finder 中显示", "显示包内容", "拷贝 Bundle ID", "拷贝路径", alias, "隐藏", "退出", "强制退出",
  ]
}
