import SwiftUI
import AppKit
import Combine

@main
struct WhxxScreenshotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        // The menu bar item, toolbar and windows are managed by AppKit (see StatusBarController / Windows).
        Settings { SettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        NSApp.setActivationPolicy(.accessory)
        statusBar = StatusBarController()
        HotKeys.shared.registerAll()
        if CommandLine.arguments.contains("--update-now") {
            // Test hook: check and install the latest release without asking.
            Task {
                await Updater.shared.check()
                await MainActor.run {
                    if case .available(let r) = Updater.shared.phase { Updater.shared.install(r) }
                }
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { Updater.shared.checkInBackgroundIfDue() }
        }
        if CommandLine.arguments.contains("--show-toolbar") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { CaptureToolbar.shared.show() }
            // Debug: `--show-toolbar <png>` also renders the toolbar view to a file.
            if let i = CommandLine.arguments.firstIndex(of: "--show-toolbar"), i + 1 < CommandLine.arguments.count {
                let out = CommandLine.arguments[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if let v = NSApp.windows.first(where: { $0 is ToolbarPanel })?.contentView,
                       let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    }
                }
            }
        }

        // When the last window closes, drop the Dock icon – only the menu bar item remains.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let open = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }
                if open.isEmpty { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        if Recorder.shared.state == .recording { Recorder.shared.stop() }
    }

    static func becomeRegularApp() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Windows

enum Windows {
    private static var history: NSWindow?
    private static var settings: NSWindow?
    private static var updates: NSWindow?

    /// Opens the update window and checks GitHub Releases right away.
    static func checkForUpdates() {
        Task { await Updater.shared.check() }
        showUpdates()
    }

    static func showUpdates() {
        show(&updates, title: "Software Update", resizable: false, size: nil) {
            UpdateView()
        }
    }

    static func showHistory() {
        show(&history, title: "whxx_screenshot — History", resizable: true, size: NSSize(width: 860, height: 580)) {
            HistoryView()
        }
    }

    static func showSettings() {
        show(&settings, title: "whxx_screenshot — Settings", resizable: false, size: nil) {
            SettingsView()
        }
    }

    private static func show<V: View>(_ window: inout NSWindow?, title: String, resizable: Bool, size: NSSize?,
                                      @ViewBuilder content: () -> V) {
        if window == nil {
            let hc = NSHostingController(rootView: content())
            hc.sceneBridgingOptions = [.all]
            if !resizable { hc.sizingOptions = [.preferredContentSize] }
            let w = NSWindow(contentViewController: hc)
            w.title = title
            w.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
            w.isReleasedWhenClosed = false
            if let size { w.setContentSize(size) }
            w.center()
            window = w
        }
        AppDelegate.becomeRegularApp()
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Menu bar item

/// Left click → capture toolbar (or stop while recording). Right / ⌃ / ⌥ click → menu.
final class StatusBarController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var cancellables = Set<AnyCancellable>()

    override init() {
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.toolTip = "whxx_screenshot — click for capture options, right-click for menu"
        }
        Recorder.shared.$state
            .combineLatest(Recorder.shared.$elapsedText)
            .receive(on: RunLoop.main)
            .sink { [weak self] state, text in self?.update(recording: state == .recording, text: text) }
            .store(in: &cancellables)
    }

    private func update(recording: Bool, text: String) {
        guard let button = item.button else { return }
        let image = NSImage(systemSymbolName: recording ? "stop.circle.fill" : "camera.viewfinder",
                            accessibilityDescription: recording ? "Stop recording" : "whxx_screenshot")
        image?.isTemplate = true
        button.image = image
        button.title = recording ? " \(text)" : ""
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true

        if wantsMenu {
            showMenu()
        } else if Recorder.shared.state == .recording {
            Recorder.shared.stop()
        } else {
            CaptureToolbar.shared.toggle()
        }
    }

    private func showMenu() {
        CaptureToolbar.shared.close()
        item.menu = buildMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let recorder = Recorder.shared

        if recorder.state == .recording {
            menu.addItem(ActionItem("Stop Recording (\(recorder.elapsedText))", key: "5") { recorder.stop() })
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem("Show Capture Toolbar", key: "5") { CaptureToolbar.shared.show() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Capture Area", key: "4") { Screenshot.capture(.region, delay: 0.15) })
        menu.addItem(ActionItem("Capture Window") { Screenshot.capture(.window, delay: 0.15) })
        menu.addItem(ActionItem("Capture Full Screen", key: "3") { Screenshot.capture(.fullScreen, delay: 0.3) })
        if recorder.state == .idle {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Record Area…") { recorder.toggle(delay: 0.15) })
            menu.addItem(ActionItem("Record Full Screen") { recorder.recordScreen(delay: 0.15) })
        }
        menu.addItem(.separator())

        let recent = Library.shared.items.prefix(8)
        if !recent.isEmpty {
            let sub = NSMenu()
            for url in recent {
                let it = ActionItem(url.deletingPathExtension().lastPathComponent) { Clipboard.copy(url) }
                it.image = NSImage(systemSymbolName: url.isVideo ? "video" : "photo", accessibilityDescription: nil)
                sub.addItem(it)
            }
            let parent = NSMenuItem(title: "Recent (click to copy)", action: nil, keyEquivalent: "")
            parent.submenu = sub
            menu.addItem(parent)
        }
        menu.addItem(ActionItem("History…") { Windows.showHistory() })
        menu.addItem(ActionItem("Open Folder") { NSWorkspace.shared.open(Prefs.folderURL) })
        menu.addItem(ActionItem("Settings…") { Windows.showSettings() })
        menu.addItem(ActionItem("Check for Updates…") { Windows.checkForUpdates() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit whxx_screenshot") { NSApp.terminate(nil) })
        return menu
    }
}

/// NSMenuItem with a closure. `key` is shown as ⌘⇧<key> (display only – the global hotkeys do the work).
private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        if !key.isEmpty { keyEquivalentModifierMask = [.command, .shift] }
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}
