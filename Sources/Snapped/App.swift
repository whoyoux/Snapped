import SwiftUI
import AppKit
import Combine

@main
struct SnappedApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        // The menu bar item, toolbar and windows are managed by AppKit (see StatusBarController / Windows).
        Settings { SettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController?
    private var windowCloseObserver: (any NSObjectProtocol)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if AppRename.migrateIfNeeded() { return }
        Prefs.registerDefaults()
        NSApp.setActivationPolicy(.accessory)
        statusBar = StatusBarController(recorder: .shared)
        HotKeys.shared.registerAll()
        LoginItem.applyPreference()
        Task {
            try? await Task.sleep(for: .seconds(5))
            Updater.shared.checkInBackgroundIfDue()
        }

        // When the last window closes, drop the Dock icon – only the menu bar item remains.
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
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
        NSApp.activate()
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
        show(&updates, title: "Software Update", resizable: false, size: nil) { UpdateView() }
    }

    static func showHistory() {
        show(&history, title: "Snapped — History", resizable: true, size: NSSize(width: 860, height: 580)) {
            HistoryView()
        }
    }

    static func showSettings() {
        show(&settings, title: "Snapped — Settings", resizable: false, size: nil) { SettingsView() }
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
    private let recorder: Recorder
    private var cancellables = Set<AnyCancellable>()

    init(recorder: Recorder) {
        self.recorder = recorder
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.toolTip = "Snapped — click for capture options, right-click for menu"
        }
        recorder.$state
            .combineLatest(recorder.$elapsedText)
            .receive(on: RunLoop.main)
            .sink { [weak self] state, text in
                MainActor.assumeIsolated { self?.update(state: state, text: text) }
            }
            .store(in: &cancellables)
    }

    private func update(state: Recorder.State, text: String) {
        guard let button = item.button else { return }
        let symbol = switch state {
        case .recording: "stop.circle.fill"
        case .finishing: "hourglass"
        default: "camera.viewfinder"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Snapped")
        image?.isTemplate = true
        button.image = image
        button.title = switch state {
        case .recording: " \(text)"
        case .finishing: " Saving…"
        default: ""
        }
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true

        if wantsMenu {
            showMenu()
        } else if recorder.state == .recording {
            recorder.stop()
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
        let recorder = self.recorder

        if recorder.state == .recording {
            menu.addItem(.action("Stop Recording (\(recorder.elapsedText))", key: HotKeys.digit(for: .toolbar)) { recorder.stop() })
            menu.addItem(.separator())
        }
        menu.addItem(.action("Show Capture Toolbar", key: HotKeys.digit(for: .toolbar)) { CaptureToolbar.shared.show() })
        menu.addItem(.separator())
        menu.addItem(.action("Capture Area", key: HotKeys.digit(for: .captureArea)) { Screenshot.capture(.region, delay: .milliseconds(150)) })
        menu.addItem(.action("Capture Window", key: HotKeys.digit(for: .captureWindow)) { Screenshot.capture(.window, delay: .milliseconds(150)) })
        menu.addItem(.action("Capture Full Screen", key: HotKeys.digit(for: .captureFullScreen)) { Screenshot.capture(.fullScreen, delay: .milliseconds(300)) })
        if recorder.state == .idle {
            menu.addItem(.separator())
            menu.addItem(.action("Record Area…", key: HotKeys.digit(for: .recordArea)) { recorder.toggle(delay: .milliseconds(150)) })
            menu.addItem(.action("Record Full Screen", key: HotKeys.digit(for: .recordFullScreen)) { recorder.recordScreen(delay: .milliseconds(150)) })
        }
        menu.addItem(.separator())

        let recent = Library.shared.items.prefix(8)
        if !recent.isEmpty {
            let sub = NSMenu()
            for url in recent {
                let item = NSMenuItem.action(url.deletingPathExtension().lastPathComponent) { Clipboard.copy(url) }
                item.image = NSImage(systemSymbolName: url.isVideo ? "video" : "photo", accessibilityDescription: nil)
                sub.addItem(item)
            }
            let parent = NSMenuItem(title: "Recent (click to copy)", action: nil, keyEquivalent: "")
            parent.submenu = sub
            menu.addItem(parent)
        }
        menu.addItem(.action("History…") { Windows.showHistory() })
        menu.addItem(.action("Open Folder") { NSWorkspace.shared.open(Prefs.folderURL) })
        menu.addItem(.action("Settings…") { Windows.showSettings() })
        menu.addItem(.action("Check for Updates…") { Windows.checkForUpdates() })
        menu.addItem(.separator())
        menu.addItem(.action("Quit Snapped") { NSApp.terminate(nil) })
        return menu
    }
}

extension NSMenuItem {
    /// Menu item running a closure. `key` is shown as ⌘⇧<key> (display only – the global hotkeys do the work).
    static func action(_ title: String, key: String = "", handler: @escaping () -> Void) -> NSMenuItem {
        let target = MenuAction(handler)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = [.command, .shift] }
        item.target = target
        item.representedObject = target // menu items hold their target weakly – keep it alive
        return item
    }
}

private final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func fire() { handler() }
}
