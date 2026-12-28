import Foundation

public struct FrontmostAppContext: Sendable, Equatable {
    public let pid: Int32
    public let appName: String
    public let bundleIdentifier: String
    public let appPath: String?
    public let isRichWebOrEditor: Bool

    public init(
        pid: Int32,
        appName: String,
        bundleIdentifier: String,
        appPath: String? = nil,
        isRichWebOrEditor: Bool? = nil
    ) {
        self.pid = pid
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.appPath = appPath
        self.isRichWebOrEditor = isRichWebOrEditor
            ?? AppTypeClassifier.shared.isRichWebOrEditor(bundleIdentifier: bundleIdentifier, appPath: appPath)
    }
}

public enum ConflictResolution: Sendable, Equatable {
    /// No conflict (< 2 candidates for this combo); let macOS handle it normally.
    case passthrough
    /// User previously remembered a preferred candidate for this frontmost app + combo.
    case autoDispatch(ShortcutCandidate)
    /// Multiple candidates match; show chooser HUD.
    case conflict([ShortcutCandidate])
}

public final class ConflictEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var globalCandidatesByCombo: [KeyCombo: [ShortcutCandidate]] = [:]
    private var customRules: [CustomShortcutRule] = []
    private var remembered: [String: RememberedChoice] = [:]
    private var frontmostMenuCache: [Int32: (timestamp: Date, items: [ShortcutCandidate])] = [:]
    private let menuCacheTTL: TimeInterval = 10

    public init(
        customRules: [CustomShortcutRule] = [],
        remembered: [String: RememberedChoice] = [:],
        globalCandidates: [ShortcutCandidate] = []
    ) {
        self.customRules = customRules
        self.remembered = remembered
        setGlobalCandidates(globalCandidates)
    }

    public func setGlobalCandidates(_ candidates: [ShortcutCandidate]) {
        lock.lock()
        defer { lock.unlock() }
        var grouped: [KeyCombo: [ShortcutCandidate]] = [:]
        for c in candidates {
            grouped[c.keyCombo, default: []].append(c)
        }
        for rule in customRules where rule.scope == "global" {
            if let combo = rule.toKeyCombo() {
                let c = ShortcutCandidate(
                    id: "\(rule.bundleIdentifier):global-rule:\(combo.canonicalID)",
                    appName: rule.appName,
                    bundleIdentifier: rule.bundleIdentifier,
                    actionTitle: rule.actionTitle,
                    keyCombo: combo,
                    source: .customAppRule,
                    dispatch: .globalPassthrough
                )
                grouped[combo, default: []].append(c)
            }
        }
        self.globalCandidatesByCombo = grouped
    }

    public func updateCustomRules(_ rules: [CustomShortcutRule]) {
        lock.lock()
        self.customRules = rules
        lock.unlock()
    }

    public func updateRemembered(_ choices: [String: RememberedChoice]) {
        lock.lock()
        self.remembered = choices
        lock.unlock()
    }

    public func remember(choice: RememberedChoice) {
        lock.lock()
        self.remembered[choice.lookupKey] = choice
        lock.unlock()
    }

    public func removeRemembered(key: String) {
        lock.lock()
        self.remembered.removeValue(forKey: key)
        lock.unlock()
    }

    public func allRemembered() -> [RememberedChoice] {
        lock.lock()
        defer { lock.unlock() }
        return remembered.values.sorted { $0.lookupKey < $1.lookupKey }
    }

    public func cacheFrontmostMenu(pid: Int32, items: [ShortcutCandidate]) {
        lock.lock()
        frontmostMenuCache[pid] = (Date(), items)
        lock.unlock()
    }

    public func cachedFrontmostMenu(pid: Int32) -> [ShortcutCandidate]? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = frontmostMenuCache[pid],
              Date().timeIntervalSince(entry.timestamp) < menuCacheTTL else {
            return nil
        }
        return entry.items
    }

    public func clearMenuCache() {
        lock.lock()
        frontmostMenuCache.removeAll()
        lock.unlock()
    }

    /// Fast-path check: only combos that have at least one global candidate can conflict with a frontmost app.
    public func hasAnyGlobalCandidate(for combo: KeyCombo) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !(globalCandidatesByCombo[combo]?.isEmpty ?? true)
    }

    public func allGlobalCandidates() -> [ShortcutCandidate] {
        lock.lock()
        defer { lock.unlock() }
        return globalCandidatesByCombo.values.flatMap { $0 }
    }

    /// Resolves what should happen when `combo` is pressed while `frontmost` is active.
    ///
    /// Three-layer zero-config resolution:
    /// - Layer 1: Exact static match (editor keybindings / optional custom rules / live AXMenuBar).
    /// - Layer 2: Adaptive inquiry for Electron / Browser / IDE / Terminal frontmost apps when pressing
    ///            a background app's global hotkey (excludes macOS system hotkeys like ⌘Space to avoid noise).
    /// - Layer 3: Explicit `forceAdaptive` (double-tap escape hatch) or a previously remembered choice
    ///            for any frontmost app.
    public func resolve(
        combo: KeyCombo,
        frontmost: FrontmostAppContext?,
        frontmostMenuItems: [ShortcutCandidate] = [],
        forceAdaptive: Bool = false
    ) -> ConflictResolution {
        lock.lock()
        let globals = globalCandidatesByCombo[combo] ?? []
        let rules = customRules
        let rem = remembered
        lock.unlock()

        var candidates: [ShortcutCandidate] = []
        var seenBundles: Set<String> = []

        // 1. Layer 1a: Frontmost custom / auto-discovered editor rules
        if let frontmost {
            for rule in rules where rule.scope == "frontmost" && rule.bundleIdentifier == frontmost.bundleIdentifier {
                if let ruleCombo = rule.toKeyCombo(), ruleCombo == combo {
                    candidates.append(
                        ShortcutCandidate(
                            id: "\(frontmost.bundleIdentifier):rule:\(combo.canonicalID)",
                            appName: rule.appName.isEmpty ? frontmost.appName : rule.appName,
                            bundleIdentifier: frontmost.bundleIdentifier,
                            actionTitle: rule.actionTitle,
                            keyCombo: combo,
                            source: .customAppRule,
                            dispatch: .frontmostPid(pid: frontmost.pid),
                            appPath: frontmost.appPath
                        )
                    )
                    seenBundles.insert(frontmost.bundleIdentifier)
                    break
                }
            }

            // 2. Layer 1b: Frontmost native AXMenuBar items
            if !seenBundles.contains(frontmost.bundleIdentifier) {
                if let menuHit = frontmostMenuItems.first(where: { $0.keyCombo == combo }) {
                    candidates.append(menuHit)
                    seenBundles.insert(frontmost.bundleIdentifier)
                }
            }

            // 3. Layer 2 (Electron/Web/IDE/Terminal) & Layer 3 (double-tap escape hatch / saved adaptive choice)
            let lookupKey = "\(frontmost.bundleIdentifier)|\(combo.canonicalID)"
            let hasRememberedForCombo = rem[lookupKey] != nil
            let hasBackgroundAppGlobal = globals.contains { $0.source != .systemHotkey && $0.bundleIdentifier != frontmost.bundleIdentifier }
            let shouldSynthesizeFrontmost = !seenBundles.contains(frontmost.bundleIdentifier) && (
                (frontmost.isRichWebOrEditor && hasBackgroundAppGlobal)
                || (forceAdaptive && !globals.isEmpty)
                || (hasRememberedForCombo && !globals.isEmpty)
            )

            if shouldSynthesizeFrontmost {
                candidates.append(
                    ShortcutCandidate(
                        id: "\(frontmost.bundleIdentifier):adaptive:\(combo.canonicalID)",
                        appName: frontmost.appName,
                        bundleIdentifier: frontmost.bundleIdentifier,
                        actionTitle: "发送给当前应用 (\(frontmost.appName))",
                        keyCombo: combo,
                        source: .adaptiveFrontmost,
                        dispatch: .frontmostPid(pid: frontmost.pid),
                        appPath: frontmost.appPath
                    )
                )
                seenBundles.insert(frontmost.bundleIdentifier)
            }
        }

        // 4. Background global hotkey candidates (e.g., Clipy, Easydict, Maccy, macOS system)
        for g in globals {
            if !seenBundles.contains(g.bundleIdentifier) {
                candidates.append(g)
                seenBundles.insert(g.bundleIdentifier)
            }
        }

        guard candidates.count >= 2 else {
            return .passthrough
        }

        // Check remembered choice for this frontmost app + combo (skip autoDispatch if user explicitly double-tapped to re-choose)
        if !forceAdaptive, let frontmost {
            let lookupKey = "\(frontmost.bundleIdentifier)|\(combo.canonicalID)"
            if let saved = rem[lookupKey],
               let preferred = candidates.first(where: { $0.id == saved.preferredCandidateID }) {
                return .autoDispatch(preferred)
            }
        }

        return .conflict(candidates)
    }

    /// Returns all currently active conflicts for the given frontmost app (for menu bar preview).
    public func activeConflicts(
        frontmost: FrontmostAppContext?,
        frontmostMenuItems: [ShortcutCandidate]
    ) -> [(combo: KeyCombo, candidates: [ShortcutCandidate])] {
        lock.lock()
        let combos = Array(globalCandidatesByCombo.keys)
        lock.unlock()

        var out: [(KeyCombo, [ShortcutCandidate])] = []
        for combo in combos {
            switch resolve(combo: combo, frontmost: frontmost, frontmostMenuItems: frontmostMenuItems) {
            case .conflict(let list):
                out.append((combo, list))
            case .autoDispatch(let preferred):
                // Still list it with preferred first for visibility
                let globals = globalCandidatesByCombo[combo] ?? []
                var list = [preferred]
                for g in globals where g.id != preferred.id { list.append(g) }
                if list.count >= 2 { out.append((combo, list)) }
            case .passthrough:
                break
            }
        }
        return out.sorted { $0.0.displayString < $1.0.displayString }
    }
}
