import AVFoundation

/// Shrinks a video to 720p H.264 (~1.2 Mbps) + AAC before upload, like WhatsApp and the
/// Android app (VideoCompressor.java). A one-minute 1080p/4K clip goes from 100-300 MB to
/// roughly 15 MB.
///
/// The completion always gets a file to upload: the compressed copy (a temp file the caller
/// deletes), or `nil` when the video is already small or compression failed, in which case
/// the caller sends the original.
enum VideoCompressor {

    static let targetShortSide: CGFloat = 720
    static let targetVideoBitrate = 1_200_000
    static let audioBitrate = 96_000
    /// Videos at or under 720p and this bitrate are sent as they are.
    private static let skipMaxBitrate: Float = 1_600_000

    /// Runs off the main thread; `completion` is called on a background queue.
    static func compress(_ asset: AVAsset, completion: @escaping (URL?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            completion(compressSync(asset))
        }
    }

    /// Blocking version. Returns the compressed file, or nil to send the original.
    static func compressSync(_ asset: AVAsset) -> URL? {
        guard let videoTrack = asset.tracks(withMediaType: .video).first else { return nil }

        let natural = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
        let srcW = abs(natural.width), srcH = abs(natural.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let shortSide = min(srcW, srcH)
        if shortSide <= targetShortSide && videoTrack.estimatedDataRate > 0
            && videoTrack.estimatedDataRate <= skipMaxBitrate {
            return nil // already small
        }

        // Output size in the track's own (unrotated) orientation; the writer keeps the transform.
        let raw = videoTrack.naturalSize
        let scale = min(1, targetShortSide / min(raw.width, raw.height))
        let outW = even(raw.width * scale), outH = even(raw.height * scale)

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("v_\(UUID().uuidString).mp4")

        do {
            let reader = try AVAssetReader(asset: asset)
            let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true

            // Decode to 8-bit SDR frames (HDR sources are converted here).
            let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
            videoOut.alwaysCopiesSampleData = false
            guard reader.canAdd(videoOut) else { return nil }
            reader.add(videoOut)

            let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: outW,
                AVVideoHeightKey: outH,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: targetVideoBitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoMaxKeyFrameIntervalDurationKey: 2,
                ],
            ])
            videoIn.expectsMediaDataInRealTime = false
            videoIn.transform = videoTrack.preferredTransform
            guard writer.canAdd(videoIn) else { return nil }
            writer.add(videoIn)

            var audioOut: AVAssetReaderTrackOutput?
            var audioIn: AVAssetWriterInput?
            if let audioTrack = asset.tracks(withMediaType: .audio).first {
                let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM
                ])
                let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: 2,
                    AVSampleRateKey: 44_100,
                    AVEncoderBitRateKey: audioBitrate,
                ])
                inp.expectsMediaDataInRealTime = false
                if reader.canAdd(out), writer.canAdd(inp) {
                    reader.add(out)
                    writer.add(inp)
                    audioOut = out
                    audioIn = inp
                }
            }

            guard reader.startReading(), writer.startWriting() else {
                try? FileManager.default.removeItem(at: outURL)
                return nil
            }
            writer.startSession(atSourceTime: .zero)

            let group = DispatchGroup()
            pump(videoOut, into: videoIn, label: "video", group: group)
            if let audioOut = audioOut, let audioIn = audioIn {
                pump(audioOut, into: audioIn, label: "audio", group: group)
            }
            group.wait()

            if reader.status == .failed {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: outURL)
                return nil
            }
            let done = DispatchSemaphore(value: 0)
            writer.finishWriting { done.signal() }
            done.wait()

            guard writer.status == .completed else {
                try? FileManager.default.removeItem(at: outURL)
                return nil
            }
            // Only use the copy if it is actually smaller.
            let inSize = (asset as? AVURLAsset).flatMap { fileSize($0.url) } ?? Int64.max
            let outSize = fileSize(outURL) ?? Int64.max
            if outSize >= inSize {
                try? FileManager.default.removeItem(at: outURL)
                return nil
            }
            return outURL
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            return nil
        }
    }

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput,
                             label: String, group: DispatchGroup) {
        group.enter()
        let queue = DispatchQueue(label: "VideoCompressor.\(label)")
        input.requestMediaDataWhenReady(on: queue) {
            while input.isReadyForMoreMediaData {
                if let buffer = output.copyNextSampleBuffer() {
                    if !input.append(buffer) {
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                } else {
                    input.markAsFinished()
                    group.leave()
                    return
                }
            }
        }
    }

    private static func even(_ v: CGFloat) -> Int {
        let i = Int(v.rounded())
        return i - (i % 2)
    }

    private static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }
}
