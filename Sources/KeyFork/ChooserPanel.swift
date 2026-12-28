import AppKit
import SwiftUI
import KeyForkCore

@MainActor
final class ChooserViewModel: ObservableObject {
    @Published var combo: KeyCombo?
    @Published var frontmostAppName: String = ""
    @Published var candidates: [ShortcutCandidate] = []
    @Published var selectedIndex: Int = 0
    @Published var rememberForApp: Bool = false

    var onSelect: ((ShortcutCandidate, Bool) -> Void)?
    var onCancel: (() -> Void)?

    func configure(
        combo: KeyCombo,
        frontmostAppName: String,
        candidates: [ShortcutCandidate],
        onSelect: @escaping (ShortcutCandidate, Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.combo = combo
        self.frontmostAppName = frontmostAppName
        self.candidates = candidates
        self.selectedIndex = 0
        self.rememberForApp = false
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    func moveUp() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + candidates.count) % candidates.count
    }

    func moveDown() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % candidates.count
    }

    func confirmSelected() {
        guard candidates.indices.contains(selectedIndex) else { return }
        onSelect?(candidates[selectedIndex], rememberForApp)
    }

    func select(at index: Int) {
        guard candidates.indices.contains(index) else { return }
        selectedIndex = index
        onSelect?(candidates[index], rememberForApp)
    }

    func toggleRemember() {
        rememberForApp.toggle()
    }

    func cancel() {
        onCancel?()
    }
}

struct ChooserView: View {
    @ObservedObject var model: ChooserViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let combo = model.combo {
                    Text(combo.displayString)
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                }
                Text("检测到快捷键冲突，请选择触发目标")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text("Esc 取消")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(spacing: 6) {
                ForEach(Array(model.candidates.enumerated()), id: \.element.id) { index, candidate in
                    CandidateRow(
                        index: index,
                        candidate: candidate,
                        isSelected: index == model.selectedIndex
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.select(at: index)
                    }
                }
            }

            Divider()

            HStack {
                Toggle(isOn: $model.rememberForApp) {
                    Text(model.frontmostAppName.isEmpty
                         ? "记住此选择 (R)"
                         : "在「\(model.frontmostAppName)」中始终选此项 (R)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)

                Spacer()

                Text("1–\(model.candidates.count) 或 ↑↓ + ↵")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(width: 440)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
    }
}

private struct CandidateRow: View {
    let index: Int
    let candidate: ShortcutCandidate
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("\(index + 1)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .frame(width: 22, height: 22)
                .background(
                    isSelected ? Color.accentColor : Color.primary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .foregroundStyle(isSelected ? .white : .secondary)

            appIcon(for: candidate)
                .resizable()
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.appName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(candidate.actionTitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text(candidate.source.badgeLabel)
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.08), in: Capsule())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isSelected ? Color.accentColor.opacity(0.15) : Color.clear,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }

    private func appIcon(for candidate: ShortcutCandidate) -> Image {
        if let path = candidate.appPath {
            return Image(nsImage: NSWorkspace.shared.icon(forFile: path))
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate.bundleIdentifier) {
            return Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
        }
        return Image(systemName: "app.fill")
    }
}

@MainActor
final class ChooserPanelController {
    private let model = ChooserViewModel()
    private var panel: NSPanel?
    private var clickOutsideMonitor: Any?

    func show(
        combo: KeyCombo,
        frontmostAppName: String,
        candidates: [ShortcutCandidate],
        onSelect: @escaping (ShortcutCandidate, Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        model.configure(
            combo: combo,
            frontmostAppName: frontmostAppName,
            candidates: candidates,
            onSelect: { [weak self] candidate, remember in
                self?.hide()
                onSelect(candidate, remember)
            },
            onCancel: { [weak self] in
                self?.hide()
                onCancel()
            }
        )

        let panel = ensurePanel()
        let hostingView = NSHostingView(rootView: ChooserView(model: model))
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        panel.contentView = hostingView
        panel.setContentSize(fittingSize)

        positionCentered(panel)
        panel.orderFrontRegardless()

        removeClickMonitor()
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.model.cancel()
            }
        }
    }

    func handleKeyAction(_ action: ChooserKeyAction) {
        switch action {
        case .selectIndex(let idx): model.select(at: idx)
        case .moveUp: model.moveUp()
        case .moveDown: model.moveDown()
        case .confirm: model.confirmSelected()
        case .toggleRemember: model.toggleRemember()
        case .cancel: model.cancel()
        }
    }

    func hide() {
        removeClickMonitor()
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel { return existing }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        self.panel = p
        return p
    }

    private func positionCentered(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.minY + visible.height * 0.62 - size.height / 2
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    private func removeClickMonitor() {
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
    }
}
