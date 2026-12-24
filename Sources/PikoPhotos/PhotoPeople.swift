import CoreGraphics
import Foundation

/// One face in one photo, or in one frame of a video.
public struct SeenFace: Sendable, Equatable {
    public var photo: String
    public var second: Double
    /// Fractions of the picture, measured from its top left.
    public var bounds: CGRect
    /// Faces of one person share a group. Nil until grouped. May change whenever faces are regrouped.
    public var group: String?

    public init(photo: String, second: Double, bounds: CGRect, group: String?) {
        self.photo = photo
        self.second = second
        self.bounds = bounds
        self.group = group
    }
}

/// Finds faces and sorts them by person, on this device. Knows no names.
public protocol FaceGrouper: Sendable {
    func add(_ image: CGImage, photo: String, second: Double) async throws
    func remove(_ photos: Set<String>) async throws
    /// Does nothing when no face changed since the last time.
    func regroup() async throws
    func faces() async throws -> [SeenFace]
}

/// The people in the photos, under the names the user gave them.
///
/// A name is tied to faces the user pointed at, not to a group, because groups are renumbered,
/// split and merged as photos arrive.
public actor PhotoPeople {
    private struct Anchor: Codable {
        var photo: String
        var second: Double
        var bounds: CGRect

        init(_ face: SeenFace) {
            photo = face.photo
            second = face.second
            bounds = face.bounds
        }

        func marks(_ face: SeenFace) -> Bool {
            guard face.photo == photo, face.second == second else { return false }
            let shared = face.bounds.intersection(bounds)
            guard !shared.isNull else { return false }
            let both = shared.width * shared.height
            return both > 0.5 * (face.bounds.width * face.bounds.height + bounds.width * bounds.height - both)
        }
    }

    private static let anchorsPerNaming = 12

    private let grouper: any FaceGrouper
    private let file: URL
    private var anchors: [String: [Anchor]]
    private var grouped: [SeenFace]?

    /// `namesFile` holds only names and where the faces are, never a picture.
    public init(grouper: any FaceGrouper, namesFile: URL) throws {
        self.grouper = grouper
        file = namesFile
        anchors = FileManager.default.fileExists(atPath: namesFile.path)
            ? try JSONDecoder().decode([String: [Anchor]].self, from: Data(contentsOf: namesFile)) : [:]
    }

    public var names: [String] { anchors.keys.sorted() }

    // MARK: Keeping up with the library

    func add(_ image: CGImage, photo: String, second: Double) async throws {
        try await grouper.add(image, photo: photo, second: second)
    }

    func remove(_ photos: Set<String>) async throws {
        try await grouper.remove(photos)
        grouped = nil
    }

    func regroup() async throws {
        try await grouper.regroup()
        grouped = nil
    }

    // MARK: Names

    public func name(_ face: SeenFace, as name: String) async throws {
        var same = [face]
        if let group = face.group {
            let others = try await faces().filter { $0.group == group && $0 != face }
            same += others.prefix(Self.anchorsPerNaming - 1)
            // The newest name for a person wins.
            for other in anchors.keys where other != name {
                anchors[other]?.removeAll { anchor in anchor.marks(face) || others.contains(where: anchor.marks) }
                if anchors[other]?.isEmpty == true { anchors[other] = nil }
            }
        }
        anchors[name, default: []] += same.map(Anchor.init)
        try save()
    }

    public func forget(_ name: String) throws {
        anchors[name] = nil
        try save()
    }

    // MARK: Looking people up

    /// Photos showing all of these people together. Names nobody was given are ignored.
    public func photos(with people: [String]) async throws -> Set<String> {
        let faces = try await faces()
        let sets = people.compactMap { anchors[$0] }.map { anchors in
            let groups = Self.groups(of: anchors, in: faces)
            return Set(faces.filter { $0.group.map(groups.contains) == true }.map(\.photo))
        }
        guard let first = sets.first else { return [] }
        return sets.dropFirst().reduce(first) { $0.intersection($1) }
    }

    /// Photos showing the owner: whoever clearly leads their selfies. Nil when nobody does.
    public func photosOfOwner(selfies: Set<String>) async throws -> Set<String>? {
        let faces = try await faces()
        let counts = Self.photosByGroup(faces.filter { selfies.contains($0.photo) })
            .mapValues(\.count).sorted { $0.value > $1.value }
        guard let top = counts.first, top.value >= 3, top.value >= 2 * (counts.dropFirst().first?.value ?? 0) else { return nil }
        return Set(faces.filter { $0.group == top.key }.map(\.photo))
    }

    /// The clearest face of each person without a name, most photographed first. Leaves out people
    /// seen only partway through videos, since there is no still photo of them to show.
    public func unnamed(limit: Int) async throws -> [SeenFace] {
        let faces = try await faces()
        let known = anchors.values.reduce(into: Set<String>()) { $0.formUnion(Self.groups(of: $1, in: faces)) }
        return Self.photosByGroup(faces)
            .filter { !known.contains($0.key) && $0.value.count > 1 }
            .sorted { ($0.value.count, $0.key) > ($1.value.count, $1.key) }
            .prefix(limit)
            .compactMap { group, _ in
                faces.filter { $0.group == group && $0.second == 0 }.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
            }
    }

    // MARK: Pieces

    private func faces() async throws -> [SeenFace] {
        if let grouped { return grouped }
        let found = try await grouper.faces()
        grouped = found
        return found
    }

    /// Groups holding a fair share of a name's faces, so one face sorted wrongly brings nobody in.
    private static func groups(of anchors: [Anchor], in faces: [SeenFace]) -> Set<String> {
        let byPhoto = Dictionary(grouping: faces, by: \.photo)
        let votes = anchors.compactMap { anchor in byPhoto[anchor.photo]?.first(where: anchor.marks)?.group }
        let counts = Dictionary(grouping: votes, by: \.self).mapValues(\.count)
        return Set(counts.filter { $0.value * 4 >= votes.count }.keys)
    }

    private static func photosByGroup(_ faces: [SeenFace]) -> [String: Set<String>] {
        faces.reduce(into: [:]) { found, face in
            if let group = face.group { found[group, default: []].insert(face.photo) }
        }
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(anchors).write(to: file, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = file
        try file.setResourceValues(values)
    }
}
