import Foundation
import AppKit
import ApplicationServices

public struct RunningAppDescriptor: Sendable, Equatable {
    public let bundleIdentifier: String
    public let appName: String
    public let appPath: String?

    public init(bundleIdentifier: String, appName: String, appPath: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.appPath = appPath
    }
}

/// Adaptive, library-signature-based global hotkey scanner for running macOS apps.
/// Automatically discovers hotkeys without per-app hardcoding across the three dominant macOS hotkey libraries:
/// 1. Sindre Sorhus `KeyboardShortcuts` (`{"carbonKeyCode": Int, "carbonModifiers": Int}`)
/// 2. `Magnet` / `Sauce` / `Clipy` / `Easydict` (`{"key": String, "modifiers": CarbonInt, "doubledModifiers"?: Bool}`)
/// 3. `MASShortcut` / `ShortcutRecorder` / generic dictionaries (`{"keyCode": Int, "modifierFlags": CocoaInt}` or `{"keyCode": Int, "modifiers": CarbonInt}`)
public enum GenericPlistHotkeyScanner {
    private static let friendlyActionNames: [String: String] = [
        "historyKeyCombo": "打开剪贴板历史",
        "mainKeyCombo": "打开 Clipy 主菜单",
        "snippetKeyCombo": "打开代码片段菜单",
        "clearHistoryKeyCombo": "清空剪贴板历史",
        "editSnippetsKeyCombo": "编辑代码片段"
    ]

    private struct KeyboardShortcutsBlob: Decodable {
        let carbonKeyCode: Int
        let carbonModifiers: Int
    }

    private struct MagnetKeyComboBlob: Decodable {
        let key: String
        let modifiers: Int
        let doubledModifiers: Bool?
    }

    private struct GenericCodeBlob: Decodable {
        let keyCode: Int
        let modifierFlags: Int?
        let modifiers: Int?
    }

    /// Parses any plist dictionary for an application and extracts all recognizable global hotkeys.
    public static func parse(
        plistDict: [String: Any],
        bundleIdentifier: String,
        appName: String,
        appPath: String? = nil
    ) -> [ShortcutCandidate] {
        var results: [ShortcutCandidate] = []
        var seenCombos: Set<KeyCombo> = []

        // Sort keys deterministically so results are stable across runs
        for key in plistDict.keys.sorted() {
            guard isLikelyHotkeyKey(key) else { continue }
            guard let value = plistDict[key],
                  let combo = extractCombo(from: value) else { continue }
            guard seenCombos.insert(combo).inserted else { continue }

            let title = friendlyActionNames[key] ?? humanizeActionName(from: key)
            results.append(
                ShortcutCandidate(
                    id: "\(bundleIdentifier):\(key):\(combo.canonicalID)",
                    appName: appName,
                    bundleIdentifier: bundleIdentifier,
                    actionTitle: title,
                    keyCombo: combo,
                    source: .plistGlobal,
                    dispatch: .globalPassthrough,
                    appPath: appPath
                )
            )
        }
        return results
    }

    /// Scans all provided running apps by checking both standard Preferences and sandboxed Containers paths.
    public static func scanApps(
        _ apps: [RunningAppDescriptor],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        excludedBundleIDs: Set<String> = ["com.hapi666.KeyFork"]
    ) -> [ShortcutCandidate] {
        var all: [ShortcutCandidate] = []
        var visitedBundles: Set<String> = []

        for app in apps {
            let bid = app.bundleIdentifier
            guard !bid.isEmpty,
                  !bid.hasPrefix("com.apple."),
                  !excludedBundleIDs.contains(bid),
                  visitedBundles.insert(bid).inserted else {
                continue
            }

            guard let dict = loadPlistDict(bundleIdentifier: bid, homeDirectory: homeDirectory) else {
                continue
            }
            let found = parse(
                plistDict: dict,
                bundleIdentifier: bid,
                appName: app.appName,
                appPath: app.appPath
            )
            all.append(contentsOf: found)
        }
        return all
    }

