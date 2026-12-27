import Foundation
import Photos
import PikoPhotos

/// What Home shows after looking for a photo or video.
struct MomentAnswer: Equatable {
    struct Stranger: Equatable {
        var name: String
        var faces: [SeenFace]
    }

    /// Everything understood so far, so "it was at night" adds to it instead of replacing it.
    var query: MomentQuery
    var matches: [PhotoIndexStore.Match]
    /// Shown earlier for this request and turned down.
    var turnedDown: Set<String>
    var line: String
    /// Someone they named whom Piko cannot recognise yet, and the faces it could be.
    var stranger: Stranger?
    /// A weak match found before every photo was looked through. Worth another look afterwards.
    var isEarlyGuess = false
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
        let people: PhotoPeople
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

    static let noAccess = "I can't see your photos yet. In Settings, open Apps, then Piko, then Photos, and choose Full Access."

    /// Asks the first time. After that, only the Settings app can change the answer.
    static func requestAccess() async -> Bool {
        if hasAccess { return true }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private func load() throws -> Engine {
        if let engine { return engine }
        guard let models = Bundle.main.url(forResource: "picture", withExtension: nil) else {
            throw PictureEncoderError.modelMissing
        }
        let encoder = try CoreMLPictureEncoder(directory: models)
        let store = try PhotoIndexStore(url: Self.indexURL(), encoderName: CoreMLPictureEncoder.name)
        let folder = try Self.indexURL().deletingLastPathComponent()
        let people = try PhotoPeople(grouper: AppleFaceGrouper(directory: folder.appendingPathComponent("faces")),
                                     namesFile: folder.appendingPathComponent("names.json"))
        let made = Engine(store: store,
                          indexer: PhotoIndexer(source: PhotoKitSource(), encoder: encoder, store: store, people: people,
                                                listener: SpeechVideoListener()),
                          search: PhotoSearch(encoder: encoder, store: store), encoder: encoder, people: people)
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

    /// Returns once nothing is left to look through.
    func finishLooking() async {
        for await value in $progress.values where value == nil { return }
    }

    func names() async -> [String] {
        await (try? load())?.people.names ?? []
    }

    func forget(_ name: String) async throws {
        try await load().people.forget(name)
    }

    /// The user tapped the face that belongs to the name they said. Looks again, now knowing it.
    func remember(_ face: SeenFace, for answer: MomentAnswer) async -> MomentAnswer {
        guard let name = answer.stranger?.name, let people = try? load().people,
              (try? await people.name(face, as: name)) != nil else {
            var failed = answer
            failed.line = "I couldn't remember that face just now."
            return failed
        }
        return await find(answer.query, turnedDown: answer.turnedDown)
    }

    func find(_ request: MomentQuery, turnedDown: Set<String> = []) async -> MomentAnswer {
        var query = request
        func answer(_ line: String, _ matches: [PhotoIndexStore.Match] = []) -> MomentAnswer {
            MomentAnswer(query: query, matches: matches, turnedDown: turnedDown, line: line)
        }
        guard await Self.requestAccess() else { return answer(Self.noAccess) }
        do {
            let engine = try load()
            catchUp()
            // The first look can come before anything is indexed. Give the newest photos a moment.
            for _ in 0..<20 where try await engine.store.indexed().isEmpty && indexing != nil {
                try await Task.sleep(for: .milliseconds(250))
            }
            // Faces are a help, not a requirement: without them the description still works.
            let known = await engine.people.names
            query = query.naming(known)
            let named = query.people.filter { said in known.contains { $0.caseInsensitiveCompare(said) == .orderedSame } }
            let found = try await search(query, named: named, engine: engine, turnedDown: turnedDown)
            var stranger: MomentAnswer.Stranger?
            if let name = query.people.first(where: { !named.contains($0) }),
               let faces = try? await engine.people.unnamed(limit: 8), !faces.isEmpty {
                stranger = .init(name: name, faces: faces)
            }
            let stillLooking = progress.map { $0.total - $0.done } ?? 0
            let rest = stillLooking > 0 ? " I still have \(stillLooking.formatted()) more to look through." : ""
            guard let best = found.matches.first else {
                return answer("I couldn't find one like that." + rest)
            }
            let what = best.record.isVideo ? "video" : "photo"
            let when = best.record.created.map { " from \($0.formatted(date: .long, time: .omitted))" } ?? ""
            var shown = answer((found.isConfident ? "Is it this \(what)\(when)?"
                                : "I'm not sure, but this \(what)\(when) is the closest.") + rest, found.matches)
            shown.stranger = stranger
            shown.isEarlyGuess = !found.isConfident && stillLooking > 0
            return shown
        } catch {
            return answer("I couldn't look through your photos just now.")
        }
    }

    private func search(_ query: MomentQuery, named: [String], engine: Engine,
                        turnedDown: Set<String>) async throws -> PhotoSearch.Result {
        if !named.isEmpty, let together = try? await engine.people.photos(with: named), !together.isEmpty {
            let found = try await engine.search.find(query, among: together, excluding: turnedDown)
            if !found.matches.isEmpty { return found }
        } else if query.showsOwner,
                  let owner = try? await engine.people.photosOfOwner(selfies: engine.store.selfies()) {
            // Which face is the owner's is a guess, so it only counts when it leads somewhere good.
            let found = try await engine.search.find(query, among: owner, excluding: turnedDown)
            if found.isConfident { return found }
        }
        var found = try await engine.search.find(query, excluding: turnedDown)
        // They named someone and nobody here is known to be that person.
        if !query.people.isEmpty { found.isConfident = false }
        return found
    }
}
