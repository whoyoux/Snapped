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

        Window("whxx_screenshot – historia", id: "history") {
            HistoryView()
                .onAppear { AppDelegate.becomeRegularApp() }
        }
        .defaultSize(width: 860, height: 580)
        .defaultLaunchBehavior(.suppressed)

        Window("whxx_screenshot – ustawienia", id: "settings") {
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

        // Po zamknięciu ostatniego okna znikamy z Docka – zostaje ikonka w pasku menu.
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
            Button("Zatrzymaj nagrywanie (\(recorder.elapsedText))") { recorder.stop() }
                .keyboardShortcut("5", modifiers: [.command, .shift])
            Divider()
        }

        Button("Zrzut obszaru") { Screenshot.capture(.region, delay: 0.15) }
            .keyboardShortcut("4", modifiers: [.command, .shift])
        Button("Zrzut okna") { Screenshot.capture(.window, delay: 0.15) }
        Button("Zrzut całego ekranu") { Screenshot.capture(.fullScreen, delay: 0.3) }
            .keyboardShortcut("3", modifiers: [.command, .shift])

        if recorder.state == .idle {
            Button("Nagraj obszar…") { recorder.toggle(delay: 0.15) }
                .keyboardShortcut("5", modifiers: [.command, .shift])
        }

        Divider()

        if !library.items.isEmpty {
            Menu("Ostatnie (klik = kopiuj)") {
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
        Button("Historia…") {
            openWindow(id: "history")
            AppDelegate.becomeRegularApp()
        }
        .keyboardShortcut("h")
        Button("Otwórz folder") { NSWorkspace.shared.open(Prefs.folderURL) }
        Button("Ustawienia…") {
            openWindow(id: "settings")
            AppDelegate.becomeRegularApp()
        }
        .keyboardShortcut(",")

        Divider()
        Button("Zakończ") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
