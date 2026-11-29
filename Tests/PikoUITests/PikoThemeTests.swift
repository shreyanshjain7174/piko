import Testing
import SwiftUI
@testable import PikoUI
import PikoKit

private func luminance(_ color: Color) -> Double {
    let resolved = color.resolve(in: EnvironmentValues())
    func channel(_ value: Float) -> Double {
        let c = Double(value)
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(resolved.red) + 0.7152 * channel(resolved.green) + 0.0722 * channel(resolved.blue)
}

private func contrast(_ a: Color, _ b: Color) -> Double {
    let la = luminance(a), lb = luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

@Suite("Skin themes stay legible")
struct PikoThemeTests {

    @Test("running text reads on the ground and in bubbles", arguments: Skin.allCases, [ColorScheme.light, .dark])
    func inkIsLegible(skin: Skin, scheme: ColorScheme) {
        let theme = skin.theme(for: scheme)
        #expect(contrast(theme.ink, theme.ground) >= 7)
        #expect(contrast(theme.ink, theme.wash) >= 7)
        #expect(contrast(theme.ink2, theme.card) >= 4.5)
    }

    @Test("the primary button's label reads on Piko's body colour", arguments: Skin.allCases, [ColorScheme.light, .dark])
    func onPikoIsLegible(skin: Skin, scheme: ColorScheme) {
        let theme = skin.theme(for: scheme)
        #expect(contrast(theme.onPiko, theme.piko) >= 4.5)
    }

    @Test("accent text and ticks read on the ground", arguments: Skin.allCases, [ColorScheme.light, .dark])
    func accentIsLegible(skin: Skin, scheme: ColorScheme) {
        let theme = skin.theme(for: scheme)
        #expect(contrast(theme.accent, theme.ground) >= 4.5, "\(skin) \(scheme)")
    }

    @Test("each skin paints a different room")
    func skinsDiffer() {
        let grounds = Skin.allCases.map { luminance($0.theme(for: .light).ground) }
        #expect(Set(Skin.allCases.map { "\($0.theme(for: .light).ground)" }).count == Skin.allCases.count)
        #expect(grounds.allSatisfy { $0 > 0.8 })
    }
}

/// Resolves a `Color` to sRGB components so hex-table values can be compared exactly.
private func rgba(_ color: Color) -> (r: Double, g: Double, b: Double) {
    let resolved = color.resolve(in: .init())
    return (Double(resolved.red), Double(resolved.green), Double(resolved.blue))
}

private func expectHex(_ color: Color, _ hex: (UInt8, UInt8, UInt8), epsilon: Double = 0.004) {
    let (r, g, b) = rgba(color)
    let expected = (Double(hex.0) / 255.0, Double(hex.1) / 255.0, Double(hex.2) / 255.0)
    #expect(abs(r - expected.0) < epsilon)
    #expect(abs(g - expected.1) < epsilon)
    #expect(abs(b - expected.2) < epsilon)
}

@Test("Skin.palette matches web/index.html's exact per-skin hex table")
func paletteMatchesHexTable() {
    expectHex(Skin.cute.palette.bodyFill, (0xFF, 0xCF, 0x5C))
    expectHex(Skin.cute.palette.bodyStroke, (0xF0, 0xAE, 0x33))
    expectHex(Skin.cute.palette.blush, (0xFF, 0x8D, 0x6B))
    expectHex(Skin.cute.palette.spark, (0x7C, 0xCB, 0xE2))
    expectHex(Skin.cute.palette.onPiko, (0x2A, 0x1F, 0x00))

    expectHex(Skin.cool.palette.bodyFill, (0x6B, 0x8C, 0xFF))
    expectHex(Skin.cool.palette.bodyStroke, (0x3D, 0x5F, 0xE0))
    expectHex(Skin.cool.palette.blush, (0x22, 0xD3, 0xEE))
    expectHex(Skin.cool.palette.spark, (0x22, 0xD3, 0xEE))
    expectHex(Skin.cool.palette.onPiko, (0x08, 0x12, 0x2E))

    expectHex(Skin.hero.palette.bodyFill, (0xF5, 0xC5, 0x42))
    expectHex(Skin.hero.palette.bodyStroke, (0xC9, 0x92, 0x2A))
    expectHex(Skin.hero.palette.blush, (0xE4, 0x52, 0x3E))
    expectHex(Skin.hero.palette.spark, (0x5B, 0x4B, 0xD6))
    expectHex(Skin.hero.palette.onPiko, (0x2A, 0x1C, 0x00))

    expectHex(Skin.sparkle.palette.bodyFill, (0xFF, 0xB4, 0xD4))
    expectHex(Skin.sparkle.palette.bodyStroke, (0xF1, 0x77, 0xAC))
    expectHex(Skin.sparkle.palette.blush, (0xFF, 0x6F, 0xA8))
    expectHex(Skin.sparkle.palette.spark, (0xC6, 0xA6, 0xFF))
    expectHex(Skin.sparkle.palette.onPiko, (0x3A, 0x0A, 0x22))
}
