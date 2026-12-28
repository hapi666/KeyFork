import Foundation

/// Classifies whether a macOS application is likely to own non-menu (JS / web / terminal / IDE)
/// in-app shortcuts that cannot be enumerated via AXMenuBar.
public final class AppTypeClassifier: @unchecked Sendable {
    public static let shared = AppTypeClassifier()

    private let lock = NSLock()
    private var cache: [String: Bool] = [:]

    private static let knownRichBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "dev.warp.Warp-Stable",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "dev.zed.Zed",
        "com.google.Chrome",
        "com.apple.Safari",
        "company.thebrowser.Browser", // Arc
        "org.mozilla.firefox",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.electron.lark",
        "com.bytedance.feishu"
    ]

    private static let knownRichPrefixes: [String] = [
        "com.jetbrains.",
        "com.electron."
    ]

    private static let richFrameworkMarkers: [String] = [
        "Contents/Frameworks/Electron Framework.framework",
        "Contents/Frameworks/Google Chrome Framework.framework",
        "Contents/Frameworks/Chromium Embedded Framework.framework",
        "Contents/Frameworks/QtWebEngineCore.framework",
        "Contents/Frameworks/WebKit.framework"
    ]

    public init() {}

    /// Returns true if the application is Electron / Chromium / Browser / IDE / Terminal.
    /// Result is cached per bundleIdentifier for O(1) lookup in the event tap hot path.
    public func isRichWebOrEditor(bundleIdentifier: String, appPath: String?) -> Bool {
        lock.lock()
        if let cached = cache[bundleIdentifier] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let result = detect(bundleIdentifier: bundleIdentifier, appPath: appPath)

        lock.lock()
        cache[bundleIdentifier] = result
        lock.unlock()
        return result
    }

    public func clearCache() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }

    private func detect(bundleIdentifier: String, appPath: String?) -> Bool {
        if Self.knownRichBundleIDs.contains(bundleIdentifier) {
            return true
        }
        if Self.knownRichPrefixes.contains(where: { bundleIdentifier.hasPrefix($0) }) {
            return true
        }
        guard let appPath, !appPath.isEmpty else { return false }
        let fm = FileManager.default
        let baseURL = URL(fileURLWithPath: appPath)
        for marker in Self.richFrameworkMarkers {
            if fm.fileExists(atPath: baseURL.appendingPathComponent(marker).path) {
                return true
            }
        }
        return false
    }
}

/// Auto-discovers user keybindings from popular editors (VS Code / Cursor) without manual rules.json setup.
public enum KeybindingsFileScanner {
    private struct VSCodeBinding: Decodable {
        let key: String
        let command: String
    }

    private static let editorTargets: [(bundleID: String, appName: String, relativePath: String)] = [
        ("com.microsoft.VSCode", "Visual Studio Code", "Library/Application Support/Code/User/keybindings.json"),
        ("com.todesktop.230313mzl4w4u92", "Cursor", "Library/Application Support/Cursor/User/keybindings.json")
    ]

    /// Parses VS Code / Cursor JSONC keybindings content into frontmost custom rules.
    public static func parseVSCodeJSONC(
        _ rawText: String,
        bundleIdentifier: String,
        appName: String
    ) -> [CustomShortcutRule] {
        let cleaned = stripJSONComments(rawText)
        guard let data = cleaned.data(using: .utf8),
              let entries = try? JSONDecoder().decode([VSCodeBinding].self, from: data) else {
            return []
        }

        var rules: [CustomShortcutRule] = []
        var seen: Set<String> = []
        for entry in entries {
            // Skip removal entries like "-editor.action..." and multi-chord sequences containing spaces
            if entry.command.hasPrefix("-") || entry.key.contains(" ") { continue }
            guard let (mods, keyName) = parseChordString(entry.key) else { continue }
            let dedup = "\(mods.sorted().joined(separator: "+"))+\(keyName)"
            guard seen.insert(dedup).inserted else { continue }

            rules.append(
                CustomShortcutRule(
                    bundleIdentifier: bundleIdentifier,
                    appName: appName,
                    key: keyName,
                    modifiers: mods,
                    actionTitle: entry.command,
                    scope: "frontmost"
                )
            )
        }
        return rules
    }

    public static func scanLive(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [CustomShortcutRule] {
        var all: [CustomShortcutRule] = []
        for target in editorTargets {
            let url = homeDirectory.appendingPathComponent(target.relativePath)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            all.append(contentsOf: parseVSCodeJSONC(text, bundleIdentifier: target.bundleID, appName: target.appName))
        }
        return all
    }

    private static func parseChordString(_ chord: String) -> ([String], String)? {
        let parts = chord.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard parts.count >= 2, let key = parts.last, KeyCodeMap.keyCode(for: key) != nil else { return nil }
        let modParts = Array(parts.dropLast())
        let validMods = KeyModifiers.fromNames(modParts)
        guard !validMods.isEmpty else { return nil }
        return (modParts, key)
    }

    private static func stripJSONComments(_ input: String) -> String {
        input.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let s = String(line)
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { return "" }
            return s
        }.joined(separator: "\n")
    }
}
