import AppKit

enum Prefs {
    static let copyToClipboard = "copyToClipboard"
    static let playSound = "playSound"
    static let folderPath = "folderPath"
    static let historyLimit = "historyLimit"
    static let recordFPS = "recordFPS"
    static let recordShowsCursor = "recordShowsCursor"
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
            recordSystemAudio: false,
            recordMicrophone: false,
        ])
    }

    static var d: UserDefaults { .standard }

    /// Folder docelowy (tworzony, jeśli nie istnieje).
    static var folderURL: URL {
        let path = (d.string(forKey: folderPath) ?? defaultFolder) as NSString
        let url = URL(fileURLWithPath: path.expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Nowa, unikalna ścieżka pliku, np. "Zrzut 2026-12-08 o 14.03.22.png".
    static func newFileURL(prefix: String, ext: String) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'o' HH.mm.ss"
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

    /// Wspólne zakończenie: do historii + do schowka + dźwięk.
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
        if showPrivacy { a.addButton(withTitle: "Otwórz ustawienia prywatności") }
        if a.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }
}
