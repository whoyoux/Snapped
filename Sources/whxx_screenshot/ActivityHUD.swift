import AppKit
import SwiftUI

/// Small floating indicator in a screen corner showing what is being saved or compressed.
/// Click a finished row to reveal the file in Finder. Our own windows are excluded from recordings,
/// and the panel is hidden while `screencapture` runs, so it never ends up in a capture.
final class ActivityHUD: ObservableObject {
    static let shared = ActivityHUD()

    enum Position: String, CaseIterable, Identifiable {
        case bottomRight, bottomLeft, topRight, topLeft, hidden
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bottomRight: "Bottom Right"
            case .bottomLeft: "Bottom Left"
            case .topRight: "Top Right"
            case .topLeft: "Top Left"
            case .hidden: "Hidden"
            }
        }
    }

    struct Job: Identifiable, Equatable {
        let id = UUID()
        var icon: String
        var title: String
        var detail = ""
        /// nil = indeterminate spinner.
        var progress: Double?
        var finished = false
        var url: URL?
    }

    @Published private(set) var jobs: [Job] = []

    /// While true the panel is off screen (e.g. during a screenshot); jobs keep running.
    var isSuspended = false {
        didSet { layout() }
    }

    private var panel: NSPanel?
    private static let width: CGFloat = 290
    private static let rowHeight: CGFloat = 52
    private static let spacing: CGFloat = 6
    private static let margin: CGFloat = 16
    /// Transparent room around the rows so the shadow isn't clipped.
    private static let inset: CGFloat = 10

    private init() {}

    private var position: Position {
        Position(rawValue: Prefs.d.string(forKey: Prefs.hudPosition) ?? "") ?? .bottomRight
    }

    // MARK: Jobs

    func start(_ title: String, icon: String, progress: Double? = nil) -> Job.ID {
        let job = Job(icon: icon, title: title, progress: progress)
        jobs.append(job)
        layout()
        return job.id
    }

    func update(_ id: Job.ID, progress: Double) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), !jobs[i].finished else { return }
        jobs[i].progress = progress
    }

    func finish(_ id: Job.ID, title: String, detail: String, url: URL?, linger: Duration = .seconds(2.5)) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].title = title
        jobs[i].detail = detail
        jobs[i].url = url
        jobs[i].progress = 1
        jobs[i].finished = true
        Task {
            try? await Task.sleep(for: linger)
            dismiss(id)
        }
    }

    func dismiss(_ id: Job.ID) {
        withAnimation(.easeOut(duration: 0.2)) { jobs.removeAll { $0.id == id } }
        layout()
    }

    // MARK: Panel

    private func layout() {
        guard !jobs.isEmpty, !isSuspended, position != .hidden else {
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let n = CGFloat(jobs.count)
        let size = NSSize(width: Self.width + Self.inset * 2,
                          height: n * Self.rowHeight + (n - 1) * Self.spacing + Self.inset * 2)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }

        let m = Self.margin - Self.inset
        let x = switch position {
        case .bottomLeft, .topLeft: area.minX + m
        default: area.maxX - size.width - m
        }
        let y = switch position {
        case .topLeft, .topRight: area.maxY - size.height - m
        default: area.minY + m
        }
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: ActivityHUDView(hud: self))
        return p
    }
}

private struct ActivityHUDView: View {
    @ObservedObject var hud: ActivityHUD

    var body: some View {
        VStack(spacing: 6) {
            ForEach(hud.jobs) { job in
                Row(job: job)
                    .onTapGesture {
                        if let url = job.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        hud.dismiss(job.id)
                    }
                    .transition(.opacity)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private struct Row: View {
        let job: ActivityHUD.Job

        var body: some View {
            HStack(spacing: 10) {
                ZStack {
                    if job.finished {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Image(systemName: job.icon).font(.system(size: 16)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 24)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(job.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        if !job.finished, let p = job.progress {
                            Text("\(Int(p * 100))%").font(.system(size: 11)).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if job.finished {
                        Text(job.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    } else if let p = job.progress {
                        ProgressView(value: p).progressViewStyle(.linear).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 52)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.08)))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .contentShape(Rectangle())
            .help(job.url == nil ? "" : "Click to show in Finder")
            .animation(.easeOut(duration: 0.2), value: job.finished)
        }
    }
}

extension Int64 {
    nonisolated var fileSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

extension URL {
    nonisolated var sizeDescription: String { Int64(Compressor.fileSize(self)).fileSize }
}

