import AppKit

enum ScreenshotMode { case region, window, fullScreen }

/// Screenshots via /usr/sbin/screencapture – no floating thumbnail, no delay.
/// The clipboard gets the lossless PNG right away; the file in the chosen folder is saved in the
/// configured format (AVIF by default – much smaller, visually identical).
enum Screenshot {
    private static var busy = false

    static func capture(_ mode: ScreenshotMode, delay: TimeInterval = 0) {
        guard !busy, Recorder.shared.state != .selecting, Recorder.shared.state != .starting else { return }
        busy = true

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("whxx-\(UUID().uuidString).png")
        var args = ["-x", "-t", "png"]
        switch mode {
        case .region: args += ["-i"]          // Space = window mode, Esc = cancel
        case .window: args += ["-i", "-w"]
        case .fullScreen: args += ["-D", "\(displayUnderMouse())"]
        }
        args.append(url.path)

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = args
            do { try p.run(); p.waitUntilExit() } catch { NSLog("screencapture: \(error)") }
            DispatchQueue.main.async {
                busy = false
                guard let png = try? Data(contentsOf: url), !png.isEmpty else { return } // cancelled
                if Prefs.d.bool(forKey: Prefs.copyToClipboard) { Clipboard.copyPNG(png) }
                Feedback.shutter()
                save(tempPNG: url)
            }
        }
    }

    /// Writes the final file (compressed per settings) and adds it to the history.
    private static func save(tempPNG: URL) {
        let format = Compressor.screenshotFormat
        let dest = Prefs.newFileURL(prefix: "Screenshot", ext: format.ext)
        // Reserve the name so a quick second capture doesn't pick the same one.
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            var final = dest
            if format == .png || !Compressor.encodeImage(png: tempPNG, to: dest, format: format) {
                // PNG requested, or encoding failed → keep the original PNG.
                try? FileManager.default.removeItem(at: dest)
                final = dest.deletingPathExtension().appendingPathExtension("png")
                try? FileManager.default.moveItem(at: tempPNG, to: final)
            }
            try? FileManager.default.removeItem(at: tempPNG)
            DispatchQueue.main.async { Library.shared.add(final) }
        }
    }

    static func displayUnderMouse() -> Int {
        let mouse = NSEvent.mouseLocation
        let idx = NSScreen.screens.firstIndex { NSMouseInRect(mouse, $0.frame, false) } ?? 0
        return idx + 1
    }
}
