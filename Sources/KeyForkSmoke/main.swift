import Foundation
import KeyForkCore

var totalTests = 0
var failedTests = 0

@MainActor
func runTest(_ category: String, _ name: String, _ body: () throws -> Void) {
    totalTests += 1
    do {
        try body()
        print("  [PASS] [\(category)] \(name)")
    } catch {
        failedTests += 1
        fputs("  [FAIL] [\(category)] \(name): \(error)\n", stderr)
    }
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ msg: String = "") throws {
    if actual != expected {
        throw TestFailure(description: "\(msg) expected=\(expected) actual=\(actual)")
    }
}

func expectTrue(_ cond: Bool, _ msg: String) throws {
    if !cond {
        throw TestFailure(description: msg)
    }
}

func writePlist(_ dict: [String: Any], to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    try data.write(to: url)
}

print("=== 1. UNIT TESTS ===")

runTest("UNIT", "KeyModifiers conversions (Carbon / Cocoa / AX / Names)") {
    try expectEqual(KeyModifiers.fromCarbonFlags(256), [.command], "Carbon Cmd")
    try expectEqual(KeyModifiers.fromCarbonFlags(256 | 512 | 2048 | 4096), [.command, .shift, .option, .control], "Carbon all")
    try expectEqual(KeyModifiers.fromCocoaFlags(1 << 20), [.command], "Cocoa Cmd")
    try expectEqual(KeyModifiers.fromCocoaFlags((1 << 17) | (1 << 18) | (1 << 19) | (1 << 20)), [.shift, .control, .option, .command], "Cocoa all")
    try expectEqual(KeyModifiers.fromAXMenuModifiers(0), [.command], "AX 0")
    try expectEqual(KeyModifiers.fromAXMenuModifiers(1), [.command, .shift], "AX 1")
    try expectEqual(KeyModifiers.fromAXMenuModifiers(2), [.command, .option], "AX 2")
    try expectEqual(KeyModifiers.fromAXMenuModifiers(4), [.command, .control], "AX 4")
    try expectEqual(KeyModifiers.fromAXMenuModifiers(8), [], "AX 8 (no cmd)")
    try expectEqual(KeyModifiers.fromAXMenuModifiers(8 | 4), [.control], "AX Ctrl only")
    try expectEqual(KeyModifiers.fromNames(["cmd", "Option", "SHIFT"]), [.command, .option, .shift], "Names")
}

runTest("UNIT", "KeyCodeMap bidirectional mapping") {
    try expectEqual(KeyCodeMap.keyCode(for: "l"), 37, "L keycode")
    try expectEqual(KeyCodeMap.displayName(for: 37), "L", "L display")
    try expectEqual(KeyCodeMap.keyCode(for: "space"), 49, "Space keycode")
    try expectEqual(KeyCodeMap.displayName(for: 49), "Space", "Space display")
    try expectEqual(KeyCodeMap.keyCode(for: "↑"), 126, "Up arrow")
    try expectEqual(KeyCodeMap.keyCode(for: "unknown-key-xyz"), nil, "Unknown key")
}

runTest("UNIT", "GenericPlistHotkeyScanner parses KeyboardShortcuts_* (String & Data JSON)") {
    let dict: [String: Any] = [
        "KeyboardShortcuts_togglePopup": #"{"carbonKeyCode":37,"carbonModifiers":256}"#,
        "KeyboardShortcuts_quickSearch": #"{"carbonKeyCode":49,"carbonModifiers":2304}"#.data(using: .utf8)!,
        "KeyboardShortcuts_invalidNoMod": #"{"carbonKeyCode":37,"carbonModifiers":0}"#,
        "KeyboardShortcuts_invalidSentinel": #"{"carbonKeyCode":65535,"carbonModifiers":256}"#
    ]
    let found = GenericPlistHotkeyScanner.parse(plistDict: dict, bundleIdentifier: "com.test.ks", appName: "KSApp")
    try expectEqual(found.count, 2, "Valid KeyboardShortcuts count")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⌘L" && $0.actionTitle == "togglePopup" }, "⌘L togglePopup")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⌥⌘Space" && $0.actionTitle == "quickSearch" }, "⌥⌘Space quickSearch")
}

