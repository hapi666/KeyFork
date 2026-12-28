import Foundation
import AppKit
import Carbon
import CoreGraphics
import KeyForkCore

public let kKeyForkPassthroughMagic: Int64 = 0x4B46_5041_5353 // "KF_PASS"

public enum ChooserKeyAction: Sendable {
    case selectIndex(Int)
    case moveUp
    case moveDown
    case confirm
    case toggleRemember
    case cancel
}

public enum TapLayer: String, Sendable {
    case none = "未启动"
    case hid = "HID 底层（可抢在全局热键前拦截）"
    case session = "Session 层（可能晚于全局热键）"
}

public final class EventTapManager: @unchecked Sendable {
    private let engine: ConflictEngine
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isPaused = false
    private var isChooserOpen = false
    public private(set) var activeLayer: TapLayer = .none

    public var onConflict: ((KeyCombo, FrontmostAppContext?, [ShortcutCandidate]) -> Void)?
    public var onChooserKey: ((ChooserKeyAction) -> Void)?

    public init(engine: ConflictEngine) {
        self.engine = engine
    }

    public var isRunning: Bool {
        eventTap != nil && !isPaused
    }

    public func setChooserOpen(_ open: Bool) {
        isChooserOpen = open
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
    }

    @discardableResult
    public func start() -> Bool {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let manager = Unmanaged<EventTapManager>.fromOpaque(userInfo).takeUnretainedValue()
            return manager.handleEvent(type: type, event: event)
        }

