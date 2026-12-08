import AppKit
import SwiftUI

/// Self-updater backed by GitHub Releases.
/// Checks `releases/latest`, downloads the `.zip` asset, verifies it is signed by our Developer ID team,
/// swaps the app bundle in place and relaunches.
final class Updater: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = Updater()

    static let repo = "whoyoux/whxx_screenshot"
    static let teamID = "73SQTP34GN"
    static let autoCheckKey = "autoCheckUpdates"
    private static let lastCheckKey = "lastUpdateCheck"

    struct Release: Equatable {
        let version: String
        let notes: String
        let zipURL: URL
        let pageURL: URL
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Double)
        case installing
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    private var pending: Release?
    private var session: URLSession?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    // MARK: Check

    /// Called at launch: checks at most once a day, opens the update window only if something new is out.
    func checkInBackgroundIfDue() {
        let d = UserDefaults.standard
        guard d.object(forKey: Self.autoCheckKey) == nil || d.bool(forKey: Self.autoCheckKey) else { return }
        let last = d.double(forKey: Self.lastCheckKey)
        guard Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        Task {
            await check()
            await MainActor.run {
                if case .available = self.phase { Windows.showUpdates() }
            }
        }
    }

    func check() async {
        await MainActor.run { phase = .checking }
        do {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("whxx_screenshot/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                throw UpdateError.message("GitHub returned status \((resp as? HTTPURLResponse)?.statusCode ?? 0).")
            }
            let json = try JSONDecoder().decode(GitHubRelease.self, from: data)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)

            let latest = json.tag_name.hasPrefix("v") ? String(json.tag_name.dropFirst()) : json.tag_name
            guard Self.isNewer(latest, than: currentVersion) else {
                await MainActor.run { phase = .upToDate }
                return
            }
            guard let zip = json.assets.first(where: { $0.name.hasSuffix(".zip") }) else {
                throw UpdateError.message("Release \(json.tag_name) has no .zip download.")
            }
            let release = Release(version: latest, notes: json.body ?? "",
                                  zipURL: zip.browser_download_url, pageURL: json.html_url)
            await MainActor.run { phase = .available(release) }
        } catch {
            await MainActor.run { phase = .failed(error.localizedDescription) }
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Download & install

    func install(_ release: Release) {
        let appURL = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            phase = .failed("Can't write to \(appURL.deletingLastPathComponent().path). Download the update manually.")
            return
        }
        pending = release
        phase = .downloading(0)
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        session = s
        s.downloadTask(with: release.zipURL).resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        phase = .downloading(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temp file disappears when this method returns – move it first.
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("whxx-update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: location, to: zip)
            phase = .installing
            DispatchQueue.global(qos: .userInitiated).async { self.unpackAndRelaunch(zip: zip, work: work) }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { phase = .failed(error.localizedDescription) }
        session.finishTasksAndInvalidate()
    }

    private func unpackAndRelaunch(zip: URL, work: URL) {
        do {
            let unpacked = work.appendingPathComponent("unpacked")
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            guard let newApp = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }) else {
                throw UpdateError.message("The download doesn't contain an app.")
            }
            try verifySignature(newApp)

            let oldApp = Bundle.main.bundleURL
            let script = work.appendingPathComponent("install.sh")
            try """
            #!/bin/sh
            # wait for the running app to quit, swap bundles, relaunch
            while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
            if mv "$2" "$4/old.app"; then
                if mv "$3" "$2"; then rm -rf "$4/old.app"; else mv "$4/old.app" "$2"; fi
            fi
            open "$2"
            """.write(to: script, atomically: true, encoding: .utf8)

            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = [script.path, "\(ProcessInfo.processInfo.processIdentifier)",
                           oldApp.path, newApp.path, work.path]
            try p.run()

            DispatchQueue.main.async { NSApp.terminate(nil) }
        } catch {
            DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
        }
    }

    /// The new bundle must be validly signed by our Developer ID team.
    private func verifySignature(_ app: URL) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError.message("Couldn't read the update's code signature.")
        }
        var req: SecRequirement?
        let reqString = "anchor apple generic and certificate leaf[subject.OU] = \"\(Self.teamID)\"" as CFString
        guard SecRequirementCreateWithString(reqString, [], &req) == errSecSuccess else {
            throw UpdateError.message("Invalid signature requirement.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, req)
        guard status == errSecSuccess else {
            throw UpdateError.message("The update isn't signed by the expected developer (error \(status)).")
        }
    }

    private func run(_ path: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError.message("\(path) failed (\(p.terminationStatus)).") }
    }
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable { let name: String; let browser_download_url: URL }
    let tag_name: String
    let html_url: URL
    let body: String?
    let assets: [Asset]
}

enum UpdateError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { m } else { nil } }
}

// MARK: - Window

struct UpdateView: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            if case .available(let r) = updater.phase, !r.notes.isEmpty {
                ScrollView {
                    Text(r.notes).font(.callout).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(height: 140)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            }

            if case .downloading(let p) = updater.phase {
                ProgressView(value: p)
            } else if updater.phase == .checking || updater.phase == .installing {
                ProgressView().progressViewStyle(.linear)
            }

            HStack {
                if case .available(let r) = updater.phase {
                    Button("Release Notes on GitHub") { NSWorkspace.shared.open(r.pageURL) }
                }
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        switch updater.phase {
        case .idle, .checking: "Checking for updates…"
        case .upToDate: "You're up to date"
        case .available(let r): "whxx_screenshot \(r.version) is available"
        case .downloading: "Downloading update…"
        case .installing: "Installing…"
        case .failed: "Update failed"
        }
    }

    private var subtitle: String {
        switch updater.phase {
        case .idle, .checking: "Looking at GitHub Releases."
        case .upToDate: "Version \(updater.currentVersion) is the latest version."
        case .available: "You have version \(updater.currentVersion). The app will restart after updating."
        case .downloading(let p): "\(Int(p * 100))%"
        case .installing: "The app will restart in a moment."
        case .failed(let msg): msg
        }
    }

    @ViewBuilder private var buttons: some View {
        switch updater.phase {
        case .available(let r):
            Button("Later") { NSApp.keyWindow?.close() }
            Button("Update") { updater.install(r) }.keyboardShortcut(.defaultAction)
        case .upToDate:
            Button("OK") { NSApp.keyWindow?.close() }.keyboardShortcut(.defaultAction)
        case .failed:
            Button("Open Releases") {
                NSWorkspace.shared.open(URL(string: "https://github.com/\(Updater.repo)/releases/latest")!)
            }
            Button("Try Again") { Task { await updater.check() } }.keyboardShortcut(.defaultAction)
        default:
            EmptyView()
        }
    }
}
