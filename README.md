# KeyFork

macOS 快捷键冲突拦截与定向分流菜单栏工具（Swift + SwiftUI + `CGEventTap`）。

当某个快捷键同时命中**当前前台应用**和**后台全局热键工具**（例如 DeepSeek Harness 的 `⌘L` 聚焦输入框 vs Clipy 的 `⌘L` 剪贴板历史）时，KeyFork 会拦截按键并弹出轻量毛玻璃选择浮层，让你用 `1`/`2` 或 `↑↓ + ↵` 选择要触发哪个软件，并支持按前台应用记住选择、自动静默分流。

## 安装

### 方式一：从 GitHub Release 下载（推荐）

1. 前往 [Releases](https://github.com/hapi666/KeyFork/releases/latest) 下载 `KeyFork-0.1.0-macos-arm64.zip` 并解压。
2. 将 `KeyFork.app` 拖入 `/Applications`（应用程序）。
3. 首次打开如遇未签名拦截，执行：
   ```bash
   xattr -cr /Applications/KeyFork.app
   ```
4. 启动 `KeyFork.app`，在 **系统设置 → 隐私与安全性 → 辅助功能** 中勾选 `KeyFork`（约 2 秒内自动激活监听，无需重启）。

### 方式二：从源码构建

```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
cp -R build/KeyFork.app /Applications/
open /Applications/KeyFork.app
```

## 自定义规则

配置文件位于 `~/.config/keyfork/rules.json`（首次运行自动生成，已内置 DeepSeek Harness / Chrome / Safari 的 `⌘L` 规则），可直接通过菜单栏 **编辑自定义规则 (rules.json)…** 添加任意 Electron/网页内自定义快捷键。