        // Prefer .cghidEventTap so KeyFork intercepts BEFORE Carbon RegisterEventHotKey (e.g. Clipy).
        var createdTap: CFMachPort?
        if let hidTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) {
            createdTap = hidTap
            activeLayer = .hid
        } else if let sessionTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) {
            createdTap = sessionTap
            activeLayer = .session
        } else {
            activeLayer = .none
            return false
        }

        guard let tap = createdTap else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
        activeLayer = .none
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        // Never intercept or show HUD while macOS Secure Event Input (password fields, 1Password, sudo) is active
        if IsSecureEventInputEnabled() {
            return Unmanaged.passUnretained(event)
        }

        // Let our own re-posted events pass through untouched
        if event.getIntegerValueField(.eventSourceUserData) == kKeyForkPassthroughMagic {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        // While the non-activating chooser HUD is visible, capture navigation keys
        if isChooserOpen {
            if let action = chooserAction(for: keyCode) {
                DispatchQueue.main.async { [weak self] in
                    self?.onChooserKey?(action)
                }
                return nil
            }
            // Any other key cancels the chooser and passes through
            DispatchQueue.main.async { [weak self] in
                self?.onChooserKey?(.cancel)
            }
            return Unmanaged.passUnretained(event)
        }

        if isPaused {
            return Unmanaged.passUnretained(event)
        }

        // Ignore auto-repeat to prevent spamming the HUD
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return Unmanaged.passUnretained(event)
        }

        let mods = modifiers(from: event.flags)
        guard !mods.isEmpty else {
            return Unmanaged.passUnretained(event)
        }

        let combo = KeyCombo(keyCode: keyCode, modifiers: mods)

        // O(1) fast path: if no global hotkey matches this combo, never intercept
        guard engine.hasAnyGlobalCandidate(for: combo) else {
            return Unmanaged.passUnretained(event)
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontContext: FrontmostAppContext? = frontApp.flatMap { app in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return FrontmostAppContext(
                pid: app.processIdentifier,
                appName: app.localizedName ?? bundleID,
                bundleIdentifier: bundleID,
                appPath: app.bundleURL?.path
            )
        }

        let menuItems: [ShortcutCandidate]
        if let ctx = frontContext, let cached = engine.cachedFrontmostMenu(pid: ctx.pid) {
            menuItems = cached
        } else {
            menuItems = []
        }

        let resolution = engine.resolve(combo: combo, frontmost: frontContext, frontmostMenuItems: menuItems)
        switch resolution {
        case .passthrough:
            return Unmanaged.passUnretained(event)
        case .autoDispatch(let candidate):
            DispatchQueue.main.async {
                EventTapManager.dispatch(candidate: candidate)
            }
            return nil
        case .conflict(let candidates):
            isChooserOpen = true
            DispatchQueue.main.async { [weak self] in
                self?.onConflict?(combo, frontContext, candidates)
            }
            return nil
        }
    }

    private func chooserAction(for keyCode: UInt16) -> ChooserKeyAction? {
        switch keyCode {
        case 53: return .cancel          // Esc
        case 36, 76: return .confirm     // Return / Keypad Enter
        case 126: return .moveUp         // Up
        case 125: return .moveDown       // Down
        case 15: return .toggleRemember  // R
        case 18: return .selectIndex(0)  // 1
        case 19: return .selectIndex(1)  // 2
        case 20: return .selectIndex(2)  // 3
        case 21: return .selectIndex(3)  // 4
        case 23: return .selectIndex(4)  // 5
        case 22: return .selectIndex(5)  // 6
        case 26: return .selectIndex(6)  // 7
        case 28: return .selectIndex(7)  // 8
        case 25: return .selectIndex(8)  // 9
        default: return nil
        }
    }

    private func modifiers(from flags: CGEventFlags) -> KeyModifiers {
        var mods: KeyModifiers = []
        if flags.contains(.maskCommand)   { mods.insert(.command) }
        if flags.contains(.maskAlternate) { mods.insert(.option) }
        if flags.contains(.maskControl)   { mods.insert(.control) }
        if flags.contains(.maskShift)     { mods.insert(.shift) }
        return mods
    }

    private static func cgFlags(from mods: KeyModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if mods.contains(.command) { flags.insert(.maskCommand) }
        if mods.contains(.option)  { flags.insert(.maskAlternate) }
        if mods.contains(.control) { flags.insert(.maskControl) }
        if mods.contains(.shift)   { flags.insert(.maskShift) }
        return flags
    }

    private static func modifierKeyCodes(for mods: KeyModifiers) -> [CGKeyCode] {
        var codes: [CGKeyCode] = []
        if mods.contains(.command) { codes.append(0x37) } // Left Command
        if mods.contains(.option)  { codes.append(0x3A) } // Left Option
        if mods.contains(.control) { codes.append(0x3B) } // Left Control
        if mods.contains(.shift)   { codes.append(0x38) } // Left Shift
        return codes
    }

    /// Dispatches the selected candidate's shortcut to either the frontmost PID or global hotkey layer.
    @MainActor
    public static func dispatch(candidate: ShortcutCandidate) {
        let keyCode = candidate.keyCombo.keyCode
        let mods = candidate.keyCombo.modifiers
        let flags = cgFlags(from: mods)

        switch candidate.dispatch {
        case .frontmostPid(let pid):
            if let targetApp = NSRunningApplication(processIdentifier: pid), !targetApp.isActive {
                targetApp.activate()
            }
            let modCodes = modifierKeyCodes(for: mods)
            // 1. Press modifiers (flagsChanged)
            if let source = CGEventSource(stateID: .privateState) {
                for modCode in modCodes {
                    if let modDown = CGEvent(keyboardEventSource: source, virtualKey: modCode, keyDown: true) {
                        modDown.type = .flagsChanged
                        modDown.flags = flags
                        modDown.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                        modDown.postToPid(pid)
                    }
                }
            }
            // 2. Send keyDown after brief settle delay so Chromium/Electron sees active modifier state
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                guard let source = CGEventSource(stateID: .privateState),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) else { return }
                down.flags = flags
                down.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                down.postToPid(pid)
            }
            // 3. Send keyUp
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) {
                guard let source = CGEventSource(stateID: .privateState),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return }
                up.flags = flags
                up.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                up.postToPid(pid)
            }
            // 4. Release modifiers
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.050) {
                guard let source = CGEventSource(stateID: .privateState) else { return }
                for modCode in modCodes.reversed() {
                    if let modUp = CGEvent(keyboardEventSource: source, virtualKey: modCode, keyDown: false) {
                        modUp.type = .flagsChanged
                        modUp.flags = []
                        modUp.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                        modUp.postToPid(pid)
                    }
                }
            }
        case .globalPassthrough:
            // Post to HID tap so WindowServer delivers it to the global hotkey owner (e.g. Clipy).
            if let source = CGEventSource(stateID: .privateState),
               let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
                down.flags = flags
                down.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                down.post(tap: .cghidEventTap)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.020) {
                guard let source = CGEventSource(stateID: .privateState),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return }
                up.flags = flags
                up.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                up.post(tap: .cghidEventTap)
            }
        }
    }
}
