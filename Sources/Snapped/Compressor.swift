import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Makes captures smaller without visible quality loss. All work runs off the main actor.
/// - Screenshots: PNG → JPEG at quality 0.85 (SSIM ≈ 0.997, opens everywhere); AVIF/HEIC/PNG optional.
/// - Recordings: re-encoded to H.264 at quality 0.6 (SSIM ≈ 0.997, ~2–3× smaller), audio passed through.
nonisolated enum Compressor {
    enum ImageFormat: String, CaseIterable, Identifiable, Sendable {
        case jpeg, png, heic, avif
        var id: String { rawValue }
        var ext: String { self == .jpeg ? "jpg" : rawValue }
        var title: String {
            switch self {
            case .jpeg: "JPEG – small, opens everywhere"
            case .png: "PNG – lossless, large"
            case .heic: "HEIC – smaller, Apple apps"
            case .avif: "AVIF – smallest, newer apps only"
            }
        }
        var utType: UTType {
            switch self {
            case .jpeg: .jpeg
            case .png: .png
            case .heic: .heic
            case .avif: UTType("public.avif") ?? .heic
            }
        }
        var quality: Double { self == .jpeg ? 0.85 : 0.9 }
    }

    static var screenshotFormat: ImageFormat {
        ImageFormat(rawValue: Prefs.d.string(forKey: Prefs.screenshotFormat) ?? "") ?? .jpeg
    }

    // MARK: Screenshots

    /// Writes the screenshot to `dest` in `format` and deletes the temporary PNG.
    /// Falls back to keeping the PNG if encoding fails. Returns the URL of the saved file.
    @concurrent
    static func storeScreenshot(png: URL, to dest: URL, format: ImageFormat) async -> URL {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: png) }
        if format != .png, encodeImage(png: png, to: dest, format: format) { return dest }

        try? fm.removeItem(at: dest)
        let pngURL = dest.deletingPathExtension().appendingPathExtension("png")
        try? fm.moveItem(at: png, to: pngURL)
        return pngURL
    }

    private static func encodeImage(png: URL, to dest: URL, format: ImageFormat) -> Bool {
        guard let src = CGImageSourceCreateWithURL(png as CFURL, nil),
              var image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, format.utType.identifier as CFString, 1, nil)
        else { return false }
        if format == .jpeg, let flat = flattened(image) { image = flat }
        let props = [kCGImageDestinationLossyCompressionQuality: format.quality] as CFDictionary
        CGImageDestinationAddImage(out, image, props)
        return CGImageDestinationFinalize(out)
    }

    /// JPEG has no transparency: put window shadows / rounded corners on white instead of black.
    private static func flattened(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    // MARK: Recordings

    /// Re-encodes the recording in place. Keeps the original if compression fails or saves < 10 %.
    /// `progress` (0…1) is called from a background queue. Returns the file size before and after.
    @concurrent @discardableResult
    static func compressVideo(at url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in })
        async -> (before: Int, after: Int) {
        let fm = FileManager.default
        let before = fileSize(url)
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).compressing.mp4")
        try? fm.removeItem(at: tmp)
        do {
            try await transcode(url, to: tmp, progress: progress)
            let new = fileSize(tmp)
            if new > 0, Double(new) < Double(before) * 0.9 {
                try fm.removeItem(at: url)
                try fm.moveItem(at: tmp, to: url)
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            } else {
                try? fm.removeItem(at: tmp)
            }
        } catch {
            NSLog("Snapped: video compression failed: \(error)")
            try? fm.removeItem(at: tmp)
        }
        return (before, fileSize(url))
    }

    static func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private static func transcode(_ src: URL, to dest: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: src)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { return }
        let duration = try await asset.load(.duration).seconds
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let (size, fps) = try await video.load(.naturalSize, .nominalFrameRate)

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: dest, fileType: .mp4)

        // Video: decode → H.264 with a quality target instead of a fixed bitrate.
        let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoQualityKey: 0.6,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: max(1, Int(fps.rounded())),
            ],
        ])
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        // Audio: passed through untouched.
        var pumps = [SamplePump(output: videoOutput, input: videoInput,
                                progress: duration > 0 ? ProgressReporter(duration: duration, report: progress) : nil)]
        for track in audio {
            let hint = try await track.load(.formatDescriptions).first
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { continue }
            reader.add(output)
            writer.add(input)
            pumps.append(SamplePump(output: output, input: input, progress: nil))
        }

        guard reader.startReading() else { throw reader.error ?? CompressionError.failed }
        guard writer.startWriting() else { throw writer.error ?? CompressionError.failed }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (index, pump) in pumps.enumerated() {
                group.addTask { await pump.run(label: "snapped.compress.\(index)") }
            }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? CompressionError.failed
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CompressionError.failed }
    }

    enum CompressionError: Error { case failed }

    /// Moves samples from one reader output to one writer input.
    /// AVFoundation objects aren't Sendable; each pump is only touched from its own serial queue,
    /// which is the threading contract `requestMediaDataWhenReady(on:)` documents.
    private struct SamplePump: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let progress: ProgressReporter?

        func run(label: String) async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
                    while input.isReadyForMoreMediaData {
                        guard let buffer = output.copyNextSampleBuffer(), input.append(buffer) else {
                            input.markAsFinished()
                            done.resume()
                            return
                        }
                        progress?.update(CMSampleBufferGetPresentationTimeStamp(buffer).seconds)
                    }
                }
            }
        }
    }

    /// Turns presentation timestamps into 0…1 and reports at most once per percent.
    /// Only used from the video pump's serial queue.
    private final class ProgressReporter: @unchecked Sendable {
        let duration: Double
        let report: @Sendable (Double) -> Void
        private var last = -1

        init(duration: Double, report: @escaping @Sendable (Double) -> Void) {
            self.duration = duration
            self.report = report
        }

        func update(_ seconds: Double) {
            guard seconds.isFinite else { return }
            let percent = min(100, max(0, Int(seconds / duration * 100)))
            guard percent != last else { return }
            last = percent
            report(Double(percent) / 100)
        }
    }
}
