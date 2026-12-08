import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// Nagrywanie zaznaczonego obszaru ekranu (ScreenCaptureKit + SCRecordingOutput → .mp4).
final class Recorder: NSObject, ObservableObject, SCStreamDelegate, SCRecordingOutputDelegate {
    static let shared = Recorder()

    enum State { case idle, selecting, starting, recording, finishing }

    @Published private(set) var state: State = .idle
    @Published private(set) var elapsedText = "0:00"

    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var fileURL: URL?
    private var startedAt: Date?
    private var timer: Timer?
    private var overlay: RecordingOverlay?

    /// ⌘⇧5: start (zaznacz obszar) albo stop.
    func toggle(delay: TimeInterval = 0) {
        switch state {
        case .idle:
            state = .selecting
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.selectAndStart() }
        case .recording:
            stop()
        default:
            break
        }
    }

    private func selectAndStart() {
        RegionSelector.shared.select(hint: "Nagrywanie: przeciągnij, aby zaznaczyć obszar  ·  klik = cały ekran  ·  Esc = anuluj") { [weak self] sel in
            guard let self else { return }
            guard let sel else { self.state = .idle; return }
            self.state = .starting
            Task {
                do {
                    try await self.start(sel)
                } catch {
                    await MainActor.run { self.fail(error) }
                }
            }
        }
    }

    private func start(_ sel: RegionSelection) async throws {
        let d = Prefs.d
        let wantsMic = d.bool(forKey: Prefs.recordMicrophone)
        if wantsMic, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            await MainActor.run {
                Feedback.alert("Brak dostępu do mikrofonu", "Nagrywam bez mikrofonu. Dostęp nadasz w Ustawieniach systemowych → Prywatność → Mikrofon.")
            }
        }
        let micAllowed = wantsMic && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == sel.displayID }) ?? content.displays.first else {
            throw RecorderError.noDisplay
        }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])

        let cfg = SCStreamConfiguration()
        cfg.sourceRect = sel.rect
        var w = sel.rect.width * sel.scale
        var h = sel.rect.height * sel.scale
        let maxSide: CGFloat = 3840 // limit H.264
        if max(w, h) > maxSide {
            let k = maxSide / max(w, h)
            w *= k; h *= k
        }
        cfg.width = Int(w) & ~1   // H.264 wymaga parzystych wymiarów
        cfg.height = Int(h) & ~1
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, d.integer(forKey: Prefs.recordFPS))))
        cfg.showsCursor = d.bool(forKey: Prefs.recordShowsCursor)
        cfg.capturesAudio = d.bool(forKey: Prefs.recordSystemAudio)
        cfg.excludesCurrentProcessAudio = true
        cfg.captureMicrophone = micAllowed
        cfg.queueDepth = 6

        let url = Prefs.newFileURL(prefix: "Nagranie", ext: "mp4")
        let rc = SCRecordingOutputConfiguration()
        rc.outputURL = url
        rc.outputFileType = .mp4
        rc.videoCodecType = .h264

        let out = SCRecordingOutput(configuration: rc, delegate: self)
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addRecordingOutput(out)
        try await s.startCapture()

        await MainActor.run {
            self.stream = s
            self.output = out
            self.fileURL = url
            self.startedAt = Date()
            self.state = .recording
            self.elapsedText = "0:00"
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in Recorder.shared.tick() }
            self.overlay = RecordingOverlay(rect: sel.globalRect)
            Feedback.tink()
        }
    }

    func stop() {
        guard state == .recording, let s = stream else { return }
        state = .finishing
        timer?.invalidate()
        overlay?.close()
        overlay = nil
        Task {
            if let out = output { try? s.removeRecordingOutput(out) }
            try? await s.stopCapture()
            // Awaryjnie, gdyby delegat nie zgłosił końca zapisu.
            try? await Task.sleep(for: .seconds(4))
            await MainActor.run { self.finishRecording() }
        }
    }

    private func tick() {
        guard let startedAt else { return }
        let t = Int(Date().timeIntervalSince(startedAt))
        elapsedText = String(format: "%d:%02d", t / 60, t % 60)
    }

    private func finishRecording() {
        guard let url = fileURL else { return } // już zakończone
        fileURL = nil
        stream = nil
        output = nil
        timer?.invalidate()
        overlay?.close()
        overlay = nil
        state = .idle

        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > 0 {
            Feedback.finished(url, sound: Feedback.tink)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func fail(_ error: Error) {
        timer?.invalidate()
        overlay?.close()
        overlay = nil
        stream = nil
        output = nil
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
        state = .idle
        let denied = !CGPreflightScreenCaptureAccess()
        Feedback.alert("Nie udało się nagrać",
                       denied ? "Aplikacja nie ma uprawnienia do nagrywania ekranu." : error.localizedDescription,
                       showPrivacy: denied)
    }

    // MARK: SCRecordingOutputDelegate

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async { self.finishRecording() }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        DispatchQueue.main.async { self.fail(error) }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // np. użytkownik zatrzymał udostępnianie z systemowego wskaźnika
        DispatchQueue.main.async {
            if self.state == .recording { self.stop() }
        }
    }
}

enum RecorderError: LocalizedError {
    case noDisplay
    var errorDescription: String? { "Nie znaleziono ekranu do nagrania." }
}

/// Czerwona ramka wokół nagrywanego obszaru + pływający przycisk „Stop”.
/// Okna naszej aplikacji są wykluczone z nagrania, więc nie pojawią się na filmie.
final class RecordingOverlay {
    private let border: NSWindow
    private let panel: NSPanel

    init(rect: NSRect) {
        let outset = rect.insetBy(dx: -3, dy: -3)
        border = NSWindow(contentRect: outset, styleMask: .borderless, backing: .buffered, defer: false)
        border.isOpaque = false
        border.backgroundColor = .clear
        border.hasShadow = false
        border.ignoresMouseEvents = true
        border.level = .statusBar
        border.isReleasedWhenClosed = false
        border.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        border.contentView = BorderView()
        border.orderFrontRegardless()

        let size = NSSize(width: 150, height: 34)
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main!
        var origin = NSPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 10)
        if origin.y < screen.visibleFrame.minY { origin.y = rect.minY + 10 } // brak miejsca pod spodem → w środku
        origin.x = min(max(origin.x, screen.frame.minX + 4), screen.frame.maxX - size.width - 4)

        panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: StopPill())
        panel.orderFrontRegardless()
    }

    func close() {
        border.orderOut(nil)
        panel.orderOut(nil)
    }

    private final class BorderView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            path.lineWidth = 2
            path.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.systemRed.setStroke()
            path.stroke()
        }
    }
}

private struct StopPill: View {
    @ObservedObject private var recorder = Recorder.shared

    var body: some View {
        Button {
            recorder.stop()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "stop.fill").foregroundStyle(.red)
                Text("Stop  \(recorder.elapsedText)").monospacedDigit().fontWeight(.semibold)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Zatrzymaj nagrywanie (⌘⇧5)")
    }
}
