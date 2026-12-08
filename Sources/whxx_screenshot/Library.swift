import AppKit
import AVFoundation
import ImageIO

extension URL {
    var isVideo: Bool { ["mp4", "mov", "m4v"].contains(pathExtension.lowercased()) }
}

/// History of captured screenshots and recordings (list of file paths in the chosen folder).
final class Library: ObservableObject {
    static let shared = Library()
    @Published private(set) var items: [URL] = []
    private let key = "historyPaths"

    init() {
        Prefs.registerDefaults()
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        items = paths.map { URL(fileURLWithPath: $0) }
        refresh()
    }

    /// Drops history entries whose files no longer exist.
    func refresh() {
        let fm = FileManager.default
        let existing = items.filter { fm.fileExists(atPath: $0.path) }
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
        NSWorkspace.shared.recycle([url]) { _, _ in }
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

final class ThumbCache {
    static let shared = ThumbCache()
    private let cache = NSCache<NSURL, NSImage>()

    func remove(_ url: URL) { cache.removeObject(forKey: url as NSURL) }

    func thumbnail(for url: URL, maxPixel: Int = 480) async -> NSImage? {
        if let img = cache.object(forKey: url as NSURL) { return img }
        let cg: CGImage?
        if url.isVideo {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            cg = try? await gen.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
        } else if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        } else {
            cg = nil
        }
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: url as NSURL)
        return img
    }
}
