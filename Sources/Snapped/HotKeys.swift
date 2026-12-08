import AppKit
import Carbon.HIToolbox

/// Global shortcuts (Carbon RegisterEventHotKey – no Accessibility permission needed):
/// ⌘⇧3 full screen · ⌘⇧4 area · ⌘⇧5 capture toolbar (stops a running recording)
final class HotKeys: ObservableObject {
    static let shared = HotKeys()

    @Published private(set) var failed: [String] = []
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var installed = false

    private struct Def { let id: UInt32; let key: Int; let label: String; let action: () -> Void }
    private lazy var defs: [Def] = [
        Def(id: 3, key: kVK_ANSI_3, label: "⌘⇧3") { Screenshot.capture(.fullScreen) },
        Def(id: 4, key: kVK_ANSI_4, label: "⌘⇧4") { Screenshot.capture(.region) },
        Def(id: 5, key: kVK_ANSI_5, label: "⌘⇧5") {
            if Recorder.shared.state == .recording { Recorder.shared.stop() } else { CaptureToolbar.shared.toggle() }
        },
    ]

    func registerAll() {
        installHandler()
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        var failed: [String] = []
        for d in defs {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x534E_4150), id: d.id) // 'SNAP'
            let status = RegisterEventHotKey(UInt32(d.key), UInt32(cmdKey | shiftKey), hkID,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs[d.id] = ref } else { failed.append(d.label) }
        }
        self.failed = failed
    }

    fileprivate func fire(_ id: UInt32) {
        defs.first { $0.id == id }?.action()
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
