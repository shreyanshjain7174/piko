#if os(iOS)
import Testing
import PikoKit
@testable import PikoCaptureCore

@Suite("Skin selection")
struct SkinSelectionTests {
    @Test("apply writes skin through channel.writeState when no prior state exists")
    func appliesSkinWithNoPriorState() {
        let channel = MockSessionChannel()

        SkinSelection.apply(.hero, via: channel)

        #expect(channel.readState()?.skin == .hero)
    }

    @Test("apply only touches skin, preserving the rest of the existing state")
    func appliesSkinPreservingOtherFields() {
        let channel = MockSessionChannel()
        channel.writeState(SessionState(phase: .armed, skin: .cute, profile: .code))

        SkinSelection.apply(.sparkle, via: channel)

        let state = channel.readState()
        #expect(state?.skin == .sparkle)
        #expect(state?.phase == .armed)
        #expect(state?.profile == .code)
    }

    @Test("Piko's colour is saved beside the skin and leaves the rest alone")
    func appliesTintPreservingOtherFields() {
        let channel = MockSessionChannel()
        #expect(channel.readState()?.tint == nil)
        channel.writeState(SessionState(phase: .armed, skin: .hero, profile: .code))

        TintSelection.apply(.butterYellow, via: channel)

        let state = channel.readState()
        #expect(state?.tint == .butterYellow)
        #expect(state?.skin == .hero)
        #expect(state?.phase == .armed)
        #expect(state?.profile == .code)

        SkinSelection.apply(.cool, via: channel)
        #expect(channel.readState()?.tint == .butterYellow, "picking a skin keeps the colour")
    }
}
#endif