    /// Convenience live scan over currently running NSWorkspace applications.
    public static func scanLiveRunningApps() -> [ShortcutCandidate] {
        let descriptors: [RunningAppDescriptor] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bid = app.bundleIdentifier else { return nil }
            return RunningAppDescriptor(
                bundleIdentifier: bid,
                appName: app.localizedName ?? bid,
                appPath: app.bundleURL?.path
            )
        }
        return scanApps(descriptors)
    }

    private static func loadPlistDict(bundleIdentifier: String, homeDirectory: URL) -> [String: Any]? {
        let candidates = [
            homeDirectory.appendingPathComponent("Library/Preferences/\(bundleIdentifier).plist"),
            homeDirectory.appendingPathComponent("Library/Containers/\(bundleIdentifier)/Data/Library/Preferences/\(bundleIdentifier).plist")
        ]
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
               let dict = obj as? [String: Any] {
                return dict
            }
        }
        return nil
    }

    private static func isLikelyHotkeyKey(_ key: String) -> Bool {
        if key.hasPrefix("KeyboardShortcuts_") { return true }
        let lower = key.lowercased()
        // Exclude migration booleans and unrelated settings
        if lower.contains("migrate") || lower.contains("enable") || lower.contains("show") {
            return false
        }
        return lower.contains("shortcut") || lower.contains("hotkey") || lower.contains("keycombo")
    }

    private static func extractCombo(from rawValue: Any) -> KeyCombo? {
        if let data = rawValue as? Data {
            return decodeJSONCombo(from: data)
        }
        if let str = rawValue as? String, str.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"),
           let data = str.data(using: .utf8) {
            return decodeJSONCombo(from: data)
        }
        if let dict = rawValue as? [String: Any] {
            return decodeDictionaryCombo(from: dict)
        }
        return nil
    }

    private static func decodeJSONCombo(from data: Data) -> KeyCombo? {
        let decoder = JSONDecoder()

        // 1. Sindre Sorhus KeyboardShortcuts format
        if let ks = try? decoder.decode(KeyboardShortcutsBlob.self, from: data),
           ks.carbonKeyCode >= 0, ks.carbonKeyCode <= 0xFFFF, ks.carbonKeyCode != 65535 {
            let mods = KeyModifiers.fromCarbonFlags(ks.carbonModifiers)
            if !mods.isEmpty {
                return KeyCombo(keyCode: UInt16(ks.carbonKeyCode), modifiers: mods)
            }
        }

        // 2. Magnet / Clipy / Easydict format
        if let magnet = try? decoder.decode(MagnetKeyComboBlob.self, from: data) {
            if magnet.doubledModifiers == true { return nil }
            guard let code = KeyCodeMap.keyCode(for: magnet.key) else { return nil }
            let mods = KeyModifiers.fromCarbonFlags(magnet.modifiers)
            if !mods.isEmpty {
                return KeyCombo(keyCode: code, modifiers: mods)
            }
        }

        // 3. Generic JSON {keyCode, modifierFlags / modifiers}
        if let generic = try? decoder.decode(GenericCodeBlob.self, from: data),
           generic.keyCode >= 0, generic.keyCode <= 0xFFFF, generic.keyCode != 65535 {
            let mods: KeyModifiers
            if let cocoa = generic.modifierFlags {
                mods = KeyModifiers.fromCocoaFlags(cocoa)
            } else if let carbon = generic.modifiers {
                mods = KeyModifiers.fromCarbonFlags(carbon)
            } else {
                mods = []
            }
            if !mods.isEmpty {
                return KeyCombo(keyCode: UInt16(generic.keyCode), modifiers: mods)
            }
        }

        return nil
    }

    private static func decodeDictionaryCombo(from dict: [String: Any]) -> KeyCombo? {
        if let carbonKeyCode = dict["carbonKeyCode"] as? Int,
           let carbonModifiers = dict["carbonModifiers"] as? Int,
           carbonKeyCode >= 0, carbonKeyCode <= 0xFFFF, carbonKeyCode != 65535 {
            let mods = KeyModifiers.fromCarbonFlags(carbonModifiers)
            if !mods.isEmpty {
                return KeyCombo(keyCode: UInt16(carbonKeyCode), modifiers: mods)
            }
        }

        if let keyCode = dict["keyCode"] as? Int,
           keyCode >= 0, keyCode <= 0xFFFF, keyCode != 65535 {
            if let cocoa = dict["modifierFlags"] as? Int {
                let mods = KeyModifiers.fromCocoaFlags(cocoa)
                if !mods.isEmpty { return KeyCombo(keyCode: UInt16(keyCode), modifiers: mods) }
            } else if let carbon = dict["modifiers"] as? Int {
                let mods = KeyModifiers.fromCarbonFlags(carbon)
                if !mods.isEmpty { return KeyCombo(keyCode: UInt16(keyCode), modifiers: mods) }
            }
        }

        if let key = dict["key"] as? String,
           let carbon = dict["modifiers"] as? Int,
           (dict["doubledModifiers"] as? Bool) != true,
           let code = KeyCodeMap.keyCode(for: key) {
            let mods = KeyModifiers.fromCarbonFlags(carbon)
            if !mods.isEmpty { return KeyCombo(keyCode: code, modifiers: mods) }
        }

        return nil
    }

    public static func humanizeActionName(from plistKey: String) -> String {
        var name = plistKey
        for prefix in ["KeyboardShortcuts_", "EZ", "kCPYHotKey"] {
            if name.hasPrefix(prefix) && name.count > prefix.count {
                name = String(name.dropFirst(prefix.count))
            }
        }
        for suffix in ["ShortcutKey_keyHolder", "KeyCombo", "ShortcutKey", "HotKey", "Shortcut"] {
            if name.hasSuffix(suffix) && name.count > suffix.count {
                name = String(name.dropLast(suffix.count))
            }
        }
        let cleaned = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? plistKey : cleaned
    }
}

