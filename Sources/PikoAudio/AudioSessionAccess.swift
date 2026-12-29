#if os(iOS)
import AVFAudio
import PikoKit

@MainActor
public struct AudioSessionAccess {
    let activate: () throws -> Void
    let deactivate: () throws -> Void
    /// Whether the microphone leaves out what this iPhone is playing.
    let leavesOutPlayback: () -> Bool

    public init(activate: @escaping () throws -> Void, deactivate: @escaping () throws -> Void,
                leavesOutPlayback: @escaping () -> Bool = { true }) {
        self.activate = activate
        self.deactivate = deactivate
        self.leavesOutPlayback = leavesOutPlayback
    }

    public static var system: AudioSessionAccess {
        AudioSessionAccess(
            activate: {
                guard AVAudioApplication.shared.recordPermission == .granted else {
                    throw PikoError.microphoneDenied
                }
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(.playAndRecord,
                                            options: AVAudioSession.CategoryOptions(CaptureAudioPolicy.options))
                    // iPhones from 2024 on. Without it, Piko just finishes speaking before it listens.
                    if session.isEchoCancelledInputAvailable { try? session.setPrefersEchoCancelledInput(true) }
                    try session.setActive(true)
                } catch {
                    throw PikoError.audioUnavailable
                }
            },
            deactivate: { try AVAudioSession.sharedInstance().setActive(false) },
            leavesOutPlayback: {
                let session = AVAudioSession.sharedInstance()
                // Headphones do not reach the microphone.
                return session.isEchoCancelledInputEnabled
                    || !session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
            }
        )
    }
}
#endif
