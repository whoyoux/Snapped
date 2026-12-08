import AppKit
import AVFoundation
import ImageIO

nonisolated extension URL {
    var isVideo: Bool { ["mp4", "mov", "m4v"].contains(pathExtension.lowercased()) }
}

/// History of captured screenshots and recordings (list of file paths in the chosen folder).
final class Library: ObservableObject {
    static let shared = Library()
    @Published private(set) var items: [URL] = []
    private let key = "historyPaths"

    private init() {
        Prefs.registerDefaults()
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        items = paths.map { URL(fileURLWithPath: $0) }
        refresh()
    }

    /// Drops history entries whose files no longer exist.
    func refresh() {
        let existing = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if existing != items { items = existing; save() }
    }

    func add(_ url: URL) {
        items.removeAll { $0 == url }
        items.insert(url, at: 0)
        let limit = max(10, UserDefaults.standard.integer(forKey: Prefs.historyLimit))
        if items.count > limit { items = Array(items.prefix(limit)) }
        save()
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        ThumbCache.shared.remove(url)
        save()
    }

    func moveToTrash(_ url: URL) {
        Task { _ = try? await NSWorkspace.shared.recycle([url]) }
        remove(url)
    }

    func clear() {
        items = []
        save()
    }

    private func save() {
        UserDefaults.standard.set(items.map(\.path), forKey: key)
    }
}

enum Clipboard {
    /// Images go to the clipboard as PNG data (decoded from AVIF/HEIC if needed), recordings as a file reference.
    static func copy(_ url: URL) {
        if url.isVideo {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
        } else if url.pathExtension.lowercased() == "png", let data = try? Data(contentsOf: url) {
            copyPNG(data)
        } else if let image = NSImage(contentsOf: url),
                  let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            copyPNG(png)
        }
    }

    static func copyPNG(_ data: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        if let tiff = NSImage(data: data)?.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }
}

/// Thumbnails for the history grid. Decoding happens off the main actor; the cache lives on it.
final class ThumbCache {
    static let shared = ThumbCache()
    private let cache = NSCache<NSURL, NSImage>()

    func remove(_ url: URL) { cache.removeObject(forKey: url as NSURL) }

    func thumbnail(for url: URL, maxPixel: Int = 480) async -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        guard let cg = await Self.decode(url, maxPixel: maxPixel) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }

    @concurrent
    private nonisolated static func decode(_ url: URL, maxPixel: Int) async -> CGImage? {
        if url.isVideo {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            return try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }
}
