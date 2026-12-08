import AppKit

enum ScreenshotMode { case region, window, fullScreen }

/// Zrzuty przez /usr/sbin/screencapture – bez pływającej miniaturki i bez opóźnienia.
/// Plik od razu trafia do wybranego folderu, do schowka i do historii.
enum Screenshot {
    private static var busy = false

    static func capture(_ mode: ScreenshotMode, delay: TimeInterval = 0) {
        guard !busy, Recorder.shared.state == .idle || Recorder.shared.state == .recording else { return }
        busy = true

        let url = Prefs.newFileURL(prefix: "Zrzut", ext: "png")
        var args = ["-x", "-t", "png"]
        switch mode {
        case .region: args += ["-i"]          // spacja = tryb okna, Esc = anuluj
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
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                guard size > 0 else { return } // anulowane
                Feedback.finished(url)
            }
        }
    }

    static func displayUnderMouse() -> Int {
        let mouse = NSEvent.mouseLocation
        let idx = NSScreen.screens.firstIndex { NSMouseInRect(mouse, $0.frame, false) } ?? 0
        return idx + 1
    }
}
