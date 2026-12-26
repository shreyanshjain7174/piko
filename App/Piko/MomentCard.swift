import AVKit
import Photos
import PikoPhotos
import PikoUI
import SwiftUI

/// One big photo filling the screen, the runners-up in a strip, and a way to say more.
struct MomentStage: View {
    let answer: MomentAnswer
    let onFace: (SeenFace) -> Void
    let onTellMore: () -> Void
    @State private var chosen: String?
    @State private var isOpen = false
    @Environment(\.pikoTheme) private var theme

    private var current: PhotoIndexStore.Match? {
        answer.matches.first { $0.record.id == chosen } ?? answer.matches.first
    }

    var body: some View {
        if let current {
            // At the largest text sizes the words no longer fit under a photo, so everything scrolls.
            ViewThatFits(in: .vertical) {
                VStack(spacing: 16) { photo(current); details(current) }
                ScrollView { VStack(spacing: 16) { photo(current).frame(height: 360); details(current) } }
            }
            .ignoresSafeArea(edges: .top)
        } else {
            VStack(spacing: 20) {
                line.multilineTextAlignment(.center)
                if answer.line == PhotoRecall.noAccess { PhotoSettingsButton() }
            }
            .padding(24)
        }
    }

    private var line: some View {
        Text(answer.line)
            .font(.title3.weight(.semibold))
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("moment.line")
    }

    private func photo(_ match: PhotoIndexStore.Match) -> some View {
        Button { isOpen = true } label: {
            MomentPicture(id: match.record.id, side: 1600)
                .overlay {
                    if match.record.isVideo {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 60))
                            .foregroundStyle(.white, .black.opacity(0.45))
                    }
                }
                .overlay(alignment: .top) {
                    // Keeps the clock and battery readable over a bright sky.
                    LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 110)
                }
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: 260, idealHeight: 260, maxHeight: .infinity)
        .accessibilityLabel(Self.label(match.record))
        .accessibilityHint(match.record.isVideo ? "Plays the video" : "Opens the photo")
        .accessibilityIdentifier("moment.main")
        .fullScreenCover(isPresented: $isOpen) { MomentViewer(match: match) }
    }

    private func details(_ current: PhotoIndexStore.Match) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            line
            if answer.matches.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(answer.matches, id: \.record.id) { match in
                            let isCurrent = match.record.id == current.record.id
                            Button { chosen = match.record.id } label: {
                                MomentPicture(id: match.record.id, side: 240)
                                    .frame(width: 60, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(isCurrent ? theme.accent : .clear, lineWidth: 3)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Self.label(match.record))
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -20)
            }
            if let stranger = answer.stranger { FacePicker(stranger: stranger, onFace: onFace) }
            Button("Not it? Tell me more", action: onTellMore)
                .buttonStyle(.pikoQuiet)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("moment.more")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    private static func label(_ record: PhotoRecord) -> String {
        let when = record.created?.formatted(date: .long, time: .omitted) ?? "unknown date"
        return "\(record.isVideo ? "Video" : "Photo"), \(when)"
    }
}

/// iOS asks about photos only once. After that, Piko's page in Settings is the only way to allow it.
struct PhotoSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
        .buttonStyle(.piko)
        .accessibilityIdentifier("photos.settings")
    }
}

/// "Which one is Riya?" with the faces Piko sees most and has no name for.
private struct FacePicker: View {
    let stranger: MomentAnswer.Stranger
    let onFace: (SeenFace) -> Void
    @Environment(\.pikoTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which one is \(stranger.name)?")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.ink)
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(Array(stranger.faces.enumerated()), id: \.offset) { index, face in
                        Button { onFace(face) } label: { FacePicture(face: face) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Person \(index + 1)")
                            .accessibilityHint("Remembers this person as \(stranger.name)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("moment.faces")
    }
}

private struct FacePicture: View {
    let face: SeenFace
    @State private var image: CGImage?
    @Environment(\.pikoTheme) private var theme

    var body: some View {
        Circle()
            .fill(theme.ground)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                }
            }
            .clipShape(Circle())
            .frame(width: 64, height: 64)
            .contentShape(Circle())
            .task(id: face.photo) {
                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [face.photo], options: nil).firstObject,
                      let photo = await PhotoKitSource.thumbnail(of: asset, side: 768) else { return }
                let size = CGSize(width: photo.width, height: photo.height)
                // A square around the face with some room, so hair and chin stay in.
                let side = max(face.bounds.width * size.width, face.bounds.height * size.height) * 1.5
                image = photo.cropping(to: CGRect(x: face.bounds.midX * size.width - side / 2,
                                                  y: face.bounds.midY * size.height - side / 2,
                                                  width: side, height: side))
            }
    }
}

/// Loads the copy already on this iPhone.
private struct MomentPicture: View {
    let id: String
    let side: CGFloat
    var fills = true
    @State private var image: CGImage?
    @Environment(\.pikoTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(fills ? AnyShapeStyle(theme.ground) : AnyShapeStyle(.clear))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: fills ? .fill : .fit)
                        .transition(.opacity)
                }
            }
            .clipped()
            // A filled picture is larger than its frame; without this it takes its neighbours' taps.
            .contentShape(Rectangle())
            .task(id: id) {
                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return }
                let loaded = await PhotoKitSource.thumbnail(of: asset, side: side)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            }
    }
}

private struct MomentViewer: View {
    let match: PhotoIndexStore.Match
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player)
            } else {
                MomentPicture(id: match.record.id, side: 2400, fills: false)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .padding()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("moment.close")
        }
        .task {
            guard match.record.isVideo,
                  let asset = PHAsset.fetchAssets(withLocalIdentifiers: [match.record.id], options: nil).firstObject,
                  let video = await PhotoKitSource.localVideo(asset) else { return }
            let player = AVPlayer(playerItem: AVPlayerItem(asset: video))
            // Start just before the part that matched.
            await player.seek(to: CMTime(seconds: max(0, match.second - 1), preferredTimescale: 600))
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause() }
    }
}
