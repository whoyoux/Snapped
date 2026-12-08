import AppKit

/// The app used to be called whxx_screenshot. Updating from those versions keeps the old bundle name,
/// so on first launch the bundle moves itself to Snapped.app next to it and relaunches (once, ~1 s).
enum AppRename {
    private static let oldName = "whxx_screenshot.app"
    private static let newName = "Snapped.app"

    /// Returns true if a relaunch was started and the app is about to quit.
    static func migrateIfNeeded() -> Bool {
        let current = Bundle.main.bundleURL
        guard current.lastPathComponent == oldName else { return false }
        let folder = current.deletingLastPathComponent()
        let target = folder.appendingPathComponent(newName)
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: folder.path), !fm.fileExists(atPath: target.path) else { return false }

        let work = URL.temporaryDirectory.appendingPathComponent("snapped-rename-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            // Same bundle at a new path: "old" and "new" are the same app, so the swap is a plain rename.
            try Updater.startSwapScript(in: work, pid: ProcessInfo.processInfo.processIdentifier,
                                        oldApp: current, newApp: work.appendingPathComponent("old.app"),
                                        target: target)
        } catch {
            NSLog("Snapped: rename failed: \(error)")
            return false
        }
        NSApp.terminate(nil)
        return true
    }
}
