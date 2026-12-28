# KeyFork

macOS 零配置快捷键冲突拦截与定向分流菜单栏工具（Swift + SwiftUI + `CGEventTap`）。

## 三层无感智能分流（无需手工维护配置文件）

1. **全自动静态发现**：
   - **前台原生应用**：通过 Accessibility（`AXMenuBar`）实时扫描当前应用菜单栏快捷键。
   - **后台全局工具**：自动遍历所有运行中的应用（含标准 Preferences 与沙箱 Containers），按结构特征自适应识别 `KeyboardShortcuts`、`Magnet`/`Clipy`/`Easydict`、`MASShortcut` 三大主流热键库格式，并扫描 `com.apple.symbolichotkeys` 系统快捷键。
   - **开发工具**：自动读取 VS Code / Cursor 的 `keybindings.json`。
2. **Electron / 浏览器 / 终端 / IDE 自动识别**：
   - 自动检测前台应用是否基于 Electron / Chromium / 终端 / IDE（按 Bundle ID 缓存）；在普通原生应用（如 Finder）中无冲突绝不打扰，在 Electron / 网页类应用（如 DeepSeek Harness）中首次按下后台全局热键时自动弹出选择浮层，按 `R` 勾选记住后以后永久静默分流。
3. **400ms 连按万能逃生手势**：
   - 任何漏网应用（或想修改已记住的分流选择），直接快速连按两下该快捷键即可当场唤出选择浮层并重新记忆，全程无需打开设置或编辑任何 JSON。

## 安装

### 方式一：从 GitHub Release 下载（推荐）

1. 前往 [Releases](https://github.com/hapi666/KeyFork/releases/latest) 下载 `KeyFork-0.3.0-macos-arm64.zip` 并解压。
2. 将 `KeyFork.app` 拖入 `/Applications`（应用程序）。
3. 首次打开如遇未签名拦截，执行：
   ```bash
   xattr -cr /Applications/KeyFork.app
   ```
4. 启动 `KeyFork.app`，在 **系统设置 → 隐私与安全性** 中为 `KeyFork` 开启 **辅助功能** 与 **输入监控**。

### 方式二：从源码构建与测试

```bash
swift run KeyForkSmoke          # 运行单元测试 + 集成测试 + 本机冒烟测试
chmod +x scripts/build-app.sh
./scripts/build-app.sh
cp -R build/KeyFork.app /Applications/
open /Applications/KeyFork.app
```
