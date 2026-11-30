import PikoKit

enum SkinSelection {
    static func apply(_ skin: Skin, via channel: any SessionChannel) {
        var state = channel.readState() ?? SessionState()
        state.skin = skin
        channel.writeState(state)
    }
}

/// Piko's face colour lives beside the skin in the shared state, so the widget process starts the
/// next Live Activity in the colour the user picked.
enum TintSelection {
    static func apply(_ tint: PikoTint, via channel: any SessionChannel) {
        var state = channel.readState() ?? SessionState()
        state.tint = tint
        channel.writeState(state)
    }
}
