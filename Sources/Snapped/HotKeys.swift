import AppKit
import Carbon.HIToolbox

/// What a global shortcut does. Each of ⌘⇧3/4/5 can be mapped to any action in Settings
/// (handy for keyboards whose Print Screen key sends ⌘⇧4).
enum HotKeyAction: String, CaseIterable, Identifiable {
    case captureArea, captureFullScreen, captureWindow, toolbar, recordArea, recordFullScreen, nothing

    var id: String { rawValue }
    var title: String {
        switch self {
        case .captureArea: "Capture Area"
        case .captureFullScreen: "Capture Full Screen"
        case .captureWindow: "Capture Window"
        case .toolbar: "Show Capture Toolbar"
        case .recordArea: "Record Area"
        case .recordFullScreen: "Record Full Screen"
        case .nothing: "Nothing (leave to macOS)"
        }
    }

    func perform() {
        let recorder = Recorder.shared
        // While recording, the toolbar / record shortcuts stop the recording.
        if recorder.state == .recording, [.toolbar, .recordArea, .recordFullScreen].contains(self) {
            recorder.stop()
            return
        }
        switch self {
        case .captureArea: Screenshot.capture(.region)
        case .captureFullScreen: Screenshot.capture(.fullScreen)
        case .captureWindow: Screenshot.capture(.window)
        case .toolbar: CaptureToolbar.shared.toggle()
        case .recordArea: recorder.toggle()
        case .recordFullScreen: recorder.recordScreen()
        case .nothing: break
        }
    }
}

/// Global shortcuts (Carbon RegisterEventHotKey – no Accessibility permission needed).
/// Defaults: ⌘⇧3 full screen · ⌘⇧4 area · ⌘⇧5 capture toolbar.
final class HotKeys: ObservableObject {
    static let shared = HotKeys()

    struct Slot: Identifiable {
        let id: UInt32
        let key: Int
        let digit: String
        let pref: String
        var label: String { "⌘⇧\(digit)" }
        var action: HotKeyAction {
            HotKeyAction(rawValue: Prefs.d.string(forKey: pref) ?? "") ?? .nothing
        }
    }

    static let slots = [
        Slot(id: 3, key: kVK_ANSI_3, digit: "3", pref: Prefs.hotKey3),
        Slot(id: 4, key: kVK_ANSI_4, digit: "4", pref: Prefs.hotKey4),
        Slot(id: 5, key: kVK_ANSI_5, digit: "5", pref: Prefs.hotKey5),
    ]

    /// Digit of the first shortcut mapped to `action` ("" if none) – shown next to menu items.
    static func digit(for action: HotKeyAction) -> String {
        slots.first { $0.action == action }?.digit ?? ""
    }

    /// " (⌘⇧4)" for the shortcut mapped to `action`, or "" – for tooltips.
    static func hint(for action: HotKeyAction) -> String {
        let d = digit(for: action)
        return d.isEmpty ? "" : " (⌘⇧\(d))"
    }

    @Published private(set) var failed: [String] = []
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var installed = false

    func registerAll() {
        installHandler()
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        var failed: [String] = []
        for d in Self.slots where d.action != .nothing {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x534E_4150), id: d.id) // 'SNAP'
            let status = RegisterEventHotKey(UInt32(d.key), UInt32(cmdKey | shiftKey), hkID,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs[d.id] = ref } else { failed.append(d.label) }
        }
        self.failed = failed
    }

    fileprivate func fire(_ id: UInt32) {
        Self.slots.first { $0.id == id }?.action.perform()
    }

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // C callback: runs outside Swift concurrency, so hop to the main actor explicitly.
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            Task { @MainActor in HotKeys.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// Enables/disables the system screenshot shortcuts so they don't swallow ⌘⇧3/4/5.
enum SystemShortcuts {
    // ids in com.apple.symbolichotkeys: 28 = ⌘⇧3, 30 = ⌘⇧4, 184 = ⌘⇧5
    private static let entries: [(id: Int, ascii: Int, key: Int)] = [(28, 51, 20), (30, 52, 21), (184, 53, 23)]
    private static let cmdShift = 1_179_648

    static var areDisabled: Bool {
        guard let dict = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys") else { return false }
        return entries.allSatisfy { e in
            (dict["\(e.id)"] as? [String: Any])?["enabled"] as? Bool == false
        }
    }

    static func set(enabled: Bool) async {
        for e in entries {
            let plist = """
            <dict><key>enabled</key><\(enabled ? "true" : "false")/><key>value</key><dict>\
            <key>parameters</key><array><integer>\(e.ascii)</integer><integer>\(e.key)</integer>\
            <integer>\(cmdShift)</integer></array><key>type</key><string>standard</string></dict></dict>
            """
            await run("/usr/bin/defaults", ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys",
                                            "-dict-add", "\(e.id)", plist])
        }
        await run("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])
        HotKeys.shared.registerAll()
    }

    private static func run(_ path: String, _ args: [String]) async {
        guard FileManager.default.isExecutableFile(atPath: path) else { return }
        _ = try? await ProcessRunner.run(path, args)
    }
}
