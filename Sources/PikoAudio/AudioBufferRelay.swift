#if os(iOS)
import AVFAudio
import Foundation

/// The render thread drops idle audio and forwards only an explicitly opened capture. While Piko
/// waits for "Hey Piko" it also keeps the last few seconds, so a request said in the same breath
/// is not cut off.
final class AudioBufferRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var levels: AsyncStream<AudioLevelMonitor.Reading>.Continuation?
    private var waiting: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var recent: [AVAudioPCMBuffer] = []
    private var recentSeconds = 0.0
    private static let keptSeconds = 4.0

    nonisolated func makeTap() -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { [self] buffer, _ in receive(buffer) }
    }

    func begin(
        buffers: AsyncStream<AVAudioPCMBuffer>.Continuation,
        levels: AsyncStream<AudioLevelMonitor.Reading>.Continuation,
        includingRecent: Bool = false
    ) {
        lock.lock()
        if includingRecent { recent.forEach { buffers.yield($0) } }
        self.buffers = buffers
        self.levels = levels
        let previous = stopWaiting()
        lock.unlock()
        previous?.finish()
    }

    /// Sends idle audio to `waiting` until a capture begins or the session ends.
    func wait(_ waiting: AsyncStream<AVAudioPCMBuffer>.Continuation) {
        lock.lock()
        let previous = self.waiting   // The kept seconds stay: someone may be in the middle of a request.
        self.waiting = waiting
        lock.unlock()
        previous?.finish()
    }

    func endWait() {
        lock.lock()
        let previous = stopWaiting()
        lock.unlock()
        previous?.finish()
    }

    /// Call with the lock held.
    private func stopWaiting() -> AsyncStream<AVAudioPCMBuffer>.Continuation? {
        defer { waiting = nil; recent = []; recentSeconds = 0 }
        return waiting
    }

    func finish() {
        lock.lock()
        let previous = buffers
        buffers = nil
        levels = nil
        let waited = stopWaiting()
        lock.unlock()
        previous?.finish()
        waited?.finish()
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let output = buffers
        let levelOutput = levels
        if output == nil, let waiting {
            waiting.yield(buffer)
            recent.append(buffer)
            recentSeconds += Self.seconds(buffer)
            while recentSeconds > Self.keptSeconds, let oldest = recent.first {
                recentSeconds -= Self.seconds(oldest)
                recent.removeFirst()
            }
        }
        lock.unlock()
        guard let output else { return }
        output.yield(buffer)
        levelOutput?.yield(AudioLevelMonitor.measure(buffer))
    }

    private static func seconds(_ buffer: AVAudioPCMBuffer) -> Double {
        Double(buffer.frameLength) / buffer.format.sampleRate
    }
}
#endif
