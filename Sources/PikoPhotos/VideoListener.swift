import AVFoundation
import Foundation
@preconcurrency import Photos
import Speech

/// Writes down what is said or sung in a video.
public protocol VideoListener: Sendable {
    /// Each phrase with its time. Nil when this video cannot be heard right now, so it is tried again later.
    func words(in record: PhotoRecord) async -> [(second: Double, text: String)]?
}

/// Apple's on-device speech recognition over the video's own sound. Uses only a speech model
/// that is already installed, and only videos already on this device.
@available(iOS 27.0, macOS 27.0, *)
public struct SpeechVideoListener: VideoListener {
    /// A long recording would hold up every other video. Its first minutes usually say what it is.
    private static let longest: Double = 180

    public init() {}

    public func words(in record: PhotoRecord) async -> [(second: Double, text: String)]? {
        guard SpeechTranscriber.isAvailable,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [record.id], options: nil).firstObject,
              let video = await PhotoKitSource.localVideo(asset) else { return nil }
        return try? await Self.words(in: video)
    }

    /// Nil when no speech model for the user's language is installed.
    static func words(in video: AVAsset) async throws -> [(second: Double, text: String)]? {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        guard await AssetInventory.status(forModules: [transcriber]) == .installed,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        guard let track = try await video.loadTracks(withMediaType: .audio).first else { return [] }

        let reader = try AVAssetReader(asset: video)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: longest, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: format.streamDescription.pointee.mBitsPerChannel,
            AVLinearPCMIsFloatKey: format.commonFormat == .pcmFormatFloat32,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: !format.isInterleaved,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .utility, modelRetention: .lingering))
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        // The whole clip is a few megabytes of sound at most, so it can be queued at once.
        while let sample = output.copyNextSampleBuffer() {
            if let buffer = pcm(sample, format) { feed.yield(AnalyzerInput(buffer: buffer)) }
        }
        feed.finish()
        async let heard = transcriber.results.reduce(into: [(second: Double, text: String)]()) { found, result in
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { found.append((result.range.start.seconds, text)) }
        }
        do {
            _ = try await analyzer.analyzeSequence(input)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await heard
    }

    private static func pcm(_ sample: CMSampleBuffer, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                           into: buffer.mutableAudioBufferList) == noErr else { return nil }
        return buffer
    }
}
