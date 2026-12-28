import Foundation

public final class ConfigStore: @unchecked Sendable {
    public let configDir: URL
    public let rulesFile: URL
    public let rememberedFile: URL

    public static var defaultConfigDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("keyfork", isDirectory: true)
    }

    public init(configDir: URL = ConfigStore.defaultConfigDir) {
        self.configDir = configDir
        self.rulesFile = configDir.appendingPathComponent("rules.json")
        self.rememberedFile = configDir.appendingPathComponent("remembered.json")
        ensureDefaultRules()
    }

    public static let defaultRules: [CustomShortcutRule] = [
        CustomShortcutRule(
            bundleIdentifier: "com.deepseek.dsh",
            appName: "DeepSeek Harness",
            key: "l",
            modifiers: ["cmd"],
            actionTitle: "聚焦底部聊天输入框 (dsh-session-nav)",
            scope: "frontmost"
        ),
        CustomShortcutRule(
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            key: "l",
            modifiers: ["cmd"],
            actionTitle: "聚焦地址栏",
            scope: "frontmost"
        ),
        CustomShortcutRule(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            key: "l",
            modifiers: ["cmd"],
            actionTitle: "聚焦地址栏",
            scope: "frontmost"
        )
    ]

    private func ensureDefaultRules() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: configDir.path) {
            try? fm.createDirectory(
                at: configDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: configDir.path)
        }
        if !fm.fileExists(atPath: rulesFile.path) {
            saveRules(Self.defaultRules)
        } else {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rulesFile.path)
        }
        if fm.fileExists(atPath: rememberedFile.path) {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rememberedFile.path)
        }
    }

    public func loadRules() -> [CustomShortcutRule] {
        guard let data = try? Data(contentsOf: rulesFile),
              let rules = try? JSONDecoder().decode([CustomShortcutRule].self, from: data) else {
            return Self.defaultRules
        }
        return rules
    }

    public func saveRules(_ rules: [CustomShortcutRule]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(rules) {
            try? data.write(to: rulesFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rulesFile.path)
        }
    }

    public func loadRemembered() -> [String: RememberedChoice] {
        guard let data = try? Data(contentsOf: rememberedFile),
              let list = try? JSONDecoder().decode([RememberedChoice].self, from: data) else {
            return [:]
        }
        var map: [String: RememberedChoice] = [:]
        for item in list {
            map[item.lookupKey] = item
        }
        return map
    }

    public func saveRemembered(_ map: [String: RememberedChoice]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let sorted = map.values.sorted { $0.lookupKey < $1.lookupKey }
        if let data = try? encoder.encode(sorted) {
            try? data.write(to: rememberedFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rememberedFile.path)
        }
    }
}
