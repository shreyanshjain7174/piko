import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import PikoPhotos

private final class SortedFaces: FaceGrouper {
    let seen: Mutex<[SeenFace]>
    init(_ faces: [SeenFace]) { seen = Mutex(faces) }
    func add(_ image: CGImage, photo: String, second: Double) async throws {
        seen.withLock { $0.append(SeenFace(photo: photo, second: second, bounds: .zero, group: nil)) }
    }
    func remove(_ photos: Set<String>) async throws { seen.withLock { $0.removeAll { photos.contains($0.photo) } } }
    func regroup() async throws {}
    func faces() async throws -> [SeenFace] { seen.withLock { $0 } }
}

struct PhotoPeopleTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("people-\(UUID().uuidString)/names.json")
    private let left = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), right = CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.3)

    private func face(_ photo: String, _ bounds: CGRect, _ group: String?) -> SeenFace {
        SeenFace(photo: photo, second: 0, bounds: bounds, group: group)
    }

    /// Riya is on the left of a, b and c; Arjun on the right of b and c; a stranger is in d.
    private func library(riya: String = "1", arjun: String = "2") -> [SeenFace] {
        [face("a", left, riya), face("b", left, riya), face("c", left, riya),
         face("b", right, arjun), face("c", right, arjun), face("d", left, "9")]
    }

    @Test func findsPeopleTogetherAndAsksOnlyAboutStrangers() async throws {
        let people = try PhotoPeople(grouper: SortedFaces(library()), namesFile: file)
        #expect(try await people.unnamed(limit: 5).map(\.group) == ["1", "2"], "most photographed first, one-offs left out")
        try await people.name(face("a", left, "1"), as: "Riya")
        #expect(try await people.unnamed(limit: 5).map(\.group) == ["2"])
        try await people.name(face("b", right, "2"), as: "Arjun")
        #expect(try await people.photos(with: ["Riya"]) == ["a", "b", "c"])
        #expect(try await people.photos(with: ["Riya", "Arjun"]) == ["b", "c"])
        #expect(try await people.photos(with: ["Nobody"]).isEmpty)
    }

    @Test func aNameSurvivesRegroupingAndRelaunch() async throws {
        let first = try PhotoPeople(grouper: SortedFaces(library()), namesFile: file)
        try await first.name(face("a", left, "1"), as: "Riya")
        let later = try PhotoPeople(grouper: SortedFaces(library(riya: "77", arjun: "1")), namesFile: file)
        #expect(await later.names == ["Riya"])
        #expect(try await later.photos(with: ["Riya"]) == ["a", "b", "c"])
    }

    @Test func renamingMovesTheFaceAndForgettingRemovesIt() async throws {
        let people = try PhotoPeople(grouper: SortedFaces(library()), namesFile: file)
        try await people.name(face("a", left, "1"), as: "Rhea")
        try await people.name(face("b", left, "1"), as: "Riya")
        #expect(await people.names == ["Riya"])
        try await people.forget("Riya")
        #expect(try await PhotoPeople(grouper: SortedFaces(library()), namesFile: file).names.isEmpty)
    }

    @Test func theOwnerIsWhoeverLeadsTheSelfies() async throws {
        let people = try PhotoPeople(grouper: SortedFaces(library()), namesFile: file)
        #expect(try await people.photosOfOwner(selfies: ["a", "b", "d"]) == nil, "too few to be sure")
        let more = library() + [face("e", left, "1"), face("f", left, "1")]
        let sure = try PhotoPeople(grouper: SortedFaces(more), namesFile: file)
        #expect(try await sure.photosOfOwner(selfies: ["a", "b", "e", "f"]) == ["a", "b", "c", "e", "f"])
    }
}
