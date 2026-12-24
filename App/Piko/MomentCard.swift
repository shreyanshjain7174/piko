import AVKit
import Photos
import PikoPhotos
import PikoUI
import SwiftUI

/// One big photo, the runners-up in a strip, and a way to say more.
struct MomentCard: View {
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
        VStack(alignment: .leading, spacing: 14) {
            Text(answer.line)
                .font(.headline)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("moment.line")
            if let current {
                Button { isOpen = true } label: {
                    MomentPicture(id: current.record.id, side: 1200)
                        .aspectRatio(4 / 5, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .overlay {
                            if current.record.isVideo {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 54))
                                    .foregroundStyle(.white, .black.opacity(0.45))
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.label(current.record))
                .accessibilityHint(current.record.isVideo ? "Plays the video" : "Opens the photo")
                .accessibilityIdentifier("moment.main")
                .fullScreenCover(isPresented: $isOpen) { MomentViewer(match: current) }
                if answer.matches.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(answer.matches, id: \.record.id) { match in
                                Button { chosen = match.record.id } label: {
                                    MomentPicture(id: match.record.id, side: 240)
                                        .frame(width: 64, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .opacity(match.record.id == current.record.id ? 1 : 0.6)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Self.label(match.record))
                                .accessibilityAddTraits(match.record.id == current.record.id ? .isSelected : [])
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                if let stranger = answer.stranger {
                    FacePicker(stranger: stranger, onFace: onFace)
                }
                Button("Not it? Tell me more", action: onTellMore)
                    .buttonStyle(.pikoQuiet)
                    .accessibilityIdentifier("moment.more")
            }
        }
    }

    private static func label(_ record: PhotoRecord) -> String {
        let when = record.created?.formatted(date: .long, time: .omitted) ?? "unknown date"
        return "\(record.isVideo ? "Video" : "Photo"), \(when)"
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
