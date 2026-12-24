import Foundation
import PikoKit
@testable import PikoMind
import Testing
@testable import PikoMemory

/// Files written by `scripts/prepare-meaning-model.py`. The tests that need them are skipped without.
private let modelDirectory = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "models/meaning")
private let hasModel = FileManager.default.fileExists(
    atPath: modelDirectory.appending(path: "MeaningWords.txt").path)

private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".sqlite")
}

/// Knows 2 subjects, health and travel. Anything else is about neither.
private struct SubjectEncoder: MeaningEncoder {
    var name = "subjects-1"
    func vector(for text: String, isQuestion: Bool) async throws -> [Float] {
        var vector = [Float](repeating: 0, count: 16)
        let subjects = [["doctor", "salt", "peanuts"], ["trip", "flight", "goa"]]
        let subject = subjects.firstIndex { $0.contains { text.lowercased().contains($0) } }
        vector[subject ?? 2] = 1
        return vector
    }
}

private func said(_ text: String, route: Route = .write) -> CaptureResult {
    CaptureResult(raw: text, shipped: text, route: route)
}

@Suite("Memory by meaning")
struct MeaningTests {
    @Test("A note is found without a word in common")
    func findsByMeaning() async throws {
        let memory = try SQLiteMemory(path: temporaryDatabaseURL(), encoder: SubjectEncoder())
        let salt = said("Cut down on salt"), flight = said("Our flight leaves at 6")
        await memory.record(salt)
        await memory.record(flight)
        #expect(await memory.notes(closestTo: "What did the doctor say", limit: 5).map(\.id) == [salt.id])
        #expect(await memory.notes(closestTo: "When is the trip", limit: 5).map(\.id) == [flight.id])
        #expect(await memory.notes(closestTo: "What did the doctor say", limit: 0).isEmpty)
    }

    @Test("Notes saved before the model existed are read too")
    func readsOldNotes() async throws {
        let path = temporaryDatabaseURL()
        let salt = said("Cut down on salt")
        await (try SQLiteMemory(path: path)).record(salt)
        let memory = try SQLiteMemory(path: path, encoder: SubjectEncoder())
        #expect(await memory.notes(closestTo: "doctor", limit: 5).map(\.id) == [salt.id])
        // A new model does not mix its numbers with the old one's.
        let later = try SQLiteMemory(path: path, encoder: SubjectEncoder(name: "subjects-2"))
        #expect(await later.notes(closestTo: "doctor", limit: 5).map(\.id) == [salt.id])
    }

    @Test("Earlier questions are not notes")
    func leavesOutQuestions() async throws {
        let memory = try SQLiteMemory(path: temporaryDatabaseURL(), encoder: SubjectEncoder())
        await memory.record(said("What did the doctor say?"))
        await memory.record(said("Find what the doctor said", route: .recall))
        #expect(await memory.notes(closestTo: "doctor", limit: 5).isEmpty)
    }

    @Test("A deleted note is gone")
    func deletes() async throws {
        let memory = try SQLiteMemory(path: temporaryDatabaseURL(), encoder: SubjectEncoder())
        let salt = said("Cut down on salt")
        await memory.record(salt)
        await memory.readNewNotes()
        await memory.delete(salt.id)
        #expect(await memory.notes(closestTo: "doctor", limit: 5).isEmpty)
    }

    @Test("Forgetting a fact also hides the note it came from, for good")
    func forgetsTheSource() async throws {
        let path = temporaryDatabaseURL()
        let memory = try SQLiteMemory(path: path, encoder: SubjectEncoder())
        let allergy = said("Riya is allergic to peanuts")
        await memory.record(allergy)
        #expect(await memory.notes(closestTo: "doctor", limit: 5).count == 1)
        let source = try await memory.captureTurn(forCapture: allergy.id)
        let fact = try await memory.setFact(
            MemoryFactInput(key: "person/riya/allergy", value: "peanuts", sourceTurn: source.lsn, confidence: 1), ifLSN: nil)
        try await memory.forgetFact(forKey: fact.key, ifLSN: fact.lsn)
        #expect(await memory.notes(closestTo: "doctor", limit: 5).isEmpty)
        let later = try SQLiteMemory(path: path, encoder: SubjectEncoder(name: "subjects-2"))
        #expect(await later.notes(closestTo: "doctor", limit: 5).isEmpty)
    }

