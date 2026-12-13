@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

/// ScreenCaptureKit's built-in file writer ends the clip on configuration changes.
/// Keep a separate writer so audio and pointer visibility can change within a clip.
final class RecordingWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "app.karuto.recording")
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private var systemAudio: AudioInput
    private var microphone: AudioInput
    private let onStart: @Sendable () -> Void
    private let onError: @Sendable (Error) -> Void
    // Timing and sample admission are confined to the stream's serial output queue.
    private var start: CMTime?
    private var videoEnd: CMTime = .zero
    private var acceptingSamples = true

    init(url: URL, width: Int, height: Int, options: RecordingOptions,
         onStart: @escaping @Sendable () -> Void, onError: @escaping @Sendable (Error) -> Void) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let frameRate = options.frameRate.rawValue
        let balancedBitrate = min(40_000_000, max(1_000_000, width * height * frameRate / 8))
        let bitrateMultiplier: Double = switch options.quality {
        case .balanced: 1
        case .largerFile: 1.5
        case .native: 2
        case .smallerFile: 0.5
        }
        let bitrate = Int(Double(balancedBitrate) * bitrateMultiplier)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: frameRate
            ]
        ])
        let audioSettings = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 160_000
        ] as [String: Any]
        systemAudio = AudioInput(settings: audioSettings)
        microphone = AudioInput(settings: audioSettings)
        self.onStart = onStart
        self.onError = onError
        super.init()
        for input in [video, systemAudio.input, microphone.input] {
            guard writer.canAdd(input) else { throw CaptureError.recordingTooLarge }
            input.expectsMediaDataInRealTime = true
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? CaptureError.stoppedUnexpectedly }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard acceptingSamples, buffer.isValid, CMSampleBufferDataIsReady(buffer), buffer.presentationTimeStamp.isNumeric else { return }
        let timestamp = buffer.presentationTimeStamp
        if type != .screen {
            guard let start, timestamp >= start else { return }
            if type == .audio, !systemAudio.append(buffer, origin: start) { fail() }
            if type == .microphone, !microphone.append(buffer, origin: start) { fail() }
            return
        }
        guard buffer.imageBuffer != nil, video.isReadyForMoreMediaData,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        let firstFrame = start == nil
        if !firstFrame && timestamp <= videoEnd { return }
        if firstFrame {
            writer.startSession(atSourceTime: timestamp)
            start = timestamp
        }
        guard video.append(buffer) else { fail(); return }
        videoEnd = timestamp
        if firstFrame { onStart() }
    }

    private func fail() {
        acceptingSamples = false
        onError(writer.error ?? CaptureError.stoppedUnexpectedly)
    }

    func finish(at stopTime: CMTime) async throws -> TimeInterval {
        let (duration, spans) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(CMTime, [[AudioSpan]]), Error>) in
            queue.async {
                guard self.acceptingSamples, let start = self.start, stopTime > start else {
                    continuation.resume(throwing: self.writer.error ?? CaptureError.stoppedUnexpectedly)
                    return
                }
                self.acceptingSamples = false
                let end = max(stopTime, self.videoEnd)
                self.writer.endSession(atSourceTime: end)
                for input in [self.video, self.systemAudio.input, self.microphone.input] { input.markAsFinished() }
                let spans = [self.systemAudio.spans, self.microphone.spans].filter { !$0.isEmpty }
                self.writer.finishWriting {
                    if self.writer.status == .completed {
                        continuation.resume(returning: (end - start, spans))
                    } else {
                        continuation.resume(throwing: self.writer.error ?? CaptureError.stoppedUnexpectedly)
                    }
                }
            }
        }
        if !spans.isEmpty {
            try await Self.mixAudio(in: writer.outputURL, spans: spans, recordingDuration: duration)
        }
        return duration.seconds
    }

    func cancel() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.acceptingSamples = false
                if self.writer.status == .writing { self.writer.cancelWriting() }
                continuation.resume()
            }
        }
    }

    private struct AudioSpan: Sendable {
        var packedRange: CMTimeRange
        let recordingStart: CMTime
    }

    private struct AudioInput {
        let input: AVAssetWriterInput
        var spans: [AudioSpan] = []
        private var packedEnd: CMTime = .zero

        init(settings: [String: Any]) {
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        }

        mutating func append(_ buffer: CMSampleBuffer, origin: CMTime) -> Bool {
            let length = buffer.duration
            guard input.isReadyForMoreMediaData, length.isNumeric, length > .zero else { return true }
            // The AAC encoder packs adjacent audio buffers, even across gaps in their timestamps.
            // Encode a packed track deliberately and restore its recorded positions in the mix.
            var timing = CMSampleTimingInfo()
            guard CMSampleBufferGetSampleTimingInfo(buffer, at: 0, timingInfoOut: &timing) == noErr else { return false }
            timing.presentationTimeStamp = origin + packedEnd
            timing.decodeTimeStamp = .invalid
            var packed: CMSampleBuffer?
            guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: buffer,
                                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                        sampleBufferOut: &packed) == noErr,
                  let packed, input.append(packed) else { return false }
            let location = buffer.presentationTimeStamp - origin
            if let last = spans.last {
                let expected = last.recordingStart + last.packedRange.duration
                if location.seconds - expected.seconds <= 0.005 {
                    spans[spans.count - 1].packedRange.duration = last.packedRange.duration + length
                } else {
                    spans.append(AudioSpan(packedRange: CMTimeRange(start: packedEnd, duration: length), recordingStart: location))
                }
            } else {
                spans.append(AudioSpan(packedRange: CMTimeRange(start: packedEnd, duration: length), recordingStart: location))
            }
            packedEnd = packedEnd + length
            return true
        }
    }

    private static func mixAudio(in url: URL, spans: [[AudioSpan]], recordingDuration: CMTime) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count == spans.count else { throw CaptureError.stoppedUnexpectedly }
        let timeline = AVMutableComposition()
        for (track, segments) in zip(audioTracks, spans) {
            guard let audio = timeline.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw CaptureError.stoppedUnexpectedly
            }
            let sourceRange = try await track.load(.timeRange)
            for segment in segments {
                let from = sourceRange.start + segment.packedRange.start
                let length = min(segment.packedRange.duration, sourceRange.end - from, recordingDuration - segment.recordingStart)
                guard length > .zero else { continue }
                try audio.insertTimeRange(CMTimeRange(start: from, duration: length), of: track, at: segment.recordingStart)
            }
        }

        // Export a single mixed audio track and copy the encoded video as-is.
        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: folder) }
        let audioURL = folder.appendingPathComponent("MixedAudio.m4a")
        let mergedURL = folder.appendingPathComponent("MixedRecording.mp4")
        guard let audioExport = AVAssetExportSession(asset: timeline, presetName: AVAssetExportPresetAppleM4A) else {
            throw CaptureError.stoppedUnexpectedly
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = timeline.tracks(withMediaType: .audio).map { AVMutableAudioMixInputParameters(track: $0) }
        audioExport.audioMix = mix
        try await audioExport.export(to: audioURL, as: .m4a)
        let mixed = AVURLAsset(url: audioURL)
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let sourceAudio = try await mixed.loadTracks(withMediaType: .audio).first else {
            throw CaptureError.stoppedUnexpectedly
        }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CaptureError.stoppedUnexpectedly
        }
        let videoRange = try await sourceVideo.load(.timeRange)
        let audioRange = try await sourceAudio.load(.timeRange)
        try video.insertTimeRange(videoRange, of: sourceVideo, at: videoRange.start)
        try audio.insertTimeRange(audioRange, of: sourceAudio, at: audioRange.start)
        guard let mergedExport = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CaptureError.stoppedUnexpectedly
        }
        try await mergedExport.export(to: mergedURL, as: .mp4)
        _ = try files.replaceItemAt(url, withItemAt: mergedURL)
    }
}
