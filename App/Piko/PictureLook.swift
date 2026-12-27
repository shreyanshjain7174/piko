import ImageIO
import Photos
import PikoBrain
import PikoPhotos
import PikoUI
import SwiftUI

/// The picture the user is asking about, and what Piko said about it.
struct LookedAtPicture: Equatable {
    let id = UUID()
    let image: CGImage
    var line: String

    static func == (one: Self, other: Self) -> Bool { one.id == other.id && one.line == other.line }
}

/// Finds the picture someone means by "this". Reads it on this iPhone and keeps no copy.
@MainActor
enum PictureInView {
    /// Long enough to take a screenshot and then open Piko, short enough not to answer from an old one.
    private static let recent: TimeInterval = 10 * 60
    private static let side: CGFloat = 1200

    static func newestScreenshot(anyAge: Bool, now: Date = .now) async -> CGImage? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        guard let newest = PHAsset.fetchAssets(with: .image, options: options).firstObject, let taken = newest.creationDate,
              anyAge || now.timeIntervalSince(taken) < recent else { return nil }
        return await PhotoKitSource.thumbnail(of: newest, side: side)
    }

    static func photo(_ id: String) async -> CGImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        return await PhotoKitSource.thumbnail(of: asset, side: side)
    }

    /// An image another app handed over with "Open in Piko". iOS makes a copy for Piko, deleted here once read.
    static func opened(_ url: URL) -> CGImage? {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: side * 2] as CFDictionary
        let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
        if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: url) }
        return image
    }
}

/// The picture and what Piko says about it. Laid out like `MomentStage`. The next question, asked
/// with the usual button, is about it too.
struct LookStage: View {
    let picture: LookedAtPicture
    @State private var isOpen = false
    @Environment(\.pikoTheme) private var theme

    var body: some View {
        // At the largest text sizes the words no longer fit under a picture, so everything scrolls.
        ViewThatFits(in: .vertical) {
            VStack(spacing: 16) { image; details }
            ScrollView { VStack(spacing: 16) { image.frame(height: 360); details } }
        }
        .ignoresSafeArea(edges: .top)
    }

    private var image: some View {
        Button { isOpen = true } label: {
            Color.clear
                .overlay(alignment: .top) {
                    Image(decorative: picture.image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                }
                .overlay(alignment: .top) {
                    // Keeps the clock and battery readable over a bright picture.
                    LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 110)
                }
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32, style: .continuous))
                // A filled picture is larger than its frame; without this it takes its neighbours' taps.
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: 260, idealHeight: 260, maxHeight: .infinity)
        .accessibilityLabel("The picture you asked about")
        .accessibilityHint("Opens the picture")
        .accessibilityIdentifier("look.picture")
        .fullScreenCover(isPresented: $isOpen) { viewer }
    }

    private var details: some View {
        Text(picture.line)
            .font(.title3.weight(.semibold))
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .accessibilityIdentifier("look.line")
    }

    private var viewer: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(decorative: picture.image, scale: 1).resizable().aspectRatio(contentMode: .fit)
            Button { isOpen = false } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .padding()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("look.close")
        }
    }
}