runTest("UNIT", "GenericPlistHotkeyScanner parses Magnet/Clipy/Easydict JSON & filters noise") {
    let dict: [String: Any] = [
        "historyKeyCombo": #"{"key":"l","doubledModifiers":false,"modifiers":256}"#.data(using: .utf8)!,
        "EZSnipShortcutKey_keyHolder": #"{"key":"s","doubledModifiers":false,"modifiers":2304}"#.data(using: .utf8)!,
        "doubleTapHotKey": #"{"key":"l","doubledModifiers":true,"modifiers":256}"#.data(using: .utf8)!,
        "clearHistoryKeyCombo": "null".data(using: .utf8)!,
        "kCPYMigrateNewKeyCombo": true,
        "unrelatedSetting": #"{"key":"a","modifiers":256}"#.data(using: .utf8)!
    ]
    let found = GenericPlistHotkeyScanner.parse(plistDict: dict, bundleIdentifier: "com.test.magnet", appName: "MagnetApp")
    try expectEqual(found.count, 2, "Valid Magnet count")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⌘L" && $0.actionTitle == "打开剪贴板历史" }, "Friendly Clipy name")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⌥⌘S" && $0.actionTitle == "Snip" }, "Humanized Easydict name")
}

runTest("UNIT", "GenericPlistHotkeyScanner parses MASShortcut / Dictionary formats") {
    let dict: [String: Any] = [
        "globalShortcut": ["keyCode": 9, "modifierFlags": (1 << 20) | (1 << 17)],
        "altHotKey": ["keyCode": 11, "modifiers": 256 | 2048]
    ]
    let found = GenericPlistHotkeyScanner.parse(plistDict: dict, bundleIdentifier: "com.test.mas", appName: "MASApp")
    try expectEqual(found.count, 2, "Valid MASShortcut count")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⇧⌘V" }, "⇧⌘V")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⌥⌘B" }, "⌥⌘B")
}

runTest("UNIT", "SymbolicHotKeyScanner parses enabled macOS shortcuts and ignores disabled/sentinel") {
    let plist: [String: Any] = [
        "AppleSymbolicHotKeys": [
            "60": ["enabled": true, "value": ["parameters": [32, 49, 262144]]],
            "64": ["enabled": true, "value": ["parameters": [65535, 49, 1048576]]],
            "65": ["enabled": false, "value": ["parameters": [65535, 49, 1572864]]],
            "99": ["enabled": true, "value": ["parameters": [65535, 65535, 1048576]]]
        ]
    ]
    let found = SymbolicHotKeyScanner.parse(plistDict: plist)
    try expectEqual(found.count, 2, "Enabled valid symbolic hotkeys")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⌃Space" && $0.actionTitle == "选择上一个输入源" }, "⌃Space")
    try expectTrue(found.contains { $0.keyCombo.displayString == "⌘Space" && $0.actionTitle.contains("Spotlight") }, "⌘Space")
}