/// Backward-compatible Clipy entry point backed by GenericPlistHotkeyScanner.
public enum ClipyScanner {
    public static let bundleIdentifier = "com.clipy-app.Clipy"

    public static func parse(plistDict: [String: Any], appPath: String? = nil) -> [ShortcutCandidate] {
        GenericPlistHotkeyScanner.parse(
            plistDict: plistDict,
            bundleIdentifier: bundleIdentifier,
            appName: "Clipy",
            appPath: appPath
        )
    }

    public static func scanLive(runningBundleIDs: Set<String>, includeStopped: Bool = false) -> [ShortcutCandidate] {
        if !includeStopped && !runningBundleIDs.contains(bundleIdentifier) {
            return []
        }
        let appPath = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)?.path
        return GenericPlistHotkeyScanner.scanApps([
            RunningAppDescriptor(bundleIdentifier: bundleIdentifier, appName: "Clipy", appPath: appPath)
        ])
    }
}

/// Scans enabled macOS built-in system shortcuts from ~/Library/Preferences/com.apple.symbolichotkeys.plist.
public enum SymbolicHotKeyScanner {
    public static let bundleIdentifier = "com.apple.system.symbolichotkeys"

    private static let knownTitles: [String: String] = [
        "28": "将屏幕存储为文件",
        "29": "将屏幕拷贝到剪贴板",
        "30": "将所选区域存储为文件",
        "31": "将所选区域拷贝到剪贴板",
        "60": "选择上一个输入源",
        "61": "选择下一个输入源",
        "64": "聚焦搜索 (Spotlight)",
        "65": "显示访达搜索窗口",
        "184": "截屏与录屏选项"
    ]

    public static func parse(plistDict: [String: Any]) -> [ShortcutCandidate] {
        guard let hotkeys = plistDict["AppleSymbolicHotKeys"] as? [String: Any] else { return [] }
        var results: [ShortcutCandidate] = []
        var seenCombos: Set<KeyCombo> = []

        for keyID in hotkeys.keys.sorted() {
            guard let entry = hotkeys[keyID] as? [String: Any],
                  (entry["enabled"] as? Bool) == true,
                  let value = entry["value"] as? [String: Any],
                  let params = value["parameters"] as? [Int],
                  params.count >= 3 else {
                continue
            }

            let rawKeyCode = params[1]
            let rawCocoaMods = params[2]
            guard rawKeyCode >= 0, rawKeyCode <= 0xFFFF, rawKeyCode != 65535 else { continue }
            let mods = KeyModifiers.fromCocoaFlags(rawCocoaMods)
            guard !mods.isEmpty else { continue }

            let combo = KeyCombo(keyCode: UInt16(rawKeyCode), modifiers: mods)
            guard seenCombos.insert(combo).inserted else { continue }

            let title = knownTitles[keyID] ?? "macOS 系统快捷键 (#\(keyID))"
            results.append(
                ShortcutCandidate(
                    id: "\(bundleIdentifier):\(keyID):\(combo.canonicalID)",
                    appName: "macOS 系统",
                    bundleIdentifier: bundleIdentifier,
                    actionTitle: title,
                    keyCombo: combo,
                    source: .systemHotkey,
                    dispatch: .globalPassthrough,
                    appPath: "/System/Applications/System Settings.app"
                )
            )
        }
        return results
    }

