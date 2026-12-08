import AppKit

enum ScreenshotMode { case region, window, fullScreen }

/// Screenshots via /usr/sbin/screencapture – no floating thumbnail, no delay.
/// The clipboard gets the lossless PNG right away; the file in the chosen folder is saved in the
/// configured format (JPEG by default – much smaller, visually identical).
enum Screenshot {
    private static var busy = false

    static func capture(_ mode: ScreenshotMode, delay: Duration = .zero) {
        guard !busy, Recorder.shared.state != .selecting, Recorder.shared.state != .starting else { return }
        busy = true

        let tempPNG = URL.temporaryDirectory.appendingPathComponent("snapped-\(UUID().uuidString).png")
        var args = ["-x", "-t", "png"]
        switch mode {
        case .region: args += ["-i"]          // Space = window mode, Esc = cancel
        case .window: args += ["-i", "-w"]
        case .fullScreen: args += ["-D", "\(displayUnderMouse())"]
        }
        args.append(tempPNG.path)

        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            ActivityHUD.shared.isSuspended = true // keep the indicator out of the screenshot
            do {
                try await ProcessRunner.run("/usr/sbin/screencapture", args)
            } catch {
                NSLog("screencapture: \(error)")
            }
            ActivityHUD.shared.isSuspended = false
            busy = false

            guard let png = try? Data(contentsOf: tempPNG), !png.isEmpty else { return } // cancelled
            if Prefs.d.bool(forKey: Prefs.copyToClipboard) { Clipboard.copyPNG(png) }
            Feedback.play(.shutter)

            let hud = ActivityHUD.shared
            let job = hud.start("Saving screenshot…", icon: "photo")
            let format = Compressor.screenshotFormat
            let dest = Prefs.newFileURL(prefix: "Screenshot", ext: format.ext)
            // Reserve the name so a quick second capture can't pick the same one while we encode.
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let saved = await Compressor.storeScreenshot(png: tempPNG, to: dest, format: format)
            Library.shared.add(saved)
            hud.finish(job, title: "Screenshot saved", detail: saved.sizeDescription, url: saved,
                       linger: .seconds(1.5))
        }
    }

    static func displayUnderMouse() -> Int {
        let mouse = NSEvent.mouseLocation
        let idx = NSScreen.screens.firstIndex { NSMouseInRect(mouse, $0.frame, false) } ?? 0
        return idx + 1
    }
}
