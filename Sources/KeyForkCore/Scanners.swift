import Foundation
import AppKit
import ApplicationServices

/// Decodes Clipy's JSON-encoded key combo blobs stored in com.clipy-app.Clipy.plist.
public enum ClipyScanner {
    public static let bundleIdentifier = "com.clipy-app.Clipy"

    private struct ClipyKeyComboBlob: Decodable {
        let key: String
        let modifiers: Int
        let doubledModifiers: Bool?
    }

    private static let keyDescriptors: [(plistKey: String, title: String)] = [
        ("historyKeyCombo", "打开剪贴板历史"),
        ("mainKeyCombo", "打开 Clipy 主菜单"),
        ("snippetKeyCombo", "打开代码片段菜单"),
        ("clearHistoryKeyCombo", "清空剪贴板历史"),
        ("editSnippetsKeyCombo", "编辑代码片段")
    ]

    /// Pure parser for unit tests and live plist loading.
    public static func parse(plistDict: [String: Any], appPath: String? = nil) -> [ShortcutCandidate] {
        var results: [ShortcutCandidate] = []
        let decoder = JSONDecoder()

        for (plistKey, title) in keyDescriptors {
            guard let rawData = plistDict[plistKey] as? Data else { continue }
            guard let blob = try? decoder.decode(ClipyKeyComboBlob.self, from: rawData) else { continue }
            guard let keyCode = KeyCodeMap.keyCode(for: blob.key) else { continue }
            let mods = KeyModifiers.fromCarbonFlags(blob.modifiers)
            guard !mods.isEmpty else { continue }

            let combo = KeyCombo(keyCode: keyCode, modifiers: mods)
            results.append(
                ShortcutCandidate(
                    id: "\(bundleIdentifier):\(plistKey):\(combo.canonicalID)",
                    appName: "Clipy",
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

    /// Reads the live Clipy plist from ~/Library/Preferences if Clipy is running (or when includeStopped is true).
    public static func scanLive(runningBundleIDs: Set<String>, includeStopped: Bool = false) -> [ShortcutCandidate] {
        if !includeStopped && !runningBundleIDs.contains(bundleIdentifier) {
            return []
        }
        let plistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(bundleIdentifier).plist")
        guard let data = try? Data(contentsOf: plistURL),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            return []
        }
        let appPath = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)?.path
        return parse(plistDict: dict, appPath: appPath)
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
