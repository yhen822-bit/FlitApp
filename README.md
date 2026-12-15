# Flit

原生 macOS 键盘启动器，支持 macOS 14 及以上。当前开发进度见 [PROGRESS.md](PROGRESS.md)。

## 构建与运行

安装 Swift 6 Command Line Tools 后，在项目根目录执行以下命令。应用使用系统 SQLite，无运行时外部包依赖。单测目标引入官方 swift-testing 6.3.2，补足 Command Line Tools 缺少的 Testing 模块。首次构建需要联网解析依赖。

```sh
swift build
swift test
scripts/build-app.sh
open build/Flit.app
```

将生成的 Flit.app 拷贝到「应用程序」即可使用。更新前先从菜单栏退出旧版本。启动后查看菜单栏闪电图标，点击打开设置或退出。应用不显示 Dock 图标。

## 签名与权限

打包优先使用钥匙串中有效的开发签名，可通过 FLIT_SIGN_IDENTITY 指定。没有可用身份时使用 ad-hoc 签名，仅供本机使用。重新构建后可能需要在「系统设置 → 隐私与安全性 → 辅助功能」中重新勾选 Flit。窗口管理和模拟粘贴使用此权限。无需为基础启动功能授权。

## 验收

- T0 启动打包应用，确认仅出现菜单栏图标。打开设置，检查数据库状态与辅助功能授权，点击「打开系统设置」检查目标页面。关闭设置，确认应用继续运行。从菜单栏退出，确认图标消失。
