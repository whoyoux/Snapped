import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Historia

struct HistoryView: View {
    enum Filter: String, CaseIterable { case all = "Wszystko", images = "Zrzuty", videos = "Nagrania" }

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
                    "Pusto",
                    systemImage: "camera.viewfinder",
                    description: Text("⌘⇧4 – zrzut obszaru   ·   ⌘⇧3 – cały ekran   ·   ⌘⇧5 – nagranie obszaru")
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
                Picker("Filtr", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup {
                Button { Screenshot.capture(.region) } label: { Label("Obszar", systemImage: "rectangle.dashed") }
                    .help("Zrzut obszaru (⌘⇧4)")
                Button { Screenshot.capture(.fullScreen, delay: 0.2) } label: { Label("Ekran", systemImage: "display") }
                    .help("Zrzut całego ekranu (⌘⇧3)")
                Button { recorder.toggle() } label: {
                    Label(recorder.state == .recording ? "Stop" : "Nagraj",
                          systemImage: recorder.state == .recording ? "stop.circle.fill" : "record.circle")
                }
                .help("Nagraj obszar / zatrzymaj (⌘⇧5)")
                Button { NSWorkspace.shared.open(Prefs.folderURL) } label: { Label("Folder", systemImage: "folder") }
                    .help("Otwórz folder z plikami")
                Button { confirmClear = true } label: { Label("Wyczyść", systemImage: "clear") }
                    .help("Wyczyść historię (pliki zostają)")
                    .disabled(library.items.isEmpty)
            }
        }
        .confirmationDialog("Wyczyścić historię?", isPresented: $confirmClear) {
            Button("Wyczyść", role: .destructive) { library.clear() }
        } message: {
            Text("Pliki w folderze zostaną nietknięte – znikną tylko z tej listy.")
        }
        .onCopyCommand {
            if let selection { Clipboard.copy(selection); flash("Skopiowano") }
            return []
        }
        .onDeleteCommand { if let s = selection { library.moveToTrash(s); selection = nil } }
    }

    @ViewBuilder
    private func menu(for url: URL) -> some View {
        Button("Kopiuj") { Clipboard.copy(url); flash("Skopiowano") }
        Button("Otwórz") { NSWorkspace.shared.open(url) }
        Button("Pokaż w Finderze") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Divider()
        Button("Usuń z historii") { library.remove(url) }
        Button("Przenieś do kosza", role: .destructive) { library.moveToTrash(url) }
    }

    private func flash(_ text: String) {
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { toast = nil } }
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
                    .replacingOccurrences(of: "Zrzut ", with: "")
                    .replacingOccurrences(of: "Nagranie ", with: ""))
                    .lineLimit(1)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .task(id: url) { image = await ThumbCache.shared.thumbnail(for: url) }
    }
}

// MARK: - Ustawienia

struct SettingsView: View {
    @AppStorage(Prefs.copyToClipboard) private var copyToClipboard = true
    @AppStorage(Prefs.folderPath) private var folderPath = Prefs.defaultFolder
    @AppStorage(Prefs.playSound) private var playSound = true
    @AppStorage(Prefs.historyLimit) private var historyLimit = 300
    @AppStorage(Prefs.recordFPS) private var fps = 30
    @AppStorage(Prefs.recordShowsCursor) private var showsCursor = true
    @AppStorage(Prefs.recordSystemAudio) private var systemAudio = false
    @AppStorage(Prefs.recordMicrophone) private var microphone = false
    @ObservedObject private var hotKeys = HotKeys.shared

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var systemDisabled = SystemShortcuts.areDisabled
    @State private var hasScreenAccess = CGPreflightScreenCaptureAccess()

    var body: some View {
        Form {
            Section("Zapis") {
                LabeledContent("Folder") {
                    HStack {
                        Text(folderPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .lineLimit(1).truncationMode(.middle)
                        Button("Zmień…", action: pickFolder)
                        Button("Pokaż") { NSWorkspace.shared.open(Prefs.folderURL) }
                    }
                }
                Toggle("Kopiuj od razu do schowka", isOn: $copyToClipboard)
                Toggle("Dźwięki", isOn: $playSound)
                Stepper("Historia: ostatnie \(historyLimit) pozycji", value: $historyLimit, in: 20...2000, step: 20)
            }

            Section("Nagrywanie") {
                Picker("Klatki na sekundę", selection: $fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                Toggle("Pokazuj kursor", isOn: $showsCursor)
                Toggle("Dźwięk systemowy", isOn: $systemAudio)
                Toggle("Mikrofon", isOn: $microphone)
            }

            Section("Skróty klawiszowe") {
                Text("⌘⇧4 – zrzut obszaru (spacja = okno)  ·  ⌘⇧3 – cały ekran  ·  ⌘⇧5 – nagranie obszaru / stop")
                    .font(.callout)
                LabeledContent("Systemowe ⌘⇧3/4/5") {
                    HStack {
                        Text(systemDisabled ? "wyłączone – działa ta apka" : "włączone – przechwytuje system")
                            .foregroundStyle(systemDisabled ? .green : .orange)
                        Button(systemDisabled ? "Przywróć systemowe" : "Przejmij skróty") {
                            SystemShortcuts.set(enabled: systemDisabled)
                            systemDisabled = SystemShortcuts.areDisabled
                        }
                    }
                }
                if !hotKeys.failed.isEmpty {
                    Text("Nie udało się zarejestrować: \(hotKeys.failed.joined(separator: ", "))")
                        .foregroundStyle(.red).font(.caption)
                }
                Text("Jeśli po przejęciu skróty dalej otwierają systemowe narzędzie, wyloguj się i zaloguj ponownie.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("System") {
                LabeledContent("Nagrywanie ekranu") {
                    HStack {
                        Text(hasScreenAccess ? "dozwolone" : "brak uprawnienia")
                            .foregroundStyle(hasScreenAccess ? .green : .red)
                        if !hasScreenAccess {
                            Button("Nadaj…") {
                                CGRequestScreenCaptureAccess()
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                            }
                        }
                    }
                }
                Toggle("Uruchamiaj przy logowaniu", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                        catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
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