    public static func scanLive(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [ShortcutCandidate] {
        let url = homeDirectory.appendingPathComponent("Library/Preferences/com.apple.symbolichotkeys.plist")
        guard let data = try? Data(contentsOf: url),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            return []
        }
        return parse(plistDict: dict)
    }
}

/// Scans the frontmost application's native menu bar via Accessibility API (AXUIElement).
public enum FrontmostMenuScanner {
    public static func scan(
        pid: pid_t,
        appName: String,
        bundleIdentifier: String,
        appPath: String?
    ) -> [ShortcutCandidate] {
        guard AXIsProcessTrusted() else { return [] }

        let appElement = AXUIElementCreateApplication(pid)
        var menuBarObj: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarObj)
        guard status == .success, let menuBar = menuBarObj else { return [] }

        var results: [ShortcutCandidate] = []
        var seenCombos: Set<KeyCombo> = []
        collectMenuItems(
            element: menuBar as! AXUIElement,
            depth: 0,
            pid: pid,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            appPath: appPath,
            seenCombos: &seenCombos,
            results: &results
        )
        return results
    }

    private static func collectMenuItems(
        element: AXUIElement,
        depth: Int,
        pid: pid_t,
        appName: String,
        bundleIdentifier: String,
        appPath: String?,
        seenCombos: inout Set<KeyCombo>,
        results: inout [ShortcutCandidate]
    ) {
        if depth > 6 { return }

        var childrenObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenObj) == .success,
              let children = childrenObj as? [AXUIElement] else {
            return
        }

        for child in children {
            if let combo = extractCombo(from: child), !seenCombos.contains(combo) {
                let title = stringAttribute(child, kAXTitleAttribute) ?? "菜单快捷键"
                if !title.isEmpty {
                    seenCombos.insert(combo)
                    results.append(
                        ShortcutCandidate(
                            id: "\(bundleIdentifier):menu:\(combo.canonicalID)",
                            appName: appName,
                            bundleIdentifier: bundleIdentifier,
                            actionTitle: title,
                            keyCombo: combo,
                            source: .frontmostMenu,
                            dispatch: .frontmostPid(pid: pid),
                            appPath: appPath
                        )
                    )
                }
            }
            collectMenuItems(
                element: child,
                depth: depth + 1,
                pid: pid,
                appName: appName,
                bundleIdentifier: bundleIdentifier,
                appPath: appPath,
                seenCombos: &seenCombos,
                results: &results
            )
        }
    }

    private static func extractCombo(from item: AXUIElement) -> KeyCombo? {
        var modObj: CFTypeRef?
        let modStatus = AXUIElementCopyAttributeValue(item, "AXMenuItemCmdModifiers" as CFString, &modObj)
        let axMods = (modStatus == .success ? (modObj as? Int) : nil) ?? 0
        let modifiers = KeyModifiers.fromAXMenuModifiers(axMods)
        guard !modifiers.isEmpty else { return nil }

        if let char = stringAttribute(item, "AXMenuItemCmdChar"), !char.isEmpty,
           let keyCode = KeyCodeMap.keyCode(for: char) {
            return KeyCombo(keyCode: keyCode, modifiers: modifiers)
        }

        var vkeyObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(item, "AXMenuItemCmdVirtualKey" as CFString, &vkeyObj) == .success,
           let vkey = vkeyObj as? Int, vkey >= 0, vkey <= 0xFFFF {
            return KeyCombo(keyCode: UInt16(vkey), modifiers: modifiers)
        }

        return nil
    }

    private static func stringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &val) == .success else { return nil }
        return val as? String
    }
}
