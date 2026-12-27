import Foundation
import PikoBrain
import PikoKit
@testable import Piko

func temporaryDatabase() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
}

/// Removes the database and the keyboard suggestions `isolatedForTests` keeps next to it.
func removeDatabase(_ path: URL) {
    for suffix in ["", "-wal", "-shm", ".suggestions"] {
        try? FileManager.default.removeItem(atPath: path.path + suffix)
    }
}

#if DEBUG
/// The app and its Home on their own database. Pair it with `defer { removeDatabase(path) }`.
@MainActor
func makeTestApp(_ decider: any AssistantDeciding = ScriptedDecider(), path: URL = temporaryDatabase(),
                 writer: PublishingMemory.Writer? = nil, harness: ToolHarness? = nil,
                 toolGrants: ToolGrants = ToolGrantsStore().load(),
                 pickNote: @escaping NoteAnswer.Pick = { _, _ in nil },
                 pictureAnswer: PictureAnswer = PictureAnswer(),
                 turnAppendBeforeCommit: (@Sendable () -> Void)? = nil) throws -> (URL, AppComposition, HomeViewModel) {
    let app = try AppComposition.isolatedForTests(
        historyPath: path, decider: decider, writer: writer, harness: harness, pickNote: pickNote,
        pictureAnswer: pictureAnswer, turnAppendBeforeCommit: turnAppendBeforeCommit)
    return (path, app, HomeViewModel(app: app, toolGrants: toolGrants))
}
#endif