    @Test("Packing keeps the angle between vectors")
    func packs() {
        let a = (0..<384).map { Float(sin(Double($0))) }, b = (0..<384).map { Float(cos(Double($0) * 1.3) + sin(Double($0))) }
        func unit(_ v: [Float]) -> [Float] { let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot(); return v.map { $0 / n } }
        let exact = zip(unit(a), unit(b)).reduce(0) { $0 + $1.0 * $1.1 }
        let packed = SQLiteStore.packed(b).withUnsafeBytes { SQLiteStore.closeness(unit(a), $0) }
        #expect(abs(exact - packed) < 0.005)
        #expect(SQLiteStore.packed([0, 0]) == [0, 0])
    }
}

@Suite("The sentence model", .enabled(if: hasModel, "run scripts/prepare-meaning-model.py first"))
struct MeaningModelTests {
    /// Ids from the original tokenizer.
    @Test func splitsWordsLikeTheOriginal() throws {
        let words = try String(contentsOf: modelDirectory.appending(path: "MeaningWords.txt"), encoding: .utf8)
        let pieces = try #require(WordPieces(words: words))
        let expected: [String: [Int32]] = [
            "Dr. Mehta said: cut down on salt!": [101, 2852, 1012, 2033, 22893, 2056, 1024, 3013, 2091, 2006, 5474, 999, 102],
            "Café at 6:30, naïve Zoë’s idea": [101, 7668, 2012, 1020, 1024, 2382, 1010, 15743, 11199, 1521, 1055, 2801, 102],
            "unbelievably antidisestablishmentarianism":
                [101, 4895, 8671, 2666, 3567, 6321, 3424, 10521, 4355, 7875, 13602, 3672, 12199, 2964, 102],
            "हमें कल मिलना है 東京 ok 🙂":
                [101, 1339, 29867, 1315, 29870, 1331, 29877, 29870, 29863, 29876, 1339, 1879, 1755, 7929, 100, 102],
            "  tabs\tand\nlines  ": [101, 21628, 2015, 1998, 3210, 102],
        ]
        for (text, ids) in expected { #expect(pieces.encode(text) == ids, "\(text)") }
        let long = pieces.encode(String(repeating: "salt ", count: 400))
        #expect(long.count == WordPieces.length && long.last == 102)
    }

    /// Made-up notes and questions that mostly share no words. No real user data.
    @Test func findsTheRightNote() async throws {
        struct Fixture: Decodable {
            struct Question: Decodable { let question: String, note: Int }
            let notes: [String], questions: [Question]
        }
        let file = try #require(Bundle.module.url(forResource: "recall-questions", withExtension: "json", subdirectory: "Fixtures"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file))
        let memory = try SQLiteMemory(path: temporaryDatabaseURL(), encoder: CoreMLMeaningEncoder(directory: modelDirectory))
        for note in fixture.notes { await memory.record(said(note)) }
        var first = 0, amongFive = 0
        for asked in fixture.questions {
            let found = await memory.notes(closestTo: asked.question, limit: 5).map(\.shipped)
            if found.first == fixture.notes[asked.note] { first += 1 }
            if found.contains(fixture.notes[asked.note]) { amongFive += 1 }
        }
        print("PIKO_RECALL first=\(first) amongFive=\(amongFive) of=\(fixture.questions.count)")
        #expect(first >= 42)
        #expect(amongFive >= 48)
    }
}
