import SwiftUI
import AppKit

@main
struct WhxxScreenshotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject private var recorder = Recorder.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
        } label: {
            if recorder.state == .recording {
                Text("\(Image(systemName: "record.circle.fill")) \(recorder.elapsedText)")
            } else {
                Image(systemName: "camera.viewfinder")
            }
        }

        Window("whxx_screenshot — History", id: "history") {
            HistoryView()
                .onAppear { AppDelegate.becomeRegularApp() }
        }
        .defaultSize(width: 860, height: 580)
        .defaultLaunchBehavior(.suppressed)

        Window("whxx_screenshot — Settings", id: "settings") {
            SettingsView()
                .onAppear { AppDelegate.becomeRegularApp() }
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        NSApp.setActivationPolicy(.accessory)
        HotKeys.shared.registerAll()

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

struct MenuContent: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var library = Library.shared
    @ObservedObject private var recorder = Recorder.shared

    var body: some View {
        if recorder.state == .recording {
            Button("Stop Recording (\(recorder.elapsedText))") { recorder.stop() }
                .keyboardShortcut("5", modifiers: [.command, .shift])
            Divider()
        }

        Button("Capture Area") { Screenshot.capture(.region, delay: 0.15) }
            .keyboardShortcut("4", modifiers: [.command, .shift])
        Button("Capture Window") { Screenshot.capture(.window, delay: 0.15) }
        Button("Capture Full Screen") { Screenshot.capture(.fullScreen, delay: 0.3) }
            .keyboardShortcut("3", modifiers: [.command, .shift])

        if recorder.state == .idle {
            Button("Record Area…") { recorder.toggle(delay: 0.15) }
                .keyboardShortcut("5", modifiers: [.command, .shift])
        }

        Divider()

        if !library.items.isEmpty {
            Menu("Recent (click to copy)") {
                ForEach(library.items.prefix(8), id: \.self) { url in
                    Button {
                        Clipboard.copy(url)
                    } label: {
                        Label(url.deletingPathExtension().lastPathComponent,
                              systemImage: url.isVideo ? "video" : "photo")
                    }
                }
            }
        }
        Button("History…") {
            openWindow(id: "history")
            AppDelegate.becomeRegularApp()
        }
        .keyboardShortcut("h")
        Button("Open Folder") { NSWorkspace.shared.open(Prefs.folderURL) }
        Button("Settings…") {
            openWindow(id: "settings")
            AppDelegate.becomeRegularApp()
        }
        .keyboardShortcut(",")

        Divider()
        Button("Quit whxx_screenshot") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