runTest("UNIT", "AppTypeClassifier detects Electron bundle marker vs plain native app") {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("keyfork-cls-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let electronApp = tmp.appendingPathComponent("FakeElectron.app")
    try FileManager.default.createDirectory(
        at: electronApp.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
        withIntermediateDirectories: true
    )
    let nativeApp = tmp.appendingPathComponent("FakeNative.app")
    try FileManager.default.createDirectory(at: nativeApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)

    let classifier = AppTypeClassifier()
    try expectEqual(classifier.isRichWebOrEditor(bundleIdentifier: "com.fake.electron", appPath: electronApp.path), true, "Electron marker")
    try expectEqual(classifier.isRichWebOrEditor(bundleIdentifier: "com.fake.native", appPath: nativeApp.path), false, "Plain native app")
    try expectEqual(classifier.isRichWebOrEditor(bundleIdentifier: "com.mitchellh.ghostty", appPath: nil), true, "Known terminal")
    try expectEqual(classifier.isRichWebOrEditor(bundleIdentifier: "com.jetbrains.goland", appPath: nil), true, "Known JetBrains prefix")
}

runTest("UNIT", "KeybindingsFileScanner parses VS Code JSONC & skips removals/multi-chords") {
    let jsonc = """
    // Place your key bindings in this file
    [
        { "key": "cmd+l", "command": "workbench.action.chat.focus" },
        { "key": "cmd+k cmd+s", "command": "workbench.action.openGlobalKeybindings" },
        { "key": "cmd+b", "command": "-workbench.action.toggleSidebarVisibility" },
        { "key": "ctrl+shift+p", "command": "workbench.action.showCommands" }
    ]
    """
    let rules = KeybindingsFileScanner.parseVSCodeJSONC(jsonc, bundleIdentifier: "com.microsoft.VSCode", appName: "VS Code")
    try expectEqual(rules.count, 2, "Should parse 2 single-chord active bindings")
    try expectTrue(rules.contains { $0.key == "l" && $0.actionTitle == "workbench.action.chat.focus" }, "cmd+l")
    try expectTrue(rules.contains { $0.key == "p" && $0.modifiers == ["ctrl", "shift"] }, "ctrl+shift+p")
}

runTest("UNIT", "Three-layer ConflictEngine: zero-rule Electron inquiry, native silent passthrough, Spotlight non-interference, double-tap escape") {
    let clipy = ClipyScanner.parse(plistDict: [
        "historyKeyCombo": #"{"key":"l","doubledModifiers":false,"modifiers":256}"#.data(using: .utf8)!
    ])
    let spotlight = SymbolicHotKeyScanner.parse(plistDict: [
        "AppleSymbolicHotKeys": ["64": ["enabled": true, "value": ["parameters": [65535, 49, 1048576]]]]
    ])
    // ZERO custom rules!
    let engine = ConflictEngine(customRules: [], remembered: [:], globalCandidates: clipy + spotlight)

    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    let cmdSpace = KeyCombo(keyCode: 49, modifiers: .command)

    let electronApp = FrontmostAppContext(pid: 100, appName: "ElectronApp", bundleIdentifier: "com.test.electron", isRichWebOrEditor: true)
    let nativeApp = FrontmostAppContext(pid: 200, appName: "Preview", bundleIdentifier: "com.apple.Preview", isRichWebOrEditor: false)

    // Layer 2: Electron + Clipy Cmd+L -> automatic conflict inquiry even with 0 rules
    guard case .conflict(let list) = engine.resolve(combo: cmdL, frontmost: electronApp) else {
        throw TestFailure(description: "Expected Layer 2 conflict for Electron app")
    }
    try expectEqual(list.count, 2, "Electron adaptive + Clipy")
    try expectEqual(list[0].source, .adaptiveFrontmost, "Adaptive frontmost source")

    // Layer 2 safety: Electron + macOS Spotlight Cmd+Space -> MUST NOT spam popup
    try expectEqual(engine.resolve(combo: cmdSpace, frontmost: electronApp), .passthrough, "Spotlight should not trigger Layer 2")

    // Native app + Clipy Cmd+L (single tap, no menu) -> silent passthrough (zero disturbance)
    try expectEqual(engine.resolve(combo: cmdL, frontmost: nativeApp), .passthrough, "Native app single tap passthrough")

    // Layer 3: Native app + Clipy Cmd+L (double-tap forceAdaptive) -> opens chooser!
    guard case .conflict(let escaped) = engine.resolve(combo: cmdL, frontmost: nativeApp, forceAdaptive: true) else {
        throw TestFailure(description: "Expected Layer 3 forceAdaptive conflict on double-tap")
    }
    try expectEqual(escaped.count, 2, "Native double-tap adaptive + Clipy")

    // Remember Layer 3 choice -> future SINGLE taps in native app now autoDispatch!
    engine.remember(choice: RememberedChoice(
        frontmostBundleId: nativeApp.bundleIdentifier,
        comboID: cmdL.canonicalID,
        preferredCandidateID: escaped[0].id,
        preferredAppName: escaped[0].appName,
        comboDisplay: cmdL.displayString
    ))
    guard case .autoDispatch(let autoChosen) = engine.resolve(combo: cmdL, frontmost: nativeApp) else {
        throw TestFailure(description: "Expected single-tap autoDispatch after remembering Layer 3 choice")
    }
    try expectEqual(autoChosen.bundleIdentifier, nativeApp.bundleIdentifier, "Remembered native app")

    // Double-tap while already remembered -> re-opens chooser so user can change mind
    guard case .conflict = engine.resolve(combo: cmdL, frontmost: nativeApp, forceAdaptive: true) else {
        throw TestFailure(description: "Expected double-tap to re-open chooser even when remembered")
    }
}

print("\n=== 2. INTEGRATION TESTS ===")

runTest("INTEGRATION", "Cross-directory plist scan (Preferences + Sandboxed Containers + System) & exclusions") {
    let tmpHome = FileManager.default.temporaryDirectory.appendingPathComponent("keyfork-int-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmpHome) }

    try writePlist([
        "historyKeyCombo": #"{"key":"l","doubledModifiers":false,"modifiers":256}"#.data(using: .utf8)!
    ], to: tmpHome.appendingPathComponent("Library/Preferences/com.clipy-app.Clipy.plist"))

    try writePlist([
        "KeyboardShortcuts_popup": #"{"carbonKeyCode":37,"carbonModifiers":256}"#
    ], to: tmpHome.appendingPathComponent("Library/Preferences/org.p0deje.Maccy.plist"))

    try writePlist([
        "launchHotKey": ["keyCode": 37, "modifierFlags": 1 << 20]
    ], to: tmpHome.appendingPathComponent("Library/Containers/com.sandbox.Tool/Data/Library/Preferences/com.sandbox.Tool.plist"))

    try writePlist([
        "ignoredHotKey": ["keyCode": 37, "modifierFlags": 1 << 20]
    ], to: tmpHome.appendingPathComponent("Library/Preferences/com.hapi666.KeyFork.plist"))

    try writePlist([
        "AppleSymbolicHotKeys": [
            "64": ["enabled": true, "value": ["parameters": [65535, 49, 1048576]]]
        ]
    ], to: tmpHome.appendingPathComponent("Library/Preferences/com.apple.symbolichotkeys.plist"))

    let running = [
        RunningAppDescriptor(bundleIdentifier: "com.clipy-app.Clipy", appName: "Clipy"),
        RunningAppDescriptor(bundleIdentifier: "org.p0deje.Maccy", appName: "Maccy"),
        RunningAppDescriptor(bundleIdentifier: "com.sandbox.Tool", appName: "SandboxTool"),
        RunningAppDescriptor(bundleIdentifier: "com.hapi666.KeyFork", appName: "KeyFork"),
        RunningAppDescriptor(bundleIdentifier: "com.apple.Finder", appName: "Finder")
    ]

    let scanned = GenericPlistHotkeyScanner.scanApps(running, homeDirectory: tmpHome)
    let sys = SymbolicHotKeyScanner.scanLive(homeDirectory: tmpHome)

    try expectEqual(scanned.count, 3, "Should find Clipy + Maccy + SandboxTool and exclude KeyFork & Apple")
    try expectEqual(sys.count, 1, "Should find Spotlight symbolic hotkey")

    // Zero manual rules + Electron frontmost app -> 4-way conflict
    let engine = ConflictEngine(customRules: [], remembered: [:], globalCandidates: scanned + sys)
    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    let dsh = FrontmostAppContext(pid: 777, appName: "DeepSeek Harness", bundleIdentifier: "com.deepseek.dsh", isRichWebOrEditor: true)
    guard case .conflict(let candidates) = engine.resolve(combo: cmdL, frontmost: dsh) else {
        throw TestFailure(description: "Expected 4-way conflict")
    }
    try expectEqual(candidates.count, 4, "DSH + 3 background tools")
    try expectEqual(candidates[0].bundleIdentifier, "com.deepseek.dsh", "Frontmost app should be first")
}

runTest("INTEGRATION", "Zero-config ConfigStore (0700/0600) + remember persistence across restart + AXMenu conflict") {
    let tmpCfg = FileManager.default.temporaryDirectory.appendingPathComponent("keyfork-cfg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmpCfg) }

    let store1 = ConfigStore(configDir: tmpCfg)
    try expectEqual(store1.loadRules().count, 0, "Default rules should be empty (zero-config)")
    let dirAttrs = try FileManager.default.attributesOfItem(atPath: tmpCfg.path)
    let fileAttrs = try FileManager.default.attributesOfItem(atPath: store1.rulesFile.path)
    try expectEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700, "Config dir 0700")
    try expectEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600, "rules.json 0600")

    let clipy = ClipyScanner.parse(plistDict: [
        "historyKeyCombo": #"{"key":"l","doubledModifiers":false,"modifiers":256}"#.data(using: .utf8)!
    ])
    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    let customApp = FrontmostAppContext(pid: 888, appName: "Obsidian", bundleIdentifier: "md.obsidian", isRichWebOrEditor: false)
    let axMenu = [
        ShortcutCandidate(
            id: "md.obsidian:menu:\(cmdL.canonicalID)",
            appName: "Obsidian",
            bundleIdentifier: "md.obsidian",
            actionTitle: "Quick Switcher",
            keyCombo: cmdL,
            source: .frontmostMenu,
            dispatch: .frontmostPid(pid: 888)
        )
    ]

    let engine1 = ConflictEngine(customRules: store1.loadRules(), remembered: store1.loadRemembered(), globalCandidates: clipy)
    guard case .conflict(let list) = engine1.resolve(combo: cmdL, frontmost: customApp, frontmostMenuItems: axMenu) else {
        throw TestFailure(description: "Expected AXMenu vs Clipy conflict")
    }
    try expectEqual(list.count, 2, "Obsidian AXMenu + Clipy")

    let choice = RememberedChoice(
        frontmostBundleId: customApp.bundleIdentifier,
        comboID: cmdL.canonicalID,
        preferredCandidateID: list[0].id,
        preferredAppName: list[0].appName,
        comboDisplay: cmdL.displayString
    )
    engine1.remember(choice: choice)
    store1.saveRemembered([choice.lookupKey: choice])

    let store2 = ConfigStore(configDir: tmpCfg)
    let engine2 = ConflictEngine(customRules: store2.loadRules(), remembered: store2.loadRemembered(), globalCandidates: clipy)
    guard case .autoDispatch(let autoChosen) = engine2.resolve(combo: cmdL, frontmost: customApp, frontmostMenuItems: axMenu) else {
        throw TestFailure(description: "Expected remembered autoDispatch after restart")
    }
    try expectEqual(autoChosen.bundleIdentifier, "md.obsidian", "Should remember Obsidian after restart")
}

print("\n=== 3. LIVE MACHINE SMOKE TESTS ===")

runTest("SMOKE", "Live zero-config detection: DeepSeek Harness auto-classified as Electron, Finder as Native, Clipy ⌘L auto-conflict") {
    let dshPath = "/Applications/DeepSeek Harness.app"
    let finderPath = "/System/Library/CoreServices/Finder.app"

    let classifier = AppTypeClassifier()
    let dshIsRich = classifier.isRichWebOrEditor(bundleIdentifier: "com.deepseek.dsh", appPath: dshPath)
    let finderIsRich = classifier.isRichWebOrEditor(bundleIdentifier: "com.apple.finder", appPath: finderPath)
    print("    -> Live AppTypeClassifier: DeepSeek Harness rich=\(dshIsRich), Finder rich=\(finderIsRich)")
    try expectEqual(dshIsRich, true, "DeepSeek Harness.app must be auto-detected as Electron/rich client")
    try expectEqual(finderIsRich, false, "Finder.app must be classified as standard native app")

    let liveApps = GenericPlistHotkeyScanner.scanLiveRunningApps()
    let liveSys = SymbolicHotKeyScanner.scanLive()
    print("    -> Live running-app hotkeys: \(liveApps.count), system hotkeys: \(liveSys.count)")
    try expectTrue(liveApps.contains { $0.bundleIdentifier == "com.clipy-app.Clipy" && $0.keyCombo.displayString == "⌘L" },
                   "Live scan should adaptively discover Clipy ⌘L")

    // With ZERO manual rules, DeepSeek Harness + Cmd+L must conflict, Finder + Cmd+L must passthrough!
    let engine = ConflictEngine(customRules: [], remembered: [:], globalCandidates: liveApps + liveSys)
    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    let dshCtx = FrontmostAppContext(pid: 1, appName: "DeepSeek Harness", bundleIdentifier: "com.deepseek.dsh", appPath: dshPath)
    let finderCtx = FrontmostAppContext(pid: 2, appName: "Finder", bundleIdentifier: "com.apple.finder", appPath: finderPath)

    guard case .conflict(let dshList) = engine.resolve(combo: cmdL, frontmost: dshCtx) else {
        throw TestFailure(description: "Zero-config DSH + Clipy ⌘L must resolve as conflict")
    }
    try expectEqual(dshList.count, 2, "Zero-config DSH vs Clipy count")
    try expectEqual(engine.resolve(combo: cmdL, frontmost: finderCtx), .passthrough, "Zero-config Finder must passthrough silently")
}

print("\nSUMMARY: \(totalTests - failedTests)/\(totalTests) passed")
if failedTests > 0 {
    exit(1)
}
