import AppKit
import SwiftUI

/// Self-updater backed by GitHub Releases.
/// Checks `releases/latest`, downloads the `.zip` asset, verifies it is signed by our Developer ID team,
/// swaps the app bundle in place and relaunches.
final class Updater: ObservableObject {
    static let shared = Updater()

    nonisolated static let repo = "whoyoux/Snapped"
    nonisolated static let teamID = "73SQTP34GN"
    private static let lastCheckKey = "lastUpdateCheck"

    struct Release: Equatable, Sendable {
        let version: String
        let notes: String
        let zipURL: URL
        let pageURL: URL
    }

    enum Phase: Equatable {
        case idle, checking, upToDate, available(Release), downloading, installing, failed(String)
    }

    @Published private(set) var phase: Phase = .idle

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    // MARK: Check

    /// Called at launch: checks at most once a day and opens the update window only if something new is out.
    func checkInBackgroundIfDue() {
        let d = Prefs.d
        guard d.bool(forKey: Prefs.autoCheckUpdates) else { return }
        guard Date().timeIntervalSince1970 - d.double(forKey: Self.lastCheckKey) > 24 * 3600 else { return }
        Task {
            await check()
            if case .available = phase { Windows.showUpdates() }
        }
    }

    func check() async {
        phase = .checking
        do {
            let release = try await Self.fetchLatest(userAgent: "Snapped/\(currentVersion)")
            Prefs.d.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            phase = Self.isNewer(release.version, than: currentVersion) ? .available(release) : .upToDate
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Asks the GitHub API first (it has the release notes). The API allows only 60 anonymous requests
    /// an hour per IP address, so on shared networks (offices, VPNs) it often answers 403 – then we fall
    /// back to the plain `releases/latest` page redirect, which isn't rate-limited.
    @concurrent
    private nonisolated static func fetchLatest(userAgent: String) async throws -> Release {
        do {
            return try await fetchFromAPI(userAgent: userAgent)
        } catch {
            do {
                return try await fetchFromRedirect(userAgent: userAgent)
            } catch {
                throw UpdateError.message("Couldn't reach GitHub (\(error.localizedDescription)). Check your connection or download the update manually.")
            }
        }
    }

    private nonisolated static func fetchFromAPI(userAgent: String) async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError.message("GitHub API returned status \(status).") }

        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let version = release.tagName.hasPrefix("v") ? String(release.tagName.dropFirst()) : release.tagName
        guard let zip = release.assets.first(where: { $0.name.hasSuffix(".zip") }) else {
            throw UpdateError.message("Release \(release.tagName) has no .zip download.")
        }
        return Release(version: version, notes: release.body ?? "", zipURL: zip.downloadURL, pageURL: release.htmlURL)
    }

    /// `github.com/<repo>/releases/latest` redirects to `…/releases/tag/v1.2.3`; the zip name follows the release script.
    private nonisolated static func fetchFromRedirect(userAgent: String) async throws -> Release {
        var request = URLRequest(url: URL(string: "https://github.com/\(repo)/releases/latest")!)
        request.httpMethod = "HEAD"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let page = response.url, page.deletingLastPathComponent().lastPathComponent == "tag" else {
            throw UpdateError.message("GitHub returned status \(status)")
        }
        let tag = page.lastPathComponent
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let zip = URL(string: "https://github.com/\(repo)/releases/download/\(tag)/Snapped-\(version).zip")!
        return Release(version: version, notes: "", zipURL: zip, pageURL: page)
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Install

    func install(_ release: Release) {
        let appURL = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            phase = .failed("Can't write to \(appURL.deletingLastPathComponent().path). Download the update manually.")
            return
        }
        phase = .downloading
        Task {
            do {
                let (downloaded, response) = try await URLSession.shared.download(from: release.zipURL)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw UpdateError.message("Download failed (GitHub returned status \(status)).") }
                phase = .installing
                try await Self.installAndRelaunch(zip: downloaded, replacing: appURL,
                                                  pid: ProcessInfo.processInfo.processIdentifier)
                NSApp.terminate(nil)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Unpacks the update, verifies its signature and starts a helper script that swaps the bundles
    /// once this process has quit, then relaunches the app.
    @concurrent
    private nonisolated static func installAndRelaunch(zip downloaded: URL, replacing oldApp: URL, pid: Int32) async throws {
        let fm = FileManager.default
        let work = URL.temporaryDirectory.appendingPathComponent("snapped-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("update.zip")
        try fm.moveItem(at: downloaded, to: zip)

        let unpacked = work.appendingPathComponent("unpacked")
        let status = try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        guard status == 0 else { throw UpdateError.message("Couldn't unpack the update (ditto \(status)).") }
        guard let newApp = try fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError.message("The download doesn't contain an app.")
        }
        try verifySignature(newApp)

        // The bundle keeps the name it ships with (e.g. Snapped.app), even if the running copy was named differently.
        let target = oldApp.deletingLastPathComponent().appendingPathComponent(newApp.lastPathComponent)
        try startSwapScript(in: work, pid: pid, oldApp: oldApp, newApp: newApp, target: target)
    }

    /// Writes and starts a helper script: waits for `pid` to quit, replaces `oldApp` with `newApp` at `target`
    /// (restoring the old bundle if anything fails), then opens the result.
    nonisolated static func startSwapScript(in work: URL, pid: Int32, oldApp: URL, newApp: URL, target: URL) throws {
        let script = work.appendingPathComponent("install.sh")
        try """
        #!/bin/sh
        # $1 pid  $2 old app  $3 new app  $4 work dir  $5 target path
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        if [ "$5" != "$2" ] && [ -e "$5" ]; then mv "$5" "$4/previous.app"; fi
        if mv "$2" "$4/old.app"; then
            if mv "$3" "$5"; then
                rm -rf "$4/old.app" "$4/previous.app"
                open "$5"
                exit 0
            fi
            mv "$4/old.app" "$2"
        fi
        open "$2"
        """.write(to: script, atomically: true, encoding: .utf8)
        try ProcessRunner.launch("/bin/sh", [script.path, "\(pid)", oldApp.path, newApp.path, work.path, target.path])
    }

    /// The new bundle must be validly signed by our Developer ID team.
    private nonisolated static func verifySignature(_ app: URL) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError.message("Couldn't read the update's code signature.")
        }
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\"" as CFString
        guard SecRequirementCreateWithString(text, [], &requirement) == errSecSuccess else {
            throw UpdateError.message("Invalid signature requirement.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let result = SecStaticCodeCheckValidity(code, flags, requirement)
        guard result == errSecSuccess else {
            throw UpdateError.message("The update isn't signed by the expected developer (error \(result)).")
        }
    }
}

private nonisolated struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let downloadURL: URL
        enum CodingKeys: String, CodingKey { case name, downloadURL = "browser_download_url" }
    }
    let tagName: String
    let htmlURL: URL
    let body: String?
    let assets: [Asset]
    enum CodingKeys: String, CodingKey { case tagName = "tag_name", htmlURL = "html_url", body, assets }
}

nonisolated enum UpdateError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): m }
    }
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

            if [.checking, .downloading, .installing].contains(updater.phase) {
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
        case .available(let r): "Snapped \(r.version) is available"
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
        case .downloading: "Fetching the release from GitHub."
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
