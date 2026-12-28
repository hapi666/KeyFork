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
        "globalShortcut": ["keyCode": 9, "modifierFlags": (1 << 20) | (1 << 17)], // ⇧⌘V
        "altHotKey": ["keyCode": 11, "modifiers": 256 | 2048]                   // ⌥⌘B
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

    // Verify 4-way conflict in DSH for Cmd+L (DSH + Clipy + Maccy + SandboxTool)
    let engine = ConflictEngine(customRules: ConfigStore.defaultRules, remembered: [:], globalCandidates: scanned + sys)
    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    let dsh = FrontmostAppContext(pid: 777, appName: "DeepSeek Harness", bundleIdentifier: "com.deepseek.dsh")
    guard case .conflict(let candidates) = engine.resolve(combo: cmdL, frontmost: dsh) else {
        throw TestFailure(description: "Expected 4-way conflict")
    }
    try expectEqual(candidates.count, 4, "DSH + 3 background tools")
    try expectEqual(candidates[0].bundleIdentifier, "com.deepseek.dsh", "Frontmost app should be first")
}

runTest("INTEGRATION", "ConfigStore permissions (0700/0600) + remember persistence across restart + AXMenu conflict") {
    let tmpCfg = FileManager.default.temporaryDirectory.appendingPathComponent("keyfork-cfg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmpCfg) }

    let store1 = ConfigStore(configDir: tmpCfg)
    let dirAttrs = try FileManager.default.attributesOfItem(atPath: tmpCfg.path)
    let fileAttrs = try FileManager.default.attributesOfItem(atPath: store1.rulesFile.path)
    try expectEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700, "Config dir 0700")
    try expectEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600, "rules.json 0600")

    let clipy = ClipyScanner.parse(plistDict: [
        "historyKeyCombo": #"{"key":"l","doubledModifiers":false,"modifiers":256}"#.data(using: .utf8)!
    ])
    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    let customApp = FrontmostAppContext(pid: 888, appName: "Obsidian", bundleIdentifier: "md.obsidian")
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

    // Remember Obsidian and persist to disk
    let choice = RememberedChoice(
        frontmostBundleId: customApp.bundleIdentifier,
        comboID: cmdL.canonicalID,
        preferredCandidateID: list[0].id,
        preferredAppName: list[0].appName,
        comboDisplay: cmdL.displayString
    )
    engine1.remember(choice: choice)
    store1.saveRemembered([choice.lookupKey: choice])

    let remAttrs = try FileManager.default.attributesOfItem(atPath: store1.rememberedFile.path)
    try expectEqual((remAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600, "remembered.json 0600")

    // Simulate app restart with fresh ConfigStore + ConflictEngine
    let store2 = ConfigStore(configDir: tmpCfg)
    let engine2 = ConflictEngine(customRules: store2.loadRules(), remembered: store2.loadRemembered(), globalCandidates: clipy)
    guard case .autoDispatch(let autoChosen) = engine2.resolve(combo: cmdL, frontmost: customApp, frontmostMenuItems: axMenu) else {
        throw TestFailure(description: "Expected remembered autoDispatch after restart")
    }
    try expectEqual(autoChosen.bundleIdentifier, "md.obsidian", "Should remember Obsidian after restart")

    // Unrelated app still passes through cleanly
    let finder = FrontmostAppContext(pid: 99, appName: "Finder", bundleIdentifier: "com.apple.finder")
    try expectEqual(engine2.resolve(combo: cmdL, frontmost: finder), .passthrough, "Finder passthrough")
}

print("\n=== 3. LIVE MACHINE SMOKE TESTS ===")

runTest("SMOKE", "Live scan of all running apps & system symbolic hotkeys on this Mac") {
    let liveApps = GenericPlistHotkeyScanner.scanLiveRunningApps()
    let liveSys = SymbolicHotKeyScanner.scanLive()
    print("    -> Discovered \(liveApps.count) running-app hotkeys:")
    for item in liveApps {
        print("       \(item.keyCombo.displayString) | \(item.appName) (\(item.bundleIdentifier)) — \(item.actionTitle)")
    }
    print("    -> Discovered \(liveSys.count) macOS system hotkeys:")
    for item in liveSys {
        print("       \(item.keyCombo.displayString) | \(item.actionTitle)")
    }
    try expectTrue(liveApps.contains { $0.bundleIdentifier == "com.clipy-app.Clipy" && $0.keyCombo.displayString == "⌘L" },
                   "Live scan should adaptively discover Clipy ⌘L")
    try expectTrue(!liveSys.isEmpty, "Live scan should discover enabled macOS symbolic hotkeys")

    let engine = ConflictEngine(customRules: ConfigStore.defaultRules, remembered: [:], globalCandidates: liveApps + liveSys)
    let dsh = FrontmostAppContext(pid: 1, appName: "DeepSeek Harness", bundleIdentifier: "com.deepseek.dsh")
    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    guard case .conflict(let list) = engine.resolve(combo: cmdL, frontmost: dsh) else {
        throw TestFailure(description: "Live DSH + Clipy ⌘L should resolve as conflict")
    }
    try expectEqual(list.count, 2, "Live DSH vs Clipy conflict count")
}

print("\nSUMMARY: \(totalTests - failedTests)/\(totalTests) passed")
if failedTests > 0 {
    exit(1)
}
