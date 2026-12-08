import Foundation
import ServiceManagement

/// Launch at login (on by default). The preference is remembered, so turning it off in Settings sticks.
enum LoginItem {
    /// Called at every launch: registers the app as a login item unless the user turned it off.
    static func applyPreference() {
        guard UserDefaults.standard.bool(forKey: Prefs.launchAtLogin) else { return }
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }

    static func set(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Prefs.launchAtLogin)
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Login item: \(error)")
        }
    }
}
