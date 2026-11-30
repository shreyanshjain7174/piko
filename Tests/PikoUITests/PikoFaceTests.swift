import Testing
import SwiftUI
@testable import PikoUI
import PikoKit

@Suite("Piko's face")
struct PikoFaceTests {
    private let box = CGRect(x: 0, y: 0, width: PikoFace.viewBox, height: PikoFace.viewBox)

    private func ink(_ mood: PikoMood) -> [PikoFace.Mark] {
        PikoFace.marks(for: mood).filter { $0.paint == .ink }
    }

    private func eyes(_ mood: PikoMood) -> [PikoFace.Mark] {
        Array(ink(mood).suffix(2))
    }

    @Test("PikoFace init wires mood and tint, white by default")
    func initWires() {
        let face = PikoFace(mood: .thinking, tint: .babyPink)
        #expect(face.mood == .thinking)
        #expect(face.tint == .babyPink)
        #expect(PikoFace().tint == .white)
        #expect(PikoFace().mood == .rest)
    }

    @Test("Every pose's head, eyes and smile, strokes included, stay inside the 100 × 100 box",
          arguments: PikoMood.allCases)
    func staysInsideTheBox(mood: PikoMood) {
        for mark in PikoFace.marks(for: mood) {
            let core: CGRect
            if mark.paint == .glow, case .stroke(let width) = mark.style {
                core = mark.path.boundingRect.insetBy(dx: -width / 2, dy: -width / 2)
            } else {
                core = mark.reach
            }
            #expect(box.contains(core), "\(mood) \(mark.paint) reaches \(core)")
        }
    }

    @Test("Only listening glows, and its halo stays within a blur of the box")
    func onlyListeningGlows() throws {
        for mood in PikoMood.allCases {
            let glows = PikoFace.marks(for: mood).filter { $0.paint == .glow }
            #expect(glows.count == (mood == .listening ? 1 : 0), "\(mood)")
        }
        let glow = try #require(PikoFace.marks(for: .listening).first { $0.paint == .glow })
        #expect(glow.style == .stroke(7))
        #expect(box.insetBy(dx: -1, dy: -1).contains(glow.reach))
        #expect(box.insetBy(dx: 0, dy: 5).contains(glow.reach.insetBy(dx: 5, dy: 0)))
    }

    @Test("The two eyes are joined by a smile curve except when sleepy")
    func smileJoinsTheEyes() {
        for mood in PikoMood.allCases {
            #expect(ink(mood).count == (mood == .sleepy ? 2 : 3), "\(mood)")
        }
        let rest = ink(.rest)[0].path.boundingRect
        let done = ink(.done)[0].path.boundingRect
        #expect(rest.minX == 32 && rest.maxX == 68)
        #expect(rest.maxY > 50, "curves down into a smile, not a straight line")
        #expect(done.height > rest.height, "done smiles deeper")
        #expect(ink(.blink)[0].path.boundingRect == rest)
    }

    @Test("Open eyes are ovals; listening's are taller")
    func openEyes() {
        for mood: PikoMood in [.rest, .listening, .thinking] {
            #expect(eyes(mood).allSatisfy { $0.style == .fill }, "\(mood)")
        }
        #expect(eyes(.rest).map(\.path.boundingRect.height) == [13, 13])
        #expect(eyes(.listening).map(\.path.boundingRect.height) == [15, 15])
    }

    @Test("Blink and sleepy shut the eyes; done turns them into happy arcs")
    func shutAndHappyEyes() {
        for mood: PikoMood in [.blink, .sleepy, .done] {
            #expect(eyes(mood).allSatisfy { $0.style == .stroke(4) }, "\(mood)")
        }
        #expect(eyes(.blink).allSatisfy { $0.path.boundingRect.height < 0.01 })
        #expect(eyes(.done).allSatisfy { $0.path.boundingRect.height > 1 })
    }

    @Test("Thinking tilts the head and glances to one side")
    func thinkingTilts() {
        let left = eyes(.thinking)[0].path.boundingRect
        let right = eyes(.thinking)[1].path.boundingRect
        #expect(left.midY > right.midY, "tilted -6°: the left eye drops")
        let rest = eyes(.rest)
        #expect(left.midX < rest[0].path.boundingRect.midX)
        #expect(right.midX < rest[1].path.boundingRect.midX)
    }

    @Test("Ink is near-black, white on cool indigo; each tint has its own face colour")
    func tintColours() {
        func rgb(_ color: Color) -> [Float] {
            let r = color.resolve(in: .init())
            return [r.red, r.green, r.blue]
        }
        for tint in PikoTint.allCases where tint != .coolIndigo {
            #expect(rgb(tint.ink).allSatisfy { $0 < 0.15 }, "\(tint)")
        }
        #expect(rgb(PikoTint.coolIndigo.ink) == [1, 1, 1])
        #expect(Set(PikoTint.allCases.map { rgb($0.faceFill).map { Int($0 * 255) } }).count == 4)
        #expect(rgb(PikoTint.white.faceFill).allSatisfy { $0 > 0.95 })
    }
}
