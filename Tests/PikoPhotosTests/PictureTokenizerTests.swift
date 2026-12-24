import Foundation
import Testing
@testable import PikoPhotos

/// Checks against the original tokenizer. Needs the generated model files, so it runs only where
/// `scripts/prepare-picture-model.py` has been run.
private let modelDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("models/picture")
private let hasModel = FileManager.default.fileExists(
    atPath: modelDirectory.appendingPathComponent("PictureTokens.bin").path)

@Suite(.enabled(if: hasModel, "run scripts/prepare-picture-model.py first"))
struct PictureTokenizerTests {
    @Test func matchesTheOriginalTokenizer() throws {
        let tokenizer = try PictureTokenizer(contentsOf: modelDirectory.appendingPathComponent("PictureTokens.bin"))
        let expected = try JSONDecoder().decode([String: [Int32]].self, from: Data(Self.reference.utf8))
        #expect(expected.count == 7)
        for (text, ids) in expected {
            let encoded = tokenizer.encode(text)
            #expect(encoded.count == PictureTokenizer.length)
            #expect(Array(encoded.prefix(ids.count)) == ids, "\(text)")
            #expect(encoded.dropFirst(ids.count).allSatisfy { $0 == 0 })
        }
    }

    @Test func longTextKeepsTheEndMarker() throws {
        let tokenizer = try PictureTokenizer(contentsOf: modelDirectory.appendingPathComponent("PictureTokens.bin"))
        let encoded = tokenizer.encode(String(repeating: "beach sunset ", count: 80))
        #expect(encoded.count == PictureTokenizer.length)
        #expect(encoded.last == 1)
    }

    static let reference = #"""
    {"dinner selfie with riya": [102043, 54961, 675, 1026, 2194, 1],
    "me sitting under a tree, in the park!": [504, 10191, 1362, 476, 5421, 235269, 575, 573, 7441, 235341, 1],
    "dance video black dress": [58265, 3569, 2656, 5410, 1],
    "a café’s 3 tables": [235250, 18688, 235349, 235256, 235248, 235304, 11113, 1],
    "पेड़ के नीचे": [190673, 24082, 6777, 201590, 1],
    "😀 party": [239061, 4591, 1],
    "  two   spaces ": [9721, 14130, 1]}
    """#
}
