import AppKit
import QuartzCore

/// Transparent, click-through window covering the recorded display. Every mouse click draws an
/// expanding ring at the cursor so clicks are visible in the recording. The window is explicitly
/// let through the ScreenCaptureKit filter (all other app windows stay excluded).
final class ClickOverlay {
    private let window: NSWindow
    private var monitors: [Any] = []

    var windowID: CGWindowID { CGWindowID(window.windowNumber) }

    init(frame: NSRect) {
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        window.contentView = view
        window.orderFrontRegardless()

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Global monitors for mouse events don't need the Accessibility permission.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.click(e) }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.click(e); return e }) {
            monitors.append(m)
        }
    }

    func close() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        window.orderOut(nil)
    }

    private func click(_ event: NSEvent) {
        let p = NSEvent.mouseLocation
        guard window.frame.contains(p), let layer = window.contentView?.layer else { return }
        let local = CGPoint(x: p.x - window.frame.minX, y: p.y - window.frame.minY)
        let color: NSColor = event.type == .leftMouseDown ? .systemYellow : .systemBlue

        let size: CGFloat = 56
        let ring = CAShapeLayer()
        ring.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        ring.position = local
        ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 3, dy: 3), transform: nil)
        ring.fillColor = color.withAlphaComponent(0.35).cgColor
        ring.strokeColor = color.withAlphaComponent(0.95).cgColor
        ring.lineWidth = 3
        layer.addSublayer(ring)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.35
        scale.toValue = 1.0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.55, 1]
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.55
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.opacity = 0

        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "click")
        CATransaction.commit()
    }
}
