import Testing
@testable import PikoAudio
#if os(iOS)
import AVFAudio
#endif

@Suite("Capture audio options")
struct CaptureAudioOptionsTests {
    @Test("Other audio keeps playing while Piko listens")
    func mixesWithOthers() {
        #expect(CaptureAudioPolicy.options.contains(.mixWithOthers))
    }

    @Test("Bluetooth playback and the speaker stay available")
    func keepsPlaybackRoutes() {
        #expect(CaptureAudioPolicy.options.contains(.allowBluetoothA2DP))
        #expect(CaptureAudioPolicy.options.contains(.defaultToSpeaker))
    }

    @Test("AirPods can still be the microphone, since A2DP is output only")
    func keepsBluetoothMicrophone() {
        #expect(CaptureAudioPolicy.options.contains(.allowBluetoothHFP))
    }

    @Test("The policy is exactly these four options")
    func exactSet() {
        let expected: Set<CaptureAudioOption> = [
            .mixWithOthers, .allowBluetoothA2DP, .allowBluetoothHFP, .defaultToSpeaker,
        ]
        #expect(CaptureAudioPolicy.options == expected)
    }

    #if os(iOS)
    @Test("On iOS the session really gets .mixWithOthers, so music keeps playing")
    func iOSSessionOptionsMixWithOthers() {
        let options = AVAudioSession.CategoryOptions(CaptureAudioPolicy.options)
        #expect(options.contains(.mixWithOthers))
        #expect(options == [.mixWithOthers, .allowBluetoothA2DP, .allowBluetoothHFP, .defaultToSpeaker])
    }
    #endif
}
