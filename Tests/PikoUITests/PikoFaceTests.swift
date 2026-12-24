import ImageIO
import SwiftUI
import Testing
@testable import PikoUI
import PikoKit

@Suite("Piko the penguin")
struct PikoFaceTests {
    @Test("PikoFace init wires mood, tint and framing; cloud blue, head to feet by default")
    func initWires() {
        let face = PikoFace(mood: .thinking, tint: .babyPink, framing: .tiny)
        #expect(face.mood == .thinking)
        #expect(face.tint == .babyPink)
        #expect(face.framing == .tiny)
        #expect(PikoFace().tint == .white)
        #expect(PikoFace().mood == .rest)
        #expect(PikoFace().framing == .full)
    }

    @Test("Every mood has a picture in every coat, no larger than its space",
          arguments: PikoMood.allCases, PikoTint.allCases)
    func everyPictureExists(mood: PikoMood, tint: PikoTint) throws {
        // Read from the catalog: a Mac test run has no 3x pictures.
        let catalog = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/PikoUI/Resources/PikoColors.xcassets/Piko")
        for (framing, pixels) in [(PikoFace.Framing.full, 640), (.head, 180), (.tiny, 96)] {
            let name = PikoFace.picture(mood: mood, tint: tint, framing: framing)
            let file = catalog.appending(path: "\(name).imageset/\(name).png")
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil), "\(name)")
            let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil), "\(name)")
            #expect(picture.width == pixels && picture.height == pixels, "\(name)")
        }
    }

    @Test("Each tint has its own coat colour")
    func tintColours() {
        let coats = PikoTint.allCases.map { tint in
            let color = tint.faceFill.resolve(in: .init())
            return [color.red, color.green, color.blue].map { Int($0 * 255) }
        }
        #expect(Set(coats).count == 4)
    }
}
