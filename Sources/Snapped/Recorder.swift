import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// Records a selected screen area (ScreenCaptureKit + SCRecordingOutput → .mp4).
final class Recorder: NSObject, ObservableObject {
    static let shared = Recorder()

    enum State { case idle, selecting, starting, recording, finishing }

    @Published private(set) var state: State = .idle
    @Published private(set) var elapsedText = "0:00"

    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var fileURL: URL?
    private var ticker: Task<Void, Never>?
    private var overlay: RecordingOverlay?
    private var clickOverlay: ClickOverlay?

    /// Start recording a selected area, or stop the current recording.
    func toggle(delay: Duration = .zero) {
        switch state {
        case .idle:
            state = .selecting
            Task {
                try? await Task.sleep(for: delay)
                selectAndStart()
            }
        case .recording:
            stop()
        default:
            break
        }
    }

    /// Records the whole screen under the mouse cursor (no area selection).
    func recordScreen(delay: Duration = .zero) {
        guard state == .idle else { return }
        state = .selecting
        Task {
            try? await Task.sleep(for: delay)
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
            begin(RegionSelection(displayID: screen.displayID, rect: CGRect(origin: .zero, size: screen.frame.size),
                                  globalRect: screen.frame, scale: screen.backingScaleFactor))
        }
    }

    private func selectAndStart() {
        RegionSelector.shared.select(hint: "Record: drag to select an area  ·  click = full screen  ·  Esc = cancel") { sel in
            guard let sel else { self.state = .idle; return }
            self.begin(sel)
        }
    }

    private func begin(_ sel: RegionSelection) {
        state = .starting
        Task {
            do {
                try await start(sel)
            } catch {
                fail(error)
            }
        }
    }

    private func start(_ sel: RegionSelection) async throws {
        let d = Prefs.d
        let wantsMic = d.bool(forKey: Prefs.recordMicrophone)
        if wantsMic, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            Feedback.alert("No microphone access",
                           "Recording without the microphone. Grant access in System Settings → Privacy & Security → Microphone.")
        }
        let micAllowed = wantsMic && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

