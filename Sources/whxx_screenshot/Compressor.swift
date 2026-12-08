import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Makes captures smaller without visible quality loss.
/// - Screenshots: PNG → AVIF/HEIC at quality 0.9 (SSIM ≈ 0.998, ~5–8× smaller).
/// - Recordings: re-encoded to H.264 at quality 0.6 (SSIM ≈ 0.997, ~2–3× smaller), audio passed through.
enum Compressor {
    enum ImageFormat: String, CaseIterable, Identifiable {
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

    // MARK: Images

    /// Encodes a PNG into `dest` in the given format. Returns false if encoding failed.
    static func encodeImage(png: URL, to dest: URL, format: ImageFormat) -> Bool {
        guard let src = CGImageSourceCreateWithURL(png as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, format.utType.identifier as CFString, 1, nil)
        else { return false }
        var props: [CFString: Any] = [:]
        if format != .png { props[kCGImageDestinationLossyCompressionQuality] = 0.9 }
        CGImageDestinationAddImage(out, image, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else {
            try? FileManager.default.removeItem(at: dest)
            return false
        }
        return true
    }

    // MARK: Video

    /// Re-encodes the recording in place. Keeps the original if compression fails or saves < 10 %.
    static func compressVideo(at url: URL) async {
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).compressing.mp4")
        try? FileManager.default.removeItem(at: tmp)
        do {
            try await transcode(url, to: tmp)
            let old = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            let new = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
            if new > 0, Double(new) < Double(old) * 0.9 {
                try FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: tmp, to: url)
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            } else {
                try? FileManager.default.removeItem(at: tmp)
            }
        } catch {
            NSLog("whxx: video compression failed: \(error)")
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private static func transcode(_ src: URL, to dest: URL) async throws {
        let asset = AVURLAsset(url: src)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { return }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let size = try await video.load(.naturalSize)
        let fps = try await video.load(.nominalFrameRate)

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: dest, fileType: .mp4)

        // Video: decode → H.264 with a quality target instead of a fixed bitrate.
        let vOut = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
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
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)

        // Audio: passed through untouched.
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(vOut, vIn)]
        for track in audio {
            let hint = try await track.load(.formatDescriptions).first
            let aOut = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            aIn.expectsMediaDataInRealTime = false
            guard reader.canAdd(aOut), writer.canAdd(aIn) else { continue }
            reader.add(aOut)
            writer.add(aIn)
            pairs.append((aOut, aIn))
        }

        guard reader.startReading() else { throw reader.error ?? CompressionError.failed }
        guard writer.startWriting() else { throw writer.error ?? CompressionError.failed }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (i, pair) in pairs.map(IOPair.init).enumerated() {
                group.addTask {
                    let output = pair.output, input = pair.input
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        input.requestMediaDataWhenReady(on: DispatchQueue(label: "whxx.compress.\(i)")) {
                            while input.isReadyForMoreMediaData {
                                if let buffer = output.copyNextSampleBuffer() {
                                    if !input.append(buffer) {
                                        input.markAsFinished(); cont.resume(); return
                                    }
                                } else {
                                    input.markAsFinished(); cont.resume(); return
                                }
                            }
                        }
                    }
                }
            }
        }

        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? CompressionError.failed }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CompressionError.failed }
    }

    enum CompressionError: Error { case failed }

    /// Reader output + writer input pair; each pair is only touched from its own serial queue.
    private struct IOPair: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        init(_ p: (AVAssetReaderOutput, AVAssetWriterInput)) { output = p.0; input = p.1 }
    }
}
