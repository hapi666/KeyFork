import AppKit
import ApplicationServices
import KeyForkCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = ConfigStore()
    private lazy var engine = ConflictEngine(
        customRules: store.loadRules(),
        remembered: store.loadRemembered()
    )
    private lazy var tapManager = EventTapManager(engine: engine)
    private let chooser = ChooserPanelController()

    private var statusItem: NSStatusItem?
    private var isPaused = false
    private var permissionPollTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        refreshGlobalScanners()
        bindTapCallbacks()
        observeWorkspace()
        attemptStartTap(promptIfNeeded: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionPollTimer?.invalidate()
        tapManager.stop()
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "KeyFork")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.statusItem = item
    }

    private func bindTapCallbacks() {
        tapManager.onConflict = { [weak self] combo, frontContext, candidates in
            guard let self else { return }
            self.chooser.show(
                combo: combo,
                frontmostAppName: frontContext?.appName ?? "",
                candidates: candidates,
                onSelect: { [weak self] chosen, remember in
                    guard let self else { return }
                    self.tapManager.setChooserOpen(false)
                    if remember, let front = frontContext {
                        let choice = RememberedChoice(
                            frontmostBundleId: front.bundleIdentifier,
                            comboID: combo.canonicalID,
                            preferredCandidateID: chosen.id,
                            preferredAppName: chosen.appName,
                            comboDisplay: combo.displayString
                        )
                        self.engine.remember(choice: choice)
                        self.persistRemembered()
                    }
                    // Brief delay so HUD finishes ordering out before dispatching
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                        EventTapManager.dispatch(candidate: chosen)
                    }
                },
                onCancel: { [weak self] in
                    self?.tapManager.setChooserOpen(false)
                }
            )
        }

        tapManager.onChooserKey = { [weak self] action in
            self?.chooser.handleKeyAction(action)
        }
    }

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in
                self?.warmFrontmostMenuCache(for: app)
            }
        }
        nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshGlobalScanners()
            }
        }
        nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshGlobalScanners()
            }
        }

        if let current = NSWorkspace.shared.frontmostApplication {
            warmFrontmostMenuCache(for: current)
        }
    }

    private func warmFrontmostMenuCache(for app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier else { return }
        let pid = app.processIdentifier
        let name = app.localizedName ?? bundleID
        let path = app.bundleURL?.path
        let engine = self.engine

        DispatchQueue.global(qos: .userInitiated).async {
            let items = FrontmostMenuScanner.scan(
                pid: pid,
                appName: name,
                bundleIdentifier: bundleID,
                appPath: path
            )
            engine.cacheFrontmostMenu(pid: pid, items: items)
        }
    }

    private func refreshGlobalScanners() {
        let runningHotkeys = GenericPlistHotkeyScanner.scanLiveRunningApps()
        let systemHotkeys = SymbolicHotKeyScanner.scanLive()
        let autoEditorRules = KeybindingsFileScanner.scanLive()
        let userRules = store.loadRules()
        engine.updateCustomRules(userRules + autoEditorRules)
        engine.setGlobalCandidates(runningHotkeys + systemHotkeys)
    }

    private func attemptStartTap(promptIfNeeded: Bool) {
        if promptIfNeeded && !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }

        if tapManager.start() {
            permissionPollTimer?.invalidate()
            permissionPollTimer = nil
            updateStatusIcon(active: !isPaused)
        } else {
            updateStatusIcon(active: false)
            startPermissionPolling()
        }
    }

    private func startPermissionPolling() {
        guard permissionPollTimer == nil else { return }
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if AXIsProcessTrusted() && self.tapManager.start() {
                    self.permissionPollTimer?.invalidate()
                    self.permissionPollTimer = nil
                    self.updateStatusIcon(active: !self.isPaused)
                    if let current = NSWorkspace.shared.frontmostApplication {
                        self.warmFrontmostMenuCache(for: current)
                    }
                }
            }
        }
    }

    private func updateStatusIcon(active: Bool) {
        guard let button = statusItem?.button else { return }
        button.alphaValue = active ? 1.0 : 0.45
    }

    private func persistRemembered() {
        var map: [String: RememberedChoice] = [:]
        for item in engine.allRemembered() {
            map[item.lookupKey] = item
        }
        store.saveRemembered(map)
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let trusted = AXIsProcessTrusted()
        let tapActive = tapManager.isRunning

        let statusTitle: String
        if !trusted {
            statusTitle = "状态：等待「辅助功能」权限"
        } else if isPaused {
            statusTitle = "状态：已暂停"
        } else if tapActive {
            statusTitle = "状态：运行中 · \(tapManager.activeLayer.rawValue)"
        } else {
            statusTitle = "状态：未启动（请授予辅助功能/输入监控权限）"
        }
        let statusRow = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        menu.addItem(statusRow)

        if !trusted || !tapActive {
            let grant = NSMenuItem(title: "打开「系统设置 → 辅助功能」…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
        }
        if !tapActive || tapManager.activeLayer != .hid {
            let listen = NSMenuItem(title: "打开「系统设置 → 输入监控」…", action: #selector(openInputMonitoringSettings), keyEquivalent: "")
            listen.target = self
            menu.addItem(listen)
        }

        menu.addItem(.separator())

        // Global hotkeys discovered (split app hotkeys vs system hotkeys)
        let globals = engine.allGlobalCandidates()
        let appHotkeys = globals.filter { $0.source != .systemHotkey }
            .sorted { ($0.appName, $0.keyCombo.displayString) < ($1.appName, $1.keyCombo.displayString) }
        let sysHotkeys = globals.filter { $0.source == .systemHotkey }
            .sorted { $0.keyCombo.displayString < $1.keyCombo.displayString }

        let header = NSMenuItem(title: "已自动发现的后台应用热键 (\(appHotkeys.count))", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if appHotkeys.isEmpty {
            let none = NSMenuItem(title: "  无（未在运行中应用发现全局热键）", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            for g in appHotkeys.prefix(12) {
                let row = NSMenuItem(
                    title: "  \(g.keyCombo.displayString)  \(g.appName) — \(g.actionTitle)",
                    action: nil,
                    keyEquivalent: ""
                )
                row.isEnabled = false
                menu.addItem(row)
            }
            if appHotkeys.count > 12 {
                let moreItem = NSMenuItem(title: "  还有 \(appHotkeys.count - 12) 条…", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for g in appHotkeys.dropFirst(12) {
                    let row = NSMenuItem(title: "\(g.keyCombo.displayString)  \(g.appName) — \(g.actionTitle)", action: nil, keyEquivalent: "")
                    row.isEnabled = false
                    sub.addItem(row)
                }
                moreItem.submenu = sub
                menu.addItem(moreItem)
            }
        }

        if !sysHotkeys.isEmpty {
            let sysParent = NSMenuItem(title: "macOS 系统快捷键 (\(sysHotkeys.count))", action: nil, keyEquivalent: "")
            let sysMenu = NSMenu()
            for s in sysHotkeys {
                let row = NSMenuItem(title: "\(s.keyCombo.displayString)  \(s.actionTitle)", action: nil, keyEquivalent: "")
                row.isEnabled = false
                sysMenu.addItem(row)
            }
            sysParent.submenu = sysMenu
            menu.addItem(sysParent)
        }

        // Remembered choices
        let remembered = engine.allRemembered()
        if !remembered.isEmpty {
            menu.addItem(.separator())
            let remHeader = NSMenuItem(title: "已记住的自动分流（点击清除）", action: nil, keyEquivalent: "")
            remHeader.isEnabled = false
            menu.addItem(remHeader)
            for item in remembered {
                let row = NSMenuItem(
                    title: "  \(item.comboDisplay) @ \(item.frontmostBundleId) → \(item.preferredAppName)",
                    action: #selector(clearRememberedItem(_:)),
                    keyEquivalent: ""
                )
                row.target = self
                row.representedObject = item.lookupKey
                menu.addItem(row)
            }
        }

        menu.addItem(.separator())

        let toggleItem = NSMenuItem(
            title: isPaused ? "恢复监听" : "暂停监听",
            action: #selector(togglePause),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let rescanItem = NSMenuItem(title: "重新扫描热键与规则", action: #selector(rescan), keyEquivalent: "r")
        rescanItem.target = self
        menu.addItem(rescanItem)

        let openRulesItem = NSMenuItem(title: "编辑自定义规则 (rules.json)…", action: #selector(openRulesFile), keyEquivalent: "")
        openRulesItem.target = self
        menu.addItem(openRulesItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 KeyFork", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        attemptStartTap(promptIfNeeded: false)
    }

    @objc private func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
        attemptStartTap(promptIfNeeded: false)
    }

    @objc private func togglePause() {
        isPaused.toggle()
        tapManager.setPaused(isPaused)
        updateStatusIcon(active: tapManager.isRunning)
    }

    @objc private func rescan() {
        engine.clearMenuCache()
        refreshGlobalScanners()
        if let current = NSWorkspace.shared.frontmostApplication {
            warmFrontmostMenuCache(for: current)
        }
        attemptStartTap(promptIfNeeded: false)
    }

    @objc private func openRulesFile() {
        NSWorkspace.shared.open(store.rulesFile)
    }

    @objc private func clearRememberedItem(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        engine.removeRemembered(key: key)
        persistRemembered()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
