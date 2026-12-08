import AppKit

struct RegionSelection {
    let displayID: CGDirectDisplayID
    /// Prostokąt w punktach, względem ekranu, początek w lewym górnym rogu (układ ScreenCaptureKit).
    let rect: CGRect
    /// Ten sam prostokąt w globalnych współrzędnych AppKit (do rysowania ramki).
    let globalRect: NSRect
    let scale: CGFloat
}

/// Pełnoekranowa nakładka: przeciągnij, aby zaznaczyć obszar; klik = cały ekran; Esc = anuluj.
final class RegionSelector {
    static let shared = RegionSelector()
    private var windows: [SelectionWindow] = []
    private var completion: ((RegionSelection?) -> Void)?

    var isActive: Bool { !windows.isEmpty }

    func select(hint: String, _ completion: @escaping (RegionSelection?) -> Void) {
        guard windows.isEmpty else { return }
        self.completion = completion
        NSApp.activate(ignoringOtherApps: true)

        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let w = SelectionWindow(screen: screen, hint: hint) { [weak self] in self?.finish($0) }
            windows.append(w)
            w.orderFrontRegardless()
            if NSMouseInRect(mouse, screen.frame, false) { w.makeKey() }
        }
        if !windows.contains(where: \.isKeyWindow) { windows.first?.makeKey() }
    }

    private func finish(_ result: RegionSelection?) {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        let c = completion
        completion = nil
        c?(result)
    }
}

private final class SelectionWindow: NSWindow {
    init(screen: NSScreen, hint: String, onDone: @escaping (RegionSelection?) -> Void) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = SelectionView(screen: screen, hint: hint, onDone: onDone)
        makeFirstResponder(contentView)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class SelectionView: NSView {
    private let screen: NSScreen
    private let hint: String
    private let onDone: (RegionSelection?) -> Void
    private var start: NSPoint?
    private var current: NSPoint?
    private var mouse: NSPoint?

    init(screen: NSScreen, hint: String, onDone: @escaping (RegionSelection?) -> Void) {
        self.screen = screen
        self.hint = hint
        self.onDone = onDone
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: NSRect? {
        guard let s = start, let c = current else { return nil }
        return NSRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y)).integral
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()

        if let r = selection, r.width > 0, r.height > 0 {
            NSColor.clear.setFill()
            r.fill(using: .copy)
            let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            NSColor.white.setStroke()
            border.stroke()
            drawLabel("\(Int(r.width)) × \(Int(r.height))",
                      at: NSPoint(x: r.minX, y: r.minY - 24 < 4 ? r.maxY + 6 : r.minY - 24))
        } else {
            let text = hint as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
            let size = text.size(withAttributes: attrs)
            let box = NSRect(x: bounds.midX - size.width / 2 - 16, y: bounds.midY - size.height / 2 - 10,
                             width: size.width + 32, height: size.height + 20)
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
            text.draw(at: NSPoint(x: box.minX + 16, y: box.minY + 10), withAttributes: attrs)

            if let m = mouse {
                NSColor.white.withAlphaComponent(0.5).setStroke()
                let cross = NSBezierPath()
                cross.move(to: NSPoint(x: m.x, y: 0)); cross.line(to: NSPoint(x: m.x, y: bounds.maxY))
                cross.move(to: NSPoint(x: 0, y: m.y)); cross.line(to: NSPoint(x: bounds.maxX, y: m.y))
                cross.lineWidth = 0.5
                cross.stroke()
            }
        }
    }

    private func drawLabel(_ s: String, at p: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (s as NSString).size(withAttributes: attrs)
        let box = NSRect(x: p.x, y: p.y, width: size.width + 12, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        (s as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
    }

    private func point(_ e: NSEvent) -> NSPoint {
        let p = convert(e.locationInWindow, from: nil)
        return NSPoint(x: min(max(p.x, 0), bounds.maxX), y: min(max(p.y, 0), bounds.maxY))
    }

    override func mouseMoved(with event: NSEvent) { mouse = point(event); needsDisplay = true }
    override func mouseDown(with event: NSEvent) { start = point(event); current = start; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) { current = point(event); needsDisplay = true }

    override func mouseUp(with event: NSEvent) {
        current = point(event)
        var r = selection ?? bounds
        if r.width < 8 || r.height < 8 { r = bounds } // klik bez przeciągania = cały ekran
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let flipped = CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
        let global = r.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        onDone(RegionSelection(displayID: displayID, rect: flipped, globalRect: global, scale: screen.backingScaleFactor))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDone(nil) } // Esc
        else { super.keyDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) { onDone(nil) }
}
