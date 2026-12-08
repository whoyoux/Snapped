import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Makes captures smaller without visible quality loss. All work runs off the main actor.
/// - Screenshots: PNG → AVIF/HEIC at quality 0.9 (SSIM ≈ 0.998, ~5–8× smaller).
/// - Recordings: re-encoded to H.264 at quality 0.6 (SSIM ≈ 0.997, ~2–3× smaller), audio passed through.
nonisolated enum Compressor {
    enum ImageFormat: String, CaseIterable, Identifiable, Sendable {
        case avif, heic, png
        var id: String { rawValue }
        var ext: String { rawValue }
        var title: String {
            switch self {
            case .avif: "AVIF – smallest"
            case .heic: "HEIC – small"
            case .png: "PNG – lossless, large"
            }
        }
        var utType: UTType {
            switch self {
            case .avif: UTType("public.avif") ?? .heic
            case .heic: .heic
            case .png: .png
            }
        }
    }

    static var screenshotFormat: ImageFormat {
        ImageFormat(rawValue: Prefs.d.string(forKey: Prefs.screenshotFormat) ?? "") ?? .avif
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
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, format.utType.identifier as CFString, 1, nil)
        else { return false }
        let props = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImage(out, image, props)
        return CGImageDestinationFinalize(out)
    }

    // MARK: Recordings

    /// Re-encodes the recording in place. Keeps the original if compression fails or saves < 10 %.
    @concurrent
    static func compressVideo(at url: URL) async {
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).compressing.mp4")
        try? fm.removeItem(at: tmp)
        do {
            try await transcode(url, to: tmp)
            let old = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            let new = (try? fm.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
            if new > 0, Double(new) < Double(old) * 0.9 {
                try fm.removeItem(at: url)
                try fm.moveItem(at: tmp, to: url)
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            } else {
                try? fm.removeItem(at: tmp)
            }
        } catch {
            NSLog("whxx: video compression failed: \(error)")
            try? fm.removeItem(at: tmp)
        }
    }

    private static func transcode(_ src: URL, to dest: URL) async throws {
        let asset = AVURLAsset(url: src)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { return }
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
        var pumps = [SamplePump(output: videoOutput, input: videoInput)]
        for track in audio {
            let hint = try await track.load(.formatDescriptions).first
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { continue }
            reader.add(output)
            writer.add(input)
            pumps.append(SamplePump(output: output, input: input))
        }

        guard reader.startReading() else { throw reader.error ?? CompressionError.failed }
        guard writer.startWriting() else { throw writer.error ?? CompressionError.failed }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (index, pump) in pumps.enumerated() {
                group.addTask { await pump.run(label: "whxx.compress.\(index)") }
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

        func run(label: String) async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
                    while input.isReadyForMoreMediaData {
                        guard let buffer = output.copyNextSampleBuffer(), input.append(buffer) else {
                            input.markAsFinished()
                            done.resume()
                            return
                        }
                    }
                }
            }
        }
    }
}
