import AVFoundation
import CoreGraphics
import Foundation
@preconcurrency import Photos
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The user's own photo library, read only. Every request forbids the network, so a photo that
/// lives only in iCloud is indexed from the small copy on this device or not at all.
public struct PhotoKitSource: PhotoSource {
    /// Three times the picture model's input, so faces in a group photo are still clear enough to tell apart.
    private static let side: CGFloat = 768
    private static let framesPerVideo = 6

    public init() {}

    public func records() async throws -> [PhotoRecord] {
        var selfies: Set<String> = []
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumSelfPortraits, options: nil)
            .enumerateObjects { album, _, _ in
                PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
                    selfies.insert(asset.localIdentifier)
                }
            }
        var records: [PhotoRecord] = []
        PHAsset.fetchAssets(with: nil).enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image || asset.mediaType == .video else { return }
            records.append(PhotoRecord(
                id: asset.localIdentifier, created: asset.creationDate, modified: asset.modificationDate,
                isVideo: asset.mediaType == .video, isSelfie: selfies.contains(asset.localIdentifier),
                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot)))
        }
        return records
    }

    public func pictures(for record: PhotoRecord) async -> [(second: Double, image: CGImage)] {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [record.id], options: nil).firstObject else { return [] }
        if asset.mediaType == .video {
            let frames = await Self.frames(of: asset)
            if !frames.isEmpty { return frames }
        }
        return await Self.thumbnail(of: asset, side: Self.side).map { [(0, $0)] } ?? []
    }

    /// The best copy already on this device. Never downloads.
    public static func thumbnail(of asset: PHAsset, side: CGFloat) async -> CGImage? {
        // The exact size needs the full file. When that is only in iCloud, the fast mode still
        // returns whatever small copy the library keeps locally.
        if let image = await request(asset, side: side, mode: .highQualityFormat) { return image }
        return await request(asset, side: side, mode: .fastFormat)
    }

    private static func request(_ asset: PHAsset, side: CGFloat, mode: PHImageRequestOptionsDeliveryMode) async -> CGImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = mode
        options.resizeMode = .fast
        return await withCheckedContinuation { continuation in
            // Both modes call back exactly once.
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options
            ) { image, _ in
                #if canImport(UIKit)
                continuation.resume(returning: image?.cgImage)
                #else
                continuation.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #endif
            }
        }
    }

    private static func frames(of asset: PHAsset) async -> [(second: Double, image: CGImage)] {
        guard let video = await localVideo(asset), asset.duration > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: video)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        // Any frame close by will do, and is much faster than an exact one.
        let count = min(framesPerVideo, max(1, Int(asset.duration / 2)))
        let step = asset.duration / Double(count)
        let slack = CMTime(seconds: step / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        var frames: [(second: Double, image: CGImage)] = []
        for index in 0..<count {
            let time = CMTime(seconds: step * (Double(index) + 0.5), preferredTimescale: 600)
            if let found = try? await generator.image(at: time) {
                frames.append((max(0, found.actualTime.seconds), found.image))
            }
        }
        return frames
    }

    /// Nil when the video is not on this device.
    public static func localVideo(_ asset: PHAsset) async -> AVAsset? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .fastFormat
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                nonisolated(unsafe) let video = video
                continuation.resume(returning: video)
            }
        }
    }
}
