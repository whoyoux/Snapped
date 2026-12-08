import AppKit

enum Prefs {
    static let copyToClipboard = "copyToClipboard"
    static let playSound = "playSound"
    static let folderPath = "folderPath"
    static let historyLimit = "historyLimit"
    static let recordFPS = "recordFPS"
    static let recordShowsCursor = "recordShowsCursor"
    static let recordShowsClicks = "recordShowsClicks"
    static let launchAtLogin = "launchAtLogin"
    static let screenshotFormat = "screenshotFormat"
    static let compressRecordings = "compressRecordings"
    static let recordSystemAudio = "recordSystemAudio"
    static let recordMicrophone = "recordMicrophone"

    static var defaultFolder: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Screenshots").path
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            copyToClipboard: true,
            playSound: true,
            folderPath: defaultFolder,
            historyLimit: 300,
            recordFPS: 30,
            recordShowsCursor: true,
            recordShowsClicks: true,
            launchAtLogin: true,
            screenshotFormat: "avif",
            compressRecordings: true,
            recordSystemAudio: false,
            recordMicrophone: false,
            Updater.autoCheckKey: true,
        ])
    }

    static var d: UserDefaults { .standard }

    /// Destination folder (created if missing).
    static var folderURL: URL {
        let path = (d.string(forKey: folderPath) ?? defaultFolder) as NSString
        let url = URL(fileURLWithPath: path.expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// New unique file URL, e.g. "Screenshot 2026-12-08 at 14.03.22.png".
    static func newFileURL(prefix: String, ext: String) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "\(prefix) \(f.string(from: Date()))"
        let folder = folderURL
        var url = folder.appendingPathComponent("\(base).\(ext)")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(i)).\(ext)")
            i += 1
        }
        return url
    }
}

extension Prefs {
    static func chooseFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = folderURL
        if panel.runModal() == .OK, let url = panel.url { d.set(url.path, forKey: folderPath) }
    }
}

enum Feedback {
    private static let shutterSound: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        return NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink")
    }()

    static func shutter() {
        guard Prefs.d.bool(forKey: Prefs.playSound) else { return }
        shutterSound?.stop()
        shutterSound?.play()
    }

    static func tink() {
        guard Prefs.d.bool(forKey: Prefs.playSound) else { return }
        NSSound(named: "Tink")?.play()
    }

    /// Shared finish step: add to history + copy to clipboard + sound.
    static func finished(_ url: URL, sound: () -> Void = shutter) {
        Library.shared.add(url)
        if Prefs.d.bool(forKey: Prefs.copyToClipboard) { Clipboard.copy(url) }
        sound()
    }

    static func alert(_ title: String, _ message: String, showPrivacy: Bool = false) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: "OK")
        if showPrivacy { a.addButton(withTitle: "Open Privacy Settings") }
        if a.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }
}
