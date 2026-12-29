#if os(iOS)
import AVFAudio
import Testing
@testable import PikoAudio

@Suite struct AudioBufferRelayTests {
    @Test @MainActor func renderCallbackRunsAwayFromTheMainActor() async throws {
        let relay = AudioBufferRelay()
        let (stream, output) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let (_, levels) = AsyncStream<AudioLevelMonitor.Reading>.makeStream()
        relay.begin(buffers: output, levels: levels)
        let tap = relay.makeTap()
        try await Task.detached {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
            buffer.frameLength = 4
            buffer.floatChannelData?[0].initialize(repeating: 0, count: 4)
            tap(buffer, AVAudioTime(sampleTime: 0, atRate: 48_000))
        }.value
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.frameLength == 4)
        relay.finish()
    }

    @Test func idleAudioIsDiscardedAndStoppingFinishesOnlyCaptureStream() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        buffer.floatChannelData?[0].initialize(repeating: 0, count: 4)
        let relay = AudioBufferRelay()
        relay.receive(buffer)
        let (stream, output) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let (_, levels) = AsyncStream<AudioLevelMonitor.Reading>.makeStream()
        relay.begin(buffers: output, levels: levels)
        relay.receive(buffer)
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.frameLength == 4)
        relay.finish()
        relay.receive(buffer)
        #expect(await iterator.next() == nil)
    }

    @Test func aCaptureThatAnswersTheNameStartsWithTheLastFourSeconds() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1))
        func second(_ number: Int) throws -> AVAudioPCMBuffer {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_000))
            buffer.frameLength = 1_000
            buffer.floatChannelData?[0].initialize(repeating: Float(number), count: 1_000)
            return buffer
        }
        let relay = AudioBufferRelay()
        let (waiting, call) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        relay.wait(call)
        for number in 1...5 { relay.receive(try second(number)) }
        // Someone else listens on, mid-sentence. Nothing said so far is lost.
        let (_, next) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        relay.wait(next)
        relay.receive(try second(6))
        let (stream, output) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let (_, levels) = AsyncStream<AudioLevelMonitor.Reading>.makeStream()
        relay.begin(buffers: output, levels: levels, includingRecent: true)
        relay.receive(try second(7))
        relay.finish()
        var heard: [Float] = [], waited = 0
        for await buffer in stream { heard.append(buffer.floatChannelData?[0][0] ?? 0) }
        for await _ in waiting { waited += 1 }
        #expect(heard == [3, 4, 5, 6, 7])
        #expect(waited == 5)
    }

    @Test func aTappedCaptureHasNothingFromBeforeTheTap() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let relay = AudioBufferRelay()
        let (_, call) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        relay.wait(call)
        relay.receive(buffer)
        let (stream, output) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let (_, levels) = AsyncStream<AudioLevelMonitor.Reading>.makeStream()
        relay.begin(buffers: output, levels: levels)
        relay.finish()
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }
}
#endif
