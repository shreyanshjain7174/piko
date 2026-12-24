import Foundation
import Photos
import PikoPhotos

/// What Home shows after looking for a photo or video.
struct MomentAnswer: Equatable {
    /// Everything said so far, so "it was at night" adds to it instead of replacing it.
    var request: String
    var matches: [PhotoIndexStore.Match]
    /// Shown earlier for this request and turned down.
    var turnedDown: Set<String>
    var line: String
}

/// Finds photos and videos on this iPhone. Reads the library, never changes it, never uses the network.
@MainActor
final class PhotoRecall: ObservableObject {
    /// Nil when nothing is being looked through.
    @Published private(set) var progress: PhotoIndexer.Progress?

    private struct Engine {
        let store: PhotoIndexStore
        let indexer: PhotoIndexer
        let search: PhotoSearch
        let encoder: CoreMLPictureEncoder
    }

    private var engine: Engine?
    private var indexing: Task<Void, Never>?

    static func indexURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("Photos/photos.sqlite")
    }

    static var hasAccess: Bool {
        [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    private func load() throws -> Engine {
        if let engine { return engine }
        guard let models = Bundle.main.url(forResource: "picture", withExtension: nil) else {
            throw PictureEncoderError.modelMissing
        }
        let encoder = try CoreMLPictureEncoder(directory: models)
        let store = try PhotoIndexStore(url: Self.indexURL(), encoderName: CoreMLPictureEncoder.name)
        let made = Engine(store: store,
                          indexer: PhotoIndexer(source: PhotoKitSource(), encoder: encoder, store: store),
                          search: PhotoSearch(encoder: encoder, store: store), encoder: encoder)
        engine = made
        return made
    }

    /// Catches the index up with the library. Only does anything once the user has allowed photos,
    /// so opening Piko never asks for them.
    func catchUp() {
        guard Self.hasAccess, indexing == nil || indexing?.isCancelled == true, let engine = try? load() else { return }
        let paused = indexing
        indexing = Task(priority: .utility) { [weak self] in
            // A paused run finishes the photo it is on before the next one starts.
            await paused?.value
            try? await engine.indexer.run { [weak self] value in
                await MainActor.run { self?.progress = value.done < value.total ? value : nil }
            }
            guard !Task.isCancelled else { return }
            self?.progress = nil
            self?.indexing = nil
        }
    }

    /// Stops between two photos; the next `catchUp` continues from there.
    func pause() {
        indexing?.cancel()
    }

    func find(_ query: MomentQuery, request: String, turnedDown: Set<String> = []) async -> MomentAnswer {
        func answer(_ line: String, _ matches: [PhotoIndexStore.Match] = []) -> MomentAnswer {
            MomentAnswer(request: request, matches: matches, turnedDown: turnedDown, line: line)
        }
        if !Self.hasAccess {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard status == .authorized || status == .limited else {
                return answer("I can't see your photos yet. Turn on Photos for Piko in the Settings app.")
            }
        }
        do {
            let engine = try load()
            catchUp()
            // The first look can come before anything is indexed. Give the newest photos a moment.
            for _ in 0..<20 where try await engine.store.indexed().isEmpty && indexing != nil {
                try await Task.sleep(for: .milliseconds(250))
            }
            let found = try await engine.search.find(query, excluding: turnedDown)
            let stillLooking = progress.map { $0.total - $0.done } ?? 0
            let rest = stillLooking > 0 ? " I still have \(stillLooking.formatted()) more to look through." : ""
            guard let best = found.matches.first else {
                return answer("I couldn't find one like that." + rest)
            }
            let what = best.record.isVideo ? "video" : "photo"
            let when = best.record.created.map { " from \($0.formatted(date: .long, time: .omitted))" } ?? ""
            return answer((found.isConfident ? "Is it this \(what)\(when)?"
                           : "I'm not sure, but this \(what)\(when) is the closest.") + rest, found.matches)
        } catch {
            return answer("I couldn't look through your photos just now.")
        }
    }
}
