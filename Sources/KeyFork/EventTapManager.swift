import Foundation
import AppKit
import Carbon
import CoreGraphics
import Darwin
import KeyForkCore

public let kKeyForkPassthroughMagic: Int64 = 0x4B46_5041_5353 // "KF_PASS"

/// Direct-to-PID event poster modeled on macOS SkyLight SLEventPostToPid (fallback: CGEvent.postToPid).
/// Stamps timestamp and eventTargetUnixProcessID so Electron/Chromium accepts the synthetic key chord
/// while completely bypassing Carbon RegisterEventHotKey (e.g. Clipy).
private final class PIDEventPoster: @unchecked Sendable {
    static let shared = PIDEventPoster()
    private typealias PostToPIDFn = @convention(c) (pid_t, CGEvent) -> Void
    private let postToPID: PostToPIDFn?

    private init() {
        let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
        let sym = (lib.flatMap { dlsym($0, "SLEventPostToPid") })
            ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLEventPostToPid")
        self.postToPID = sym.map { unsafeBitCast($0, to: PostToPIDFn.self) }
    }

    func post(_ event: CGEvent, to pid: Int32) {
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        if let postToPID {
            postToPID(pid, event)
        } else {
            event.postToPid(pid)
        }
    }
}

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
    private var lastPassthroughTap: (combo: KeyCombo, bundleID: String, time: TimeInterval)?
    private let doubleTapWindowSec: TimeInterval = 0.40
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

        let now = ProcessInfo.processInfo.systemUptime
        let frontBundle = frontContext?.bundleIdentifier ?? ""
        let isDoubleTapEscape: Bool
        if let prev = lastPassthroughTap,
           prev.combo == combo,
           prev.bundleID == frontBundle,
           (now - prev.time) <= doubleTapWindowSec {
            isDoubleTapEscape = true
            lastPassthroughTap = nil
        } else {
            isDoubleTapEscape = false
        }

        let resolution = engine.resolve(
            combo: combo,
            frontmost: frontContext,
            frontmostMenuItems: menuItems,
            forceAdaptive: isDoubleTapEscape
        )
        switch resolution {
        case .passthrough:
            lastPassthroughTap = (combo, frontBundle, now)
            return Unmanaged.passUnretained(event)
        case .autoDispatch(let candidate):
            lastPassthroughTap = (combo, frontBundle, now)
            DispatchQueue.main.async {
                EventTapManager.dispatch(candidate: candidate)
            }
            return nil
        case .conflict(let candidates):
            lastPassthroughTap = nil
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

    private static func modifierKeys(for mods: KeyModifiers) -> [(code: CGKeyCode, flag: CGEventFlags)] {
        var keys: [(CGKeyCode, CGEventFlags)] = []
        if mods.contains(.command) { keys.append((55, .maskCommand)) }   // Left Command
        if mods.contains(.shift)   { keys.append((56, .maskShift)) }     // Left Shift
        if mods.contains(.option)  { keys.append((58, .maskAlternate)) } // Left Option
        if mods.contains(.control) { keys.append((59, .maskControl)) }   // Left Control
        return keys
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
            let modKeys = modifierKeys(for: mods)
            // Build and send the whole chord using one shared .privateState CGEventSource
            // on a short serial background queue (8ms spacing), matching DSH CUA macOS KeyboardInput.
            DispatchQueue.global(qos: .userInteractive).async {
                guard let source = CGEventSource(stateID: .privateState) else { return }
                var runningFlags: CGEventFlags = []
                var chordEvents: [(down: CGEvent, up: CGEvent)] = []

                for mod in modKeys {
                    let releasedFlags = runningFlags
                    runningFlags.formUnion(mod.flag)
                    if let d = CGEvent(keyboardEventSource: source, virtualKey: mod.code, keyDown: true),
                       let u = CGEvent(keyboardEventSource: source, virtualKey: mod.code, keyDown: false) {
                        d.flags = runningFlags
                        u.flags = releasedFlags
                        d.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                        u.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                        chordEvents.append((d, u))
                    }
                }

                if let d = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
                   let u = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                    d.flags = runningFlags
                    u.flags = runningFlags
                    d.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                    u.setIntegerValueField(.eventSourceUserData, value: kKeyForkPassthroughMagic)
                    chordEvents.append((d, u))
                }

                for pair in chordEvents {
                    PIDEventPoster.shared.post(pair.down, to: pid)
                    Thread.sleep(forTimeInterval: 0.008)
                }
                for pair in chordEvents.reversed() {
                    PIDEventPoster.shared.post(pair.up, to: pid)
                    Thread.sleep(forTimeInterval: 0.008)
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