        // Click highlights are drawn in our own transparent window. It must be on screen before we
        // query shareable content so it can be let through the filter below.
        if d.bool(forKey: Prefs.recordShowsCursor), d.bool(forKey: Prefs.recordShowsClicks) {
            let screen = NSScreen.screens.first { $0.displayID == sel.displayID } ?? NSScreen.main!
            clickOverlay = ClickOverlay(frame: screen.frame)
        }
        let clickWindowID = clickOverlay?.windowID

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == sel.displayID }) ?? content.displays.first else {
            throw RecorderError.noDisplay
        }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let clickWindows = content.windows.filter { $0.windowID == clickWindowID }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: clickWindows)

        let cfg = SCStreamConfiguration()
        cfg.sourceRect = sel.rect
        var w = sel.rect.width * sel.scale
        var h = sel.rect.height * sel.scale
        let maxSide: CGFloat = 3840 // H.264 limit
        if max(w, h) > maxSide {
            let k = maxSide / max(w, h)
            w *= k; h *= k
        }
        cfg.width = Int(w) & ~1   // H.264 needs even dimensions
        cfg.height = Int(h) & ~1
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, d.integer(forKey: Prefs.recordFPS))))
        cfg.showsCursor = d.bool(forKey: Prefs.recordShowsCursor)
        cfg.capturesAudio = d.bool(forKey: Prefs.recordSystemAudio)
        cfg.excludesCurrentProcessAudio = true
        cfg.captureMicrophone = micAllowed
        cfg.queueDepth = 6

        let url = Prefs.newFileURL(prefix: "Recording", ext: "mp4")
        let rc = SCRecordingOutputConfiguration()
        rc.outputURL = url
        rc.outputFileType = .mp4
        rc.videoCodecType = .h264

        let out = SCRecordingOutput(configuration: rc, delegate: self)
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addRecordingOutput(out)
        stream = s
        output = out
        fileURL = url
        try await s.startCapture()
        Log.write("Recording started: \(cfg.width)×\(cfg.height) @\(d.integer(forKey: Prefs.recordFPS)) fps, "
                  + "system audio \(cfg.capturesAudio), mic \(micAllowed), cursor \(cfg.showsCursor), clicks \(clickOverlay != nil)")

        state = .recording
        overlay = RecordingOverlay(rect: sel.globalRect)
        startTicker()
        Feedback.play(.tink)
    }

    func stop() {
        guard state == .recording, let s = stream else { return }
        state = .finishing
        tearDownOverlays()
        Task {
            // Stopping the stream finalizes the recording output; the delegate then reports the result.
            do {
                try await s.stopCapture()
            } catch {
                Log.write("stopCapture failed: \(Log.describe(error))")
            }
            // Fallback in case the delegate never reports the end of the recording.
            try? await Task.sleep(for: .seconds(4))
            finishRecording()
        }
    }

    private func startTicker() {
        let startedAt = ContinuousClock.now
        elapsedText = "0:00"
        ticker = Task {
            while !Task.isCancelled {
                let seconds = Int((ContinuousClock.now - startedAt).components.seconds)
                elapsedText = String(format: "%d:%02d", seconds / 60, seconds % 60)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func tearDownOverlays() {
        ticker?.cancel()
        ticker = nil
        overlay?.close()
        overlay = nil
        clickOverlay?.close()
        clickOverlay = nil
    }

    private func finishRecording() {
        guard let url = fileURL else { return } // already finished
        fileURL = nil
        stream = nil
        output = nil
        tearDownOverlays()

        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: url)
            state = .idle
            return
        }
        // Stay in .finishing (the menu bar shows "Saving…") while the file is being compressed.
        Task {
            let hud = ActivityHUD.shared
            var detail = url.sizeDescription
            if Prefs.d.bool(forKey: Prefs.compressRecordings) {
                let job = hud.start("Compressing recording…", icon: "film", progress: 0)
                let sizes = await Compressor.compressVideo(at: url) { fraction in
                    Task { @MainActor in hud.update(job, progress: fraction) }
                }
                detail = sizes.after < sizes.before
                    ? "\(Int64(sizes.before).fileSize) → \(Int64(sizes.after).fileSize)"
                    : Int64(sizes.after).fileSize
                hud.finish(job, title: "Recording saved", detail: detail, url: url)
            } else {
                let job = hud.start("Saving recording…", icon: "film")
                hud.finish(job, title: "Recording saved", detail: detail, url: url)
            }
            state = .idle
            Feedback.finished(url, sound: .tink)
        }
    }

    private func fail(_ error: any Error) {
        Log.write("Recording failed (state \(state)): \(Log.describe(error))")
        // A failure reported after the recording was already saved changes nothing.
        guard state != .idle || fileURL != nil else { return }
        // Failing while stopping: the file is often fine anyway – keep it if it plays.
        if state == .finishing || state == .recording, let url = fileURL {
            Task {
                if await Self.isPlayable(url) {
                    Log.write("Kept the recording despite the error: \(url.lastPathComponent)")
                    finishRecording()
                } else {
                    discard(error)
                }
            }
            return
        }
        discard(error)
    }

    private nonisolated static func isPlayable(_ url: URL) async -> Bool {
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0) ?? 0 > 0 else { return false }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds > 0,
              let tracks = try? await asset.loadTracks(withMediaType: .video) else { return false }
        return !tracks.isEmpty
    }

    private func discard(_ error: any Error) {
        tearDownOverlays()
        stream = nil
        output = nil
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
        state = .idle
        let denied = !CGPreflightScreenCaptureAccess()
        Feedback.alert("Recording failed",
                       denied ? "The app doesn't have Screen Recording permission."
                              : "\(error.localizedDescription)\n\n\(Log.describe(error))\nDetails are in ~/Library/Logs/Snapped.log.",
                       showPrivacy: denied)
    }
}

// ScreenCaptureKit calls these on its own queues – hop back to the main actor.
extension Recorder: SCRecordingOutputDelegate, SCStreamDelegate {
    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finishRecording() }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in self.fail(error) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        // e.g. the user stopped sharing from the system indicator
        Task { @MainActor in
            Log.write("Stream stopped with error: \(Log.describe(error))")
            if self.state == .recording { self.stop() }
        }
    }
}

enum RecorderError: LocalizedError {
    case noDisplay
    var errorDescription: String? { "No display found to record." }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

/// Red border around the recorded area + floating Stop button.
/// Our own windows are excluded from the capture, so they never show up in the video.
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
        if origin.y < screen.visibleFrame.minY { origin.y = rect.minY + 10 } // no room below → put it inside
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
        .help("Stop recording" + HotKeys.hint(for: .toolbar))
    }
}
