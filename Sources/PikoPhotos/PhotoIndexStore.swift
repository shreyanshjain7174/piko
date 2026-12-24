import Accelerate
import Foundation
import SQLite3

/// One photo or video as the library describes it. Holds no picture.
public struct PhotoRecord: Sendable, Equatable {
    public var id: String
    public var created: Date?
    public var modified: Date?
    public var isVideo: Bool
    public var isSelfie: Bool
    public var isScreenshot: Bool

    public init(id: String, created: Date?, modified: Date? = nil, isVideo: Bool = false,
                isSelfie: Bool = false, isScreenshot: Bool = false) {
        self.id = id
        self.created = created
        self.modified = modified
        self.isVideo = isVideo
        self.isSelfie = isSelfie
        self.isScreenshot = isScreenshot
    }
}

/// The picture vectors, in their own file: a cache that can always be rebuilt from the library,
/// so it stays out of backups and wiping it means deleting it.
public actor PhotoIndexStore {
    public struct Failure: Error { public let message: String }

    public struct Match: Sendable, Equatable {
        public var record: PhotoRecord
        /// Where in a video the match is. Zero for photos.
        public var second: Double
        public var closeness: Float
    }

    /// Closed on deinit; only this actor touches it.
    private final class Connection: @unchecked Sendable {
        var handle: OpaquePointer?
        deinit { sqlite3_close_v2(handle) }
    }

    private let connection = Connection()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL, encoderName: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &connection.handle) == SQLITE_OK else {
            throw Failure(message: String(cString: sqlite3_errmsg(connection.handle)))
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try file.setResourceValues(values)
        try Self.execute(connection, """
            PRAGMA journal_mode = TRUNCATE;
            PRAGMA foreign_keys = ON;
            CREATE TABLE IF NOT EXISTS meta(name TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS asset(id TEXT PRIMARY KEY, created REAL, modified REAL,
                video INTEGER NOT NULL, selfie INTEGER NOT NULL, screenshot INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS frame(asset TEXT NOT NULL REFERENCES asset(id) ON DELETE CASCADE,
                second REAL NOT NULL, vector BLOB NOT NULL, PRIMARY KEY(asset, second));
            CREATE TABLE IF NOT EXISTS listened(asset TEXT PRIMARY KEY REFERENCES asset(id) ON DELETE CASCADE);
            CREATE TABLE IF NOT EXISTS heard(asset TEXT NOT NULL REFERENCES asset(id) ON DELETE CASCADE,
                second REAL NOT NULL, text TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS heard_asset ON heard(asset);
            """)
        // Vectors from two models cannot be compared, so a new model starts over.
        var stored: String?
        try Self.query(connection, "SELECT value FROM meta WHERE name = 'encoder'") { stored = Self.text($0, 0) }
        if stored != encoderName {
            try Self.execute(connection, "DELETE FROM frame; DELETE FROM asset;")
            try Self.query(connection, "INSERT OR REPLACE INTO meta VALUES('encoder', ?)", [.text(encoderName)])
        }
    }

    public func save(_ record: PhotoRecord, frames: [(second: Double, vector: [Float])]) throws {
        try Self.execute(connection, "BEGIN IMMEDIATE")
        do {
            try Self.query(connection, "DELETE FROM asset WHERE id = ?", [.text(record.id)])
            try Self.query(connection, "INSERT INTO asset VALUES(?, ?, ?, ?, ?, ?)", [
                .text(record.id), .date(record.created), .date(record.modified),
                .flag(record.isVideo), .flag(record.isSelfie), .flag(record.isScreenshot),
            ])
            for frame in frames {
                try Self.query(connection, "INSERT OR REPLACE INTO frame VALUES(?, ?, ?)",
                               [.text(record.id), .number(frame.second), .blob(Self.packed(frame.vector))])
            }
            try Self.execute(connection, "COMMIT")
        } catch {
            try? Self.execute(connection, "ROLLBACK")
            throw error
        }
    }

    public func remove(_ ids: some Sequence<String> & Sendable) throws {
        for id in ids { try Self.query(connection, "DELETE FROM asset WHERE id = ?", [.text(id)]) }
    }

    /// Every indexed id with the edit date it was indexed at.
    public func indexed() throws -> [String: Date?] {
        var found: [String: Date?] = [:]
        try Self.query(connection, "SELECT id, modified FROM asset") { row in
            found[Self.text(row, 0)] = .some(Self.date(row, 1))
        }
        return found
    }

    /// Photos that had no picture on this device when they were last tried.
    public func withoutPicture() throws -> Set<String> {
        var found: Set<String> = []
        try Self.query(connection, "SELECT id FROM asset WHERE id NOT IN (SELECT asset FROM frame)") { row in
            found.insert(Self.text(row, 0))
        }
        return found
    }

    public func saveWords(_ words: [(second: Double, text: String)], for id: String) throws {
        try Self.execute(connection, "BEGIN IMMEDIATE")
        do {
            try Self.query(connection, "DELETE FROM heard WHERE asset = ?", [.text(id)])
            for phrase in words {
                try Self.query(connection, "INSERT INTO heard VALUES(?, ?, ?)", [.text(id), .number(phrase.second), .text(phrase.text)])
            }
            try Self.query(connection, "INSERT OR REPLACE INTO listened VALUES(?)", [.text(id)])
            try Self.execute(connection, "COMMIT")
        } catch {
            try? Self.execute(connection, "ROLLBACK")
            throw error
        }
    }

    public func listened() throws -> Set<String> {
        var found: Set<String> = []
        try Self.query(connection, "SELECT asset FROM listened") { found.insert(Self.text($0, 0)) }
        return found
    }

    /// Videos in which most of these words are heard, with the share heard and where it starts.
    public func hearing(_ words: String) throws -> [String: (share: Double, second: Double)] {
        let wanted = Self.words(words)
        guard !wanted.isEmpty else { return [:] }
        var heard: [String: (words: Set<String>, best: Int, second: Double)] = [:]
        try Self.query(connection, "SELECT asset, second, text FROM heard ORDER BY asset, second") { row in
            let shared = Self.words(Self.text(row, 2)).intersection(wanted)
            guard !shared.isEmpty else { return }
            var entry = heard[Self.text(row, 0)] ?? ([], 0, 0)
            entry.words.formUnion(shared)
            if shared.count > entry.best { (entry.best, entry.second) = (shared.count, sqlite3_column_double(row, 1)) }
            heard[Self.text(row, 0)] = entry
        }
        return heard.compactMapValues { entry in
            let share = Double(entry.words.count) / Double(wanted.count)
            return share >= 0.6 ? (share, entry.second) : nil
        }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init))
    }

    public func selfies() throws -> Set<String> {
        var found: Set<String> = []
        try Self.query(connection, "SELECT id FROM asset WHERE selfie = 1") { found.insert(Self.text($0, 0)) }
        return found
    }

    /// The closest moments to `vector`, one entry per photo or video, best first.
    public func nearest(to vector: [Float], matching query: MomentQuery, among: Set<String>? = nil,
                        excluding: Set<String> = [],
                        limit: Int) throws -> [Match] {
        var clauses = [query.wantsScreenshot ? "screenshot = 1" : "screenshot = 0"]
        var values: [Value] = []
        if query.kind != .any { clauses.append("video = \(query.kind == .video ? 1 : 0)") }
        if query.isSelfie { clauses.append("selfie = 1") }
        if let dates = query.dates {
            clauses.append("created >= ? AND created < ?")
            values += [.date(dates.start), .date(dates.end)]
        }
        var best: [String: Match] = [:]
        var frame = [Float](repeating: 0, count: vector.count)
        try Self.query(connection, """
            SELECT a.id, a.created, a.modified, a.video, a.selfie, a.screenshot, f.second, f.vector
            FROM asset a JOIN frame f ON f.asset = a.id WHERE \(clauses.joined(separator: " AND "))
            """, values) { row in
            let id = Self.text(row, 0)
            guard !excluding.contains(id), among?.contains(id) != false, Self.unpack(row, 7, into: &frame) else { return }
            let closeness = vDSP.dot(vector, frame)
            guard closeness > best[id]?.closeness ?? -.infinity else { return }
            best[id] = Match(
                record: PhotoRecord(id: id, created: Self.date(row, 1), modified: Self.date(row, 2),
                                    isVideo: sqlite3_column_int(row, 3) == 1, isSelfie: sqlite3_column_int(row, 4) == 1,
                                    isScreenshot: sqlite3_column_int(row, 5) == 1),
                second: sqlite3_column_double(row, 6), closeness: closeness)
        }
        return Array(best.values.sorted { ($0.closeness, $0.record.id) > ($1.closeness, $1.record.id) }.prefix(limit))
    }

    // MARK: SQLite

    private enum Value {
        case text(String), number(Double), date(Date?), flag(Bool), blob(Data)
    }

    private static func execute(_ connection: Connection, _ sql: String) throws {
        guard sqlite3_exec(connection.handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw Failure(message: String(cString: sqlite3_errmsg(connection.handle)))
        }
    }

    private static func query(_ connection: Connection, _ sql: String, _ values: [Value] = [],
                              row: (OpaquePointer) -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(connection.handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure(message: String(cString: sqlite3_errmsg(connection.handle)))
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, transient)
            case .number(let number): sqlite3_bind_double(statement, index, number)
            case .flag(let flag): sqlite3_bind_int(statement, index, flag ? 1 : 0)
            // Date's own reference point, so a date reads back exactly and an unedited photo stays unedited.
            case .date(let date?): sqlite3_bind_double(statement, index, date.timeIntervalSinceReferenceDate)
            case .date(nil): sqlite3_bind_null(statement, index)
            case .blob(let data):
                _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient) }
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return
            default: throw Failure(message: String(cString: sqlite3_errmsg(connection.handle)))
            }
        }
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(row, column).map { String(cString: $0) } ?? ""
    }

    private static func date(_ row: OpaquePointer, _ column: Int32) -> Date? {
        sqlite3_column_type(row, column) == SQLITE_NULL ? nil
            : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, column))
    }

    /// Half precision: half the space, and far finer than the difference between two photos.
    private static func packed(_ vector: [Float]) -> Data {
        vector.map { Float16($0) }.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static func unpack(_ row: OpaquePointer, _ column: Int32, into vector: inout [Float]) -> Bool {
        let count = vector.count
        guard let bytes = sqlite3_column_blob(row, column), Int(sqlite3_column_bytes(row, column)) == count * 2 else {
            return false
        }
        return vector.withUnsafeMutableBufferPointer { target in
            var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes), height: 1,
                                       width: vImagePixelCount(count), rowBytes: count * 2)
            var output = vImage_Buffer(data: target.baseAddress, height: 1,
                                       width: vImagePixelCount(count), rowBytes: count * 4)
            return vImageConvert_Planar16FtoPlanarF(&source, &output, 0) == kvImageNoError
        }
    }
}
