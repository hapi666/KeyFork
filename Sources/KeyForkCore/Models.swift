import Foundation

public struct KeyModifiers: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let control = KeyModifiers(rawValue: 1 << 0)
    public static let option  = KeyModifiers(rawValue: 1 << 1)
    public static let shift   = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)

    /// Standard macOS display order: ⌃ ⌥ ⇧ ⌘
    public var displayString: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option)  { result += "⌥" }
        if contains(.shift)   { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }

    /// Carbon modifier flags (cmdKey = 256, shiftKey = 512, optionKey = 2048, controlKey = 4096)
    public static func fromCarbonFlags(_ flags: Int) -> KeyModifiers {
        var mods: KeyModifiers = []
        if (flags & 256) != 0  { mods.insert(.command) }
        if (flags & 512) != 0  { mods.insert(.shift) }
        if (flags & 2048) != 0 { mods.insert(.option) }
        if (flags & 4096) != 0 { mods.insert(.control) }
        return mods
    }

    /// Cocoa NSEvent.ModifierFlags bitmask (Shift = 1<<17, Control = 1<<18, Option = 1<<19, Command = 1<<20)
    public static func fromCocoaFlags(_ flags: Int) -> KeyModifiers {
        var mods: KeyModifiers = []
        if (flags & (1 << 17)) != 0 { mods.insert(.shift) }
        if (flags & (1 << 18)) != 0 { mods.insert(.control) }
        if (flags & (1 << 19)) != 0 { mods.insert(.option) }
        if (flags & (1 << 20)) != 0 { mods.insert(.command) }
        return mods
    }

    /// Accessibility AXMenuItemCmdModifiers bitmask:
    /// 0 = Cmd only, 1 = Shift+Cmd, 2 = Option+Cmd, 4 = Control+Cmd, 8 = No Cmd
    public static func fromAXMenuModifiers(_ axMods: Int) -> KeyModifiers {
        var mods: KeyModifiers = []
        if (axMods & 8) == 0 { mods.insert(.command) }
        if (axMods & 1) != 0 { mods.insert(.shift) }
        if (axMods & 2) != 0 { mods.insert(.option) }
        if (axMods & 4) != 0 { mods.insert(.control) }
        return mods
    }

    /// Parse human-readable modifier names like ["cmd", "shift"]
    public static func fromNames(_ names: [String]) -> KeyModifiers {
        var mods: KeyModifiers = []
        for raw in names {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "cmd", "command", "meta", "⌘":
                mods.insert(.command)
            case "opt", "option", "alt", "⌥":
                mods.insert(.option)
            case "ctrl", "control", "⌃":
                mods.insert(.control)
            case "shift", "⇧":
                mods.insert(.shift)
            default:
                break
            }
        }
        return mods
    }
}

public struct KeyCombo: Hashable, Codable, Sendable {
    public let keyCode: UInt16
    public let modifiers: KeyModifiers

    public init(keyCode: UInt16, modifiers: KeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String {
        "\(modifiers.displayString)\(KeyCodeMap.displayName(for: keyCode))"
    }

    public var canonicalID: String {
        "\(modifiers.rawValue):\(keyCode)"
    }
}

public enum CandidateSource: String, Codable, Sendable {
    case frontmostMenu     // Discovered live from AXMenuBar
    case editorKeybindings // Auto-discovered from VS Code / Cursor / DSH keybindings.json
    case customAppRule     // Optional user rule in rules.json
    case adaptiveFrontmost // Layer 2/3 adaptive candidate for Electron/Web/IDE/Terminal or double-tap escape
    case plistGlobal       // Discovered from a background app's plist (e.g., Clipy, Easydict, Maccy)
    case systemHotkey      // Discovered from com.apple.symbolichotkeys

    public var badgeLabel: String {
        switch self {
        case .frontmostMenu:     return "前台菜单"
        case .editorKeybindings: return "编辑器配置"
        case .customAppRule:     return "自定义规则"
        case .adaptiveFrontmost: return "前台应用"
        case .plistGlobal:       return "全局热键"
        case .systemHotkey:      return "系统热键"
        }
    }
}

public enum DispatchStrategy: Hashable, Codable, Sendable {
    /// Post CGEvent directly to the frontmost app PID (bypasses Carbon RegisterEventHotKey).
    case frontmostPid(pid: Int32)
    /// Re-post CGEvent to the HID tap with passthrough marker so global hotkeys receive it.
    case globalPassthrough
}

public struct ShortcutCandidate: Identifiable, Hashable, Sendable {
    public let id: String
    public let appName: String
    public let bundleIdentifier: String
    public let actionTitle: String
    public let keyCombo: KeyCombo
    public let source: CandidateSource
    public let dispatch: DispatchStrategy
    public let appPath: String?

    public init(
        id: String,
        appName: String,
        bundleIdentifier: String,
        actionTitle: String,
        keyCombo: KeyCombo,
        source: CandidateSource,
        dispatch: DispatchStrategy,
        appPath: String? = nil
    ) {
        self.id = id
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.actionTitle = actionTitle
        self.keyCombo = keyCombo
        self.source = source
        self.dispatch = dispatch
        self.appPath = appPath
    }
}

public struct CustomShortcutRule: Codable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var appName: String
    public var key: String
    public var modifiers: [String]
    public var actionTitle: String
    public var scope: String // "frontmost" or "global"

    public init(
        bundleIdentifier: String,
        appName: String,
        key: String,
        modifiers: [String],
        actionTitle: String,
        scope: String = "frontmost"
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.key = key
        self.modifiers = modifiers
        self.actionTitle = actionTitle
        self.scope = scope
    }

    public func toKeyCombo() -> KeyCombo? {
        guard let code = KeyCodeMap.keyCode(for: key) else { return nil }
        return KeyCombo(keyCode: code, modifiers: KeyModifiers.fromNames(modifiers))
    }
}

public struct RememberedChoice: Codable, Hashable, Sendable {
    public let frontmostBundleId: String
    public let comboID: String
    public let preferredCandidateID: String
    public let preferredAppName: String
    public let comboDisplay: String

    public init(
        frontmostBundleId: String,
        comboID: String,
        preferredCandidateID: String,
        preferredAppName: String,
        comboDisplay: String
    ) {
        self.frontmostBundleId = frontmostBundleId
        self.comboID = comboID
        self.preferredCandidateID = preferredCandidateID
        self.preferredAppName = preferredAppName
        self.comboDisplay = comboDisplay
    }

    public var lookupKey: String {
        "\(frontmostBundleId)|\(comboID)"
    }
}
