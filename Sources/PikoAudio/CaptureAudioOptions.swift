import Foundation
#if os(iOS)
import AVFAudio
#endif

/// The `.playAndRecord` category options Piko captures with, kept platform-neutral so the
/// policy is unit-tested on macOS. `AudioSessionAccess` maps them to AVAudioSession on iOS.
public enum CaptureAudioOption: Sendable, Hashable, CaseIterable {
    /// Music and podcasts keep playing while Piko listens instead of being interrupted.
    case mixWithOthers
    /// Playback can stay on Bluetooth headphones. A2DP is output only.
    case allowBluetoothA2DP
    /// Bluetooth headsets (AirPods) can be the microphone. Only HFP carries Bluetooth input,
    /// and when a device supports both, the system routes it as HFP while Piko holds the mic.
    case allowBluetoothHFP
    /// Spoken replies use the loudspeaker, not the receiver, when nothing else is connected.
    case defaultToSpeaker
}

public enum CaptureAudioPolicy {
    public static let options: Set<CaptureAudioOption> = [
        .mixWithOthers, .allowBluetoothA2DP, .allowBluetoothHFP, .defaultToSpeaker,
    ]
}

#if os(iOS)
extension AVAudioSession.CategoryOptions {
    init(_ options: Set<CaptureAudioOption>) {
        self = []
        for option in options {
            switch option {
            case .mixWithOthers: insert(.mixWithOthers)
            case .allowBluetoothA2DP: insert(.allowBluetoothA2DP)
            case .allowBluetoothHFP: insert(.allowBluetoothHFP)
            case .defaultToSpeaker: insert(.defaultToSpeaker)
            }
        }
    }
}
#endif
