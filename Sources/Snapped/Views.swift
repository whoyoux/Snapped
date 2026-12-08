import SwiftUI
import AppKit
import ServiceManagement

// MARK: - History

struct HistoryView: View {
    enum Filter: String, CaseIterable { case all = "All", images = "Screenshots", videos = "Recordings" }

    @ObservedObject private var library = Library.shared
    @ObservedObject private var recorder = Recorder.shared
    @State private var selection: URL?
    @State private var filter: Filter = .all
    @State private var toast: String?
    @State private var confirmClear = false

    private let columns = [GridItem(.adaptive(minimum: 190), spacing: 14)]

    private var visible: [URL] {
        switch filter {
        case .all: library.items
        case .images: library.items.filter { !$0.isVideo }
        case .videos: library.items.filter(\.isVideo)
        }
    }

    var body: some View {
        Group {
            if visible.isEmpty {
                ContentUnavailableView(
                    "Nothing here yet",
                    systemImage: "camera.viewfinder",
                    description: Text("Use the menu bar icon or the shortcuts set in Settings.")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(visible, id: \.self) { url in
                            ThumbView(url: url, selected: selection == url)
                                .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
                                .onTapGesture { selection = url }
                                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                                .contextMenu { menu(for: url) }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 360)
        .onAppear { library.refresh() }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 18)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup {
                Button { Screenshot.capture(.region) } label: { Label("Area", systemImage: "rectangle.dashed") }
                    .help("Capture area" + HotKeys.hint(for: .captureArea))
                Button { Screenshot.capture(.fullScreen, delay: .milliseconds(200)) } label: { Label("Screen", systemImage: "display") }
                    .help("Capture full screen" + HotKeys.hint(for: .captureFullScreen))
                Button { recorder.toggle() } label: {
                    Label(recorder.state == .recording ? "Stop" : "Record",
                          systemImage: recorder.state == .recording ? "stop.circle.fill" : "record.circle")
                }
                .help("Record area / stop" + HotKeys.hint(for: .recordArea))
                Button { NSWorkspace.shared.open(Prefs.folderURL) } label: { Label("Folder", systemImage: "folder") }
                    .help("Open the output folder")
                Button { confirmClear = true } label: { Label("Clear", systemImage: "clear") }
                    .help("Clear history (files are kept)")
                    .disabled(library.items.isEmpty)
            }
        }
        .confirmationDialog("Clear history?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { library.clear() }
        } message: {
            Text("Files in the folder stay untouched – they only disappear from this list.")
        }
        .onCopyCommand {
            if let selection { Clipboard.copy(selection); flash("Copied") }
            return []
        }
        .onDeleteCommand { if let s = selection { library.moveToTrash(s); selection = nil } }
    }

    @ViewBuilder
    private func menu(for url: URL) -> some View {
        Button("Copy") { Clipboard.copy(url); flash("Copied") }
        Button("Open") { NSWorkspace.shared.open(url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Divider()
        Button("Remove from History") { library.remove(url) }
        Button("Move to Trash", role: .destructive) { library.moveToTrash(url) }
    }

    private func flash(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation { toast = nil }
        }
    }
}

struct ThumbView: View {
    let url: URL
    let selected: Bool
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.3))
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(6)
                } else {
                    ProgressView().controlSize(.small)
                }
                if url.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white, .black.opacity(0.5))
                }
            }
            .frame(height: 130)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(selected ? Color.accentColor : (hover ? Color.secondary.opacity(0.4) : .clear), lineWidth: 2)
            )
            HStack(spacing: 4) {
                Image(systemName: url.isVideo ? "video" : "photo")
                Text(url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "Screenshot ", with: "")
                    .replacingOccurrences(of: "Recording ", with: ""))
                    .lineLimit(1)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .task(id: url) { image = await ThumbCache.shared.thumbnail(for: url) }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage(Prefs.copyToClipboard) private var copyToClipboard = true
    @AppStorage(Prefs.folderPath) private var folderPath = Prefs.defaultFolder
    @AppStorage(Prefs.playSound) private var playSound = true
    @AppStorage(Prefs.historyLimit) private var historyLimit = 300
    @AppStorage(Prefs.recordFPS) private var fps = 30
    @AppStorage(Prefs.recordShowsCursor) private var showsCursor = true
    @AppStorage(Prefs.recordShowsClicks) private var showsClicks = true
    @AppStorage(Prefs.recordSystemAudio) private var systemAudio = false
    @AppStorage(Prefs.recordMicrophone) private var microphone = false
    @ObservedObject private var hotKeys = HotKeys.shared
    @AppStorage(Prefs.autoCheckUpdates) private var autoCheckUpdates = true

    @AppStorage(Prefs.launchAtLogin) private var launchAtLogin = true
    @AppStorage(Prefs.screenshotFormat) private var screenshotFormat = "jpeg"
    @AppStorage(Prefs.hudPosition) private var hudPosition = ActivityHUD.Position.bottomRight.rawValue
    @AppStorage(Prefs.compressRecordings) private var compressRecordings = true
    @State private var systemDisabled = SystemShortcuts.areDisabled
    @State private var hasScreenAccess = CGPreflightScreenCaptureAccess()

    var body: some View {
        Form {
            Section("Output") {
                LabeledContent("Folder") {
                    HStack {
                        Text(folderPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .lineLimit(1).truncationMode(.middle)
                        Button("Change…", action: pickFolder)
                        Button("Show") { NSWorkspace.shared.open(Prefs.folderURL) }
                    }
                }
                Picker("Screenshot format", selection: $screenshotFormat) {
                    ForEach(Compressor.ImageFormat.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Compress recordings (MP4 · H.264, visually lossless)", isOn: $compressRecordings)
                Picker("Progress indicator", selection: $hudPosition) {
                    ForEach(ActivityHUD.Position.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Copy to clipboard automatically", isOn: $copyToClipboard)
                Toggle("Sounds", isOn: $playSound)
                Stepper("History: keep last \(historyLimit) items", value: $historyLimit, in: 20...2000, step: 20)
            }

            Section("Recording") {
                Picker("Frame rate", selection: $fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                Toggle("Show cursor", isOn: $showsCursor)
                Toggle("Show mouse clicks", isOn: $showsClicks)
                    .disabled(!showsCursor)
                Toggle("System audio", isOn: $systemAudio)
                Toggle("Microphone", isOn: $microphone)
            }

            Section("Keyboard Shortcuts") {
                ForEach(HotKeys.slots) { slot in
                    HotKeyPicker(slot: slot)
                }
                Text("A keyboard's Print Screen key usually sends ⌘⇧4. Toolbar and record shortcuts stop a running recording.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("System ⌘⇧3/4/5") {
                    HStack {
                        Text(systemDisabled ? "disabled – handled by this app" : "enabled – macOS takes them")
                            .foregroundStyle(systemDisabled ? .green : .orange)
                        Button(systemDisabled ? "Restore System Shortcuts" : "Take Over Shortcuts") {
                            Task {
                                await SystemShortcuts.set(enabled: systemDisabled)
                                systemDisabled = SystemShortcuts.areDisabled
                            }
                        }
                    }
                }
                if !hotKeys.failed.isEmpty {
                    Text("Could not register: \(hotKeys.failed.joined(separator: ", "))")
                        .foregroundStyle(.red).font(.caption)
                }
                Text("If the shortcuts still open the system tool after taking over, log out and back in.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("System") {
                LabeledContent("Screen Recording") {
                    HStack {
                        Text(hasScreenAccess ? "granted" : "not granted")
                            .foregroundStyle(hasScreenAccess ? .green : .red)
                        if !hasScreenAccess {
                            Button("Grant…") {
                                CGRequestScreenCaptureAccess()
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                            }
                        }
                    }
                }
                LabeledContent("Version") {
                    HStack {
                        Text(Updater.shared.currentVersion)
                        Button("Check for Updates…") { Windows.checkForUpdates() }
                    }
                }
                Toggle("Automatically check for updates", isOn: $autoCheckUpdates)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        LoginItem.set(on)
                    }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            hasScreenAccess = CGPreflightScreenCaptureAccess()
            systemDisabled = SystemShortcuts.areDisabled
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Prefs.folderURL
        if panel.runModal() == .OK, let url = panel.url { folderPath = url.path }
    }
}

private struct HotKeyPicker: View {
    let slot: HotKeys.Slot
    @AppStorage private var action: String

    init(slot: HotKeys.Slot) {
        self.slot = slot
        _action = AppStorage(wrappedValue: slot.action.rawValue, slot.pref)
    }

    var body: some View {
        Picker(slot.label, selection: $action) {
            ForEach(HotKeyAction.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .onChange(of: action) { HotKeys.shared.registerAll() }
    }
}
