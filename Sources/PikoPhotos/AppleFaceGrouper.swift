#if !targetEnvironment(macCatalyst) // MediaIntelligence is not there; only `make measure` builds for it.
import CoreGraphics
import Foundation
import ImageIO
import MediaIntelligence
import UniformTypeIdentifiers
import Vision

/// Apple's on-device face grouping. It reads files only, so each picture is written to a
/// temporary file and deleted as soon as its faces are stored.
@available(iOS 27.0, macOS 27.0, *)
public actor AppleFaceGrouper: FaceGrouper {
    private let analyzer: FaceGroupAnalyzer

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var directory = directory
        try directory.setResourceValues(values)
        analyzer = try FaceGroupAnalyzer(workingDirectory: directory)
    }

    public func add(_ image: CGImage, photo: String, second: Double) async throws {
        #if targetEnvironment(simulator)
        // The analyzer crashes the whole app when it cannot start its model, as in the simulator
        // (iOS 27.0: "detectFaces(with:) tried to resume its continuation more than once").
        throw PictureEncoderError.modelMissing
        #else
        // Looking first keeps most pictures away from it, and fails safely if Vision is unavailable.
        guard try await !DetectFaceRectanglesRequest().perform(on: image).isEmpty else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("face-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PictureEncoderError.badImage
        }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw PictureEncoderError.badImage }
        let asset = MediaIntelligenceImageAsset(id: .init("\(photo)#\(second)"), kind: .url(file))
        for try await _ in try await analyzer.insertOrUpdateAssets([asset]) {}
        #endif
    }

    public func remove(_ photos: Set<String>) async throws {
        var gone: [MediaIntelligenceImageAsset.ID] = []
        for try await id in analyzer.allAssetIDs where photos.contains(Self.parts(id).photo) { gone.append(id) }
        if !gone.isEmpty { try await analyzer.deleteAssets(gone) }
    }

    public func regroup() async throws {
        guard await analyzer.state != .ready else { return }
        try await analyzer.update()
    }

    public func faces() async throws -> [SeenFace] {
        var found: [SeenFace] = []
        for try await face in analyzer.allFaces {
            let (photo, second) = Self.parts(face.assetID)
            found.append(SeenFace(photo: photo, second: second, bounds: face.bounds, group: face.entityID?.rawValue))
        }
        return found
    }

    private static func parts(_ id: MediaIntelligenceImageAsset.ID) -> (photo: String, second: Double) {
        guard let mark = id.rawValue.lastIndex(of: "#") else { return (id.rawValue, 0) }
        return (String(id.rawValue[..<mark]), Double(id.rawValue[id.rawValue.index(after: mark)...]) ?? 0)
    }
}
#endif
