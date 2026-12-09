import AppKit

/// UserDefaults keys and output locations. Plain values only, so usable from any isolation domain.
nonisolated enum Prefs {
    static let copyToClipboard = "copyToClipboard"
    static let playSound = "playSound"
    static let folderPath = "folderPath"
    static let historyLimit = "historyLimit"
    static let recordFPS = "recordFPS"
    static let recordShowsCursor = "recordShowsCursor"
    static let recordShowsClicks = "recordShowsClicks"
    static let recordSystemAudio = "recordSystemAudio"
    static let recordMicrophone = "recordMicrophone"
    static let launchAtLogin = "launchAtLogin"
    static let screenshotFormat = "screenshotImageFormat" // new key: JPEG became the default
    static let hudPosition = "hudPosition"
    static let hotKey3 = "hotKey3"
    static let hotKey4 = "hotKey4"
    static let hotKey5 = "hotKey5"
    static let compressRecordings = "compressRecordings"
    static let autoCheckUpdates = "autoCheckUpdates"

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
            recordSystemAudio: false,
            recordMicrophone: false,
            launchAtLogin: true,
            screenshotFormat: Compressor.ImageFormat.jpeg.rawValue,
            hudPosition: ActivityHUD.Position.bottomRight.rawValue,
            hotKey3: HotKeyAction.captureFullScreen.rawValue,
            hotKey4: HotKeyAction.captureArea.rawValue,
            hotKey5: HotKeyAction.toolbar.rawValue,
            compressRecordings: true,
            autoCheckUpdates: true,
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

    /// New unique file URL in the destination folder, e.g. "Screenshot 2026-12-08 at 14.03.22.jpg".
    static func newFileURL(prefix: String, ext: String) -> URL {
        let base = "\(prefix) \(Date().formatted(fileNameStyle))"
        let folder = folderURL
        var url = folder.appendingPathComponent("\(base).\(ext)")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(i)).\(ext)")
            i += 1
        }
        return url
    }

    private static let fileNameStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )
}

extension Prefs {
    @MainActor
    static func chooseFolder() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = folderURL
        if panel.runModal() == .OK, let url = panel.url { d.set(url.path, forKey: folderPath) }
    }
}

/// Sounds, alerts and the shared "capture finished" step.
enum Feedback {
    enum Sound { case shutter, tink }

    private static let shutterSound: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        return NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink")
    }()

    static func play(_ sound: Sound) {
        guard Prefs.d.bool(forKey: Prefs.playSound) else { return }
        switch sound {
        case .shutter:
            shutterSound?.stop()
            shutterSound?.play()
        case .tink:
            NSSound(named: "Tink")?.play()
        }
    }

    /// Add to history + copy to clipboard + sound.
    static func finished(_ url: URL, sound: Sound) {
        Library.shared.add(url)
        if Prefs.d.bool(forKey: Prefs.copyToClipboard) { Clipboard.copy(url) }
        play(sound)
    }

    static func alert(_ title: String, _ message: String, showPrivacy: Bool = false) {
        NSApp.activate()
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

/// Runs command-line tools without blocking any thread.
nonisolated enum ProcessRunner {
    /// Runs the executable and returns its exit status once it terminates.
    @discardableResult
    static func run(_ path: String, _ arguments: [String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }

    /// Starts the executable and returns immediately (it keeps running after we quit).
    static func launch(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
    }
}

/// Tiny append-only diagnostics log at ~/Library/Logs/Snapped.log (kept under ~200 KB).
nonisolated enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Snapped.log")

    static func write(_ message: String) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let line = "\(Date().ISO8601Format()) [\(version), macOS \(os)] \(message)\n"
        let fm = FileManager.default
        if let size = try? fm.attributesOfItem(atPath: url.path)[.size] as? Int, size > 200_000 {
            try? fm.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(line.utf8).write(to: url)
        }
    }

    /// "SCStreamErrorDomain -3821: …", including the underlying error if there is one.
    static func describe(_ error: any Error) -> String {
        let e = error as NSError
        var text = "\(e.domain) \(e.code): \(e.localizedDescription)"
        if let reason = e.localizedFailureReason { text += " (\(reason))" }
        if let under = e.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " ← \(under.domain) \(under.code): \(under.localizedDescription)"
        }
        return text
    }
}
