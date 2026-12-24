import Foundation
import PikoKit
import SQLite3

/// One of the user's own notes that has no meaning vector yet.
public struct UnreadNote: Sendable, Equatable {
    public let turn: Int64
    public let text: String
}

/// Meaning vectors for the user's own words, in the `embeddings` table. Deleting a note deletes
/// its vector through the schema's triggers.
extension SQLiteStore {
    /// Things the user told Piko, oldest first. Questions are left out: the best match for a
    /// question would be the last time it was asked.
    public func notesWithoutMeaning(model: String, limit: Int) throws -> [UnreadNote] {
        try personalStatement("""
            SELECT t.lsn, t.text FROM results r
            JOIN turns t ON t.lsn = (SELECT min(lsn) FROM turns
                                     WHERE session = r.id AND role = 'user' AND text = r.shipped)
            WHERE r.route <> 'recall' AND trim(r.shipped) NOT LIKE '%?'
              AND NOT EXISTS (SELECT 1 FROM embeddings e WHERE e.ownerKind = 'turn'
                              AND e.ownerID = CAST(t.lsn AS TEXT) AND e.model IN (?, 'hidden'))
            ORDER BY t.lsn LIMIT ?
            """) { stmt in
            try bind(model, at: 1, in: stmt)
            try bind(Int64(limit), at: 2, in: stmt)
            return try allRows(stmt) { UnreadNote(turn: sqlite3_column_int64($0, 0), text: try text($0, column: 1)) }
        }
    }

    /// Does nothing if the note was deleted or hidden while its vector was being worked out.
    public func saveMeaning(_ vector: [Float], ofTurn turn: Int64, model: String) throws {
        try insertMeaning(Self.packed(vector), ofTurn: turn, model: model)
    }

    /// Keeps a note from ever being found by meaning, whichever model is in use.
    public func hideFromMeaning(turn: Int64) throws {
        try personalStatement("DELETE FROM embeddings WHERE ownerKind = 'turn' AND ownerID = ?") { stmt in
            try bind(String(turn), at: 1, in: stmt)
            try stepDone(stmt)
        }
        try insertMeaning([0], ofTurn: turn, model: Self.hidden)
    }

    /// Takes the place of a model's name in the row that marks a hidden note.
    private static let hidden = "hidden"

    private func insertMeaning(_ bytes: [Int8], ofTurn turn: Int64, model: String) throws {
        try personalStatement("""
            INSERT OR IGNORE INTO embeddings (ownerKind, ownerID, model, dimensions, vector, encoding)
            SELECT 'turn', CAST(lsn AS TEXT), ?, ?, ?, 'int8' FROM turns WHERE lsn = ?
              AND NOT EXISTS (SELECT 1 FROM embeddings WHERE ownerKind = 'turn'
                              AND ownerID = CAST(turns.lsn AS TEXT) AND model = 'hidden')
            """) { stmt in
            try bind(model, at: 1, in: stmt)
            try bind(Int64(bytes.count), at: 2, in: stmt)
            let status = bytes.withUnsafeBytes {
                sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count),
                                  unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard status == SQLITE_OK else { throw SQLiteStoreError.stepFailed("vector bind failed") }
            try bind(turn, at: 4, in: stmt)
            try stepDone(stmt)
        }
    }

    /// The notes closest in meaning to `question`, closest first.
    public func notes(closestTo question: [Float], model: String, limit: Int,
                      atLeast floor: Float) throws -> [CaptureResult] {
        precondition(question.count.isMultiple(of: 16), "closeness reads 16 numbers at a time")
        guard limit > 0 else { return [] }
        var best: [(turn: Int64, closeness: Float)] = []
        try personalStatement("""
            SELECT CAST(ownerID AS INTEGER), vector FROM embeddings
            WHERE ownerKind = 'turn' AND model = ? AND dimensions = ? AND encoding = 'int8'
            """) { stmt in
            try bind(model, at: 1, in: stmt)
            try bind(Int64(question.count), at: 2, in: stmt)
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                if let blob = sqlite3_column_blob(stmt, 1), Int(sqlite3_column_bytes(stmt, 1)) == question.count {
                    let closeness = Self.closeness(question, UnsafeRawBufferPointer(start: blob, count: question.count))
                    if closeness >= floor, best.count < limit || closeness > best[best.count - 1].closeness {
                        let place = best.firstIndex { $0.closeness < closeness } ?? best.count
                        best.insert((sqlite3_column_int64(stmt, 0), closeness), at: place)
                        if best.count > limit { best.removeLast() }
                    }
                }
                status = sqlite3_step(stmt)
            }
            guard status == SQLITE_DONE else { throw SQLiteStoreError.stepFailed("closest notes: \(status)") }
        }
        return try best.compactMap { try capture(ofTurn: $0.turn) }
    }

    private func capture(ofTurn turn: Int64) throws -> CaptureResult? {
        try personalStatement("""
            SELECT r.id, r.raw, r.shipped, r.route, r.profile, r.createdAt,
                   r.firstWordMS, r.transcribeMS, r.brainMS
            FROM turns t JOIN results r ON r.id = t.session WHERE t.lsn = ?
            """) { stmt in
            try bind(turn, at: 1, in: stmt)
            return try firstRow(stmt) { decodeCaptureResult(from: $0) } ?? nil
        }
    }

    /// One byte per number, stretched so the largest uses the full range.
    static func packed(_ vector: [Float]) -> [Int8] {
        let largest = vector.reduce(0) { max($0, abs($1)) }
        guard largest > 0 else { return [Int8](repeating: 0, count: vector.count) }
        return vector.map { Int8(($0 / largest * 127).rounded()) }
    }

    /// Cosine of the angle between a unit question and a packed note.
    static func closeness(_ question: [Float], _ note: UnsafeRawBufferPointer) -> Float {
        question.withUnsafeBytes { question in
            var products = SIMD16<Float>.zero
            var squares = SIMD16<Int32>.zero
            // 384 numbers, 16 at a time.
            for index in stride(from: 0, to: note.count - 15, by: 16) {
                let part = SIMD16<Int32>(truncatingIfNeeded: note.loadUnaligned(fromByteOffset: index, as: SIMD16<Int8>.self))
                products += question.loadUnaligned(fromByteOffset: index * 4, as: SIMD16<Float>.self) * SIMD16<Float>(part)
                squares &+= part &* part
            }
            let square = squares.wrappedSum()
            return square > 0 ? products.sum() / Float(square).squareRoot() : 0
        }
    }
}
