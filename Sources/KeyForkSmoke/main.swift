import Foundation
import KeyForkCore

func assertEq<T: Equatable>(_ a: T, _ b: T, _ msg: String) {
    if a != b {
        fputs("FAIL: \(msg) (got \(a), expected \(b))\n", stderr)
        exit(1)
    }
}

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

// 1. Clipy plist JSON parser
do {
    let json = #"{"key":"l","doubledModifiers":false,"modifiers":256}"#.data(using: .utf8)!
    let mainJson = #"{"key":"v","doubledModifiers":false,"modifiers":768}"#.data(using: .utf8)!
    let dict: [String: Any] = [
        "historyKeyCombo": json,
        "mainKeyCombo": mainJson,
        "clearHistoryKeyCombo": "null".data(using: .utf8)!
    ]
    let candidates = ClipyScanner.parse(plistDict: dict)
    assertEq(candidates.count, 2, "Clipy parser count")
    let history = candidates.first(where: { $0.actionTitle.contains("剪贴板历史") })
    assertEq(history?.keyCombo.displayString, "⌘L", "Clipy history combo")
    assertEq(history?.dispatch, .globalPassthrough, "Clipy dispatch")
    let main = candidates.first(where: { $0.actionTitle.contains("主菜单") })
    assertEq(main?.keyCombo.displayString, "⇧⌘V", "Clipy main combo")
    print("PASS: testClipyScannerParsesCmdLHistoryCombo")
}

// 2. Conflict engine: DSH vs Clipy Cmd+L + remember choice + passthrough in Finder
do {
    let clipyData = #"{"key":"l","doubledModifiers":false,"modifiers":256}"#.data(using: .utf8)!
    let clipyCandidates = ClipyScanner.parse(plistDict: ["historyKeyCombo": clipyData])
    let engine = ConflictEngine(
        customRules: ConfigStore.defaultRules,
        remembered: [:],
        globalCandidates: clipyCandidates
    )
    let cmdL = KeyCombo(keyCode: 37, modifiers: .command)
    let dshFront = FrontmostAppContext(pid: 12345, appName: "DeepSeek Harness", bundleIdentifier: "com.deepseek.dsh")

    let res1 = engine.resolve(combo: cmdL, frontmost: dshFront)
    guard case .conflict(let list) = res1 else {
        fputs("FAIL: Expected conflict, got \(res1)\n", stderr)
        exit(1)
    }
    assertEq(list.count, 2, "Conflict candidate count")
    assertEq(list[0].bundleIdentifier, "com.deepseek.dsh", "First candidate DSH")
    assertEq(list[0].dispatch, .frontmostPid(pid: 12345), "DSH dispatch strategy")
    assertEq(list[1].bundleIdentifier, "com.clipy-app.Clipy", "Second candidate Clipy")
    assertEq(list[1].dispatch, .globalPassthrough, "Clipy dispatch strategy")

    engine.remember(choice: RememberedChoice(
        frontmostBundleId: dshFront.bundleIdentifier,
        comboID: cmdL.canonicalID,
        preferredCandidateID: list[0].id,
        preferredAppName: list[0].appName,
        comboDisplay: cmdL.displayString
    ))
    let res2 = engine.resolve(combo: cmdL, frontmost: dshFront)
    guard case .autoDispatch(let preferred) = res2 else {
        fputs("FAIL: Expected autoDispatch, got \(res2)\n", stderr)
        exit(1)
    }
    assertEq(preferred.bundleIdentifier, "com.deepseek.dsh", "Remembered DSH")

    let finder = FrontmostAppContext(pid: 99, appName: "Finder", bundleIdentifier: "com.apple.finder")
    assertEq(engine.resolve(combo: cmdL, frontmost: finder), .passthrough, "Finder passthrough")
    print("PASS: testConflictEngineDSHVsClipy")
}

// 3. AX menu modifiers conversion
do {
    assertEq(KeyModifiers.fromAXMenuModifiers(0), [.command], "AX 0")
    assertEq(KeyModifiers.fromAXMenuModifiers(1), [.command, .shift], "AX 1")
    assertEq(KeyModifiers.fromAXMenuModifiers(2), [.command, .option], "AX 2")
    assertEq(KeyModifiers.fromAXMenuModifiers(4), [.command, .control], "AX 4")
    assertEq(KeyModifiers.fromAXMenuModifiers(8), [], "AX 8")
    assertEq(KeyModifiers.fromAXMenuModifiers(8 | 4), [.control], "AX 12")
    print("PASS: testAXMenuModifiersConversion")
}

// 4. Live local Clipy plist smoke scan
do {
    let live = ClipyScanner.scanLive(runningBundleIDs: [ClipyScanner.bundleIdentifier], includeStopped: true)
    assertTrue(!live.isEmpty, "Live Clipy plist should yield at least 1 shortcut on this machine")
    let displays = live.map { "\($0.keyCombo.displayString) (\($0.actionTitle))" }
    print("PASS: liveLocalClipySmokeScan -> \(displays.joined(separator: ", "))")
    assertTrue(live.contains(where: { $0.keyCombo.displayString == "⌘L" }), "Live Clipy should contain ⌘L")
}

print("ALL SMOKE TESTS PASSED")
