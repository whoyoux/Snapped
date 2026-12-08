import SwiftUI
import AppKit

/// Floating capture toolbar (like macOS Screenshot): pick screenshot or recording, full screen / window / area.
/// Shown by clicking the menu bar icon or pressing ⌘⇧5. Esc or clicking elsewhere closes it.
final class CaptureToolbar: NSObject, NSWindowDelegate {
    static let shared = CaptureToolbar()
    private var panel: ToolbarPanel?

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { isVisible ? close() : show() }

    func show() {
        guard Recorder.shared.state == .idle, !RegionSelector.shared.isActive else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        let size = panel.contentView?.fittingSize ?? NSSize(width: 560, height: 70)
        let origin = NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 48)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    /// Close the toolbar, then run the action once it is off screen.
    func run(_ action: @escaping () -> Void) {
        close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: action)
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func makePanel() -> ToolbarPanel {
        let p = ToolbarPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 70),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.delegate = self
        p.onCancel = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: CaptureToolbarView(toolbar: self))
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        return p
    }
}

final class ToolbarPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

// MARK: - View

private struct CaptureToolbarView: View {
    let toolbar: CaptureToolbar

    @AppStorage(Prefs.copyToClipboard) private var copyToClipboard = true
    @AppStorage(Prefs.playSound) private var playSound = true
    @AppStorage(Prefs.folderPath) private var folderPath = Prefs.defaultFolder
    @AppStorage(Prefs.recordShowsCursor) private var showsCursor = true
    @AppStorage(Prefs.recordShowsClicks) private var showsClicks = true
    @AppStorage(Prefs.recordMicrophone) private var microphone = false
    @AppStorage(Prefs.recordSystemAudio) private var systemAudio = false
    @AppStorage(Prefs.recordFPS) private var fps = 30

    var body: some View {
        HStack(spacing: 2) {
            Button { toolbar.close() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
            .padding(.trailing, 6)

            ToolButton(icon: "display", title: "Full Screen", help: "Capture Entire Screen (⌘⇧3)") {
                toolbar.run { Screenshot.capture(.fullScreen) }
            }
            ToolButton(icon: "macwindow", title: "Window", help: "Capture Selected Window") {
                toolbar.run { Screenshot.capture(.window) }
            }
            ToolButton(icon: "rectangle.dashed", title: "Area", help: "Capture Selected Portion (⌘⇧4)") {
                toolbar.run { Screenshot.capture(.region) }
            }

            separator

            ToolButton(icon: "rectangle.inset.filled.badge.record", title: "Record Screen", help: "Record Entire Screen") {
                toolbar.run { Recorder.shared.recordScreen() }
            }
            ToolButton(icon: "rectangle.dashed.badge.record", title: "Record Area", help: "Record Selected Portion") {
                toolbar.run { Recorder.shared.toggle() }
            }

            separator

            optionsMenu
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
        .onExitCommand { toolbar.close() }
    }

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 36).padding(.horizontal, 6)
    }

    private var optionsMenu: some View {
        Menu {
            Section("Save to") {
                Text((folderPath as NSString).abbreviatingWithTildeInPath)
                Button("Choose Folder…") {
                    toolbar.close()
                    DispatchQueue.main.async { Prefs.chooseFolder() }
                }
                Button("Open Folder") { toolbar.run { NSWorkspace.shared.open(Prefs.folderURL) } }
            }
            Section("Options") {
                Toggle("Copy to Clipboard", isOn: $copyToClipboard)
                Toggle("Play Sounds", isOn: $playSound)
            }
            Section("Recording") {
                Toggle("Show Mouse Pointer", isOn: $showsCursor)
                Toggle("Show Mouse Clicks", isOn: $showsClicks)
                    .disabled(!showsCursor)
                Toggle("Record Microphone", isOn: $microphone)
                Toggle("Record System Audio", isOn: $systemAudio)
                Picker("Frame Rate", selection: $fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
            }
            Divider()
            Button("History…") { toolbar.run { Windows.showHistory() } }
            Button("Settings…") { toolbar.run { Windows.showSettings() } }
            Button("Check for Updates…") { toolbar.run { Windows.checkForUpdates() } }
        } label: {
            Text("Options  \(Image(systemName: "chevron.down"))")
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 6)
    }
}

private struct ToolButton: View {
    let icon: String
    let title: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .frame(height: 24)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .frame(width: 78, height: 52)
            .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(hover ? 0.14 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}
