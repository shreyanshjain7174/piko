import Foundation
import AVFAudio
import PikoAudio
import PikoBrain
import PikoBridge
import PikoKit
import PikoMemory
import PikoTranscribe
import UIKit

/// The one place `PikoBridge` and `PikoAudio` meet. Sole construction site of a real
/// `DarwinChannel` and `SessionCoordinator`.
@MainActor
final class AppComposition {
    static let shared: Result<AppComposition, any Error> = Result {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PikoUITestStub") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return try isolatedForTests(historyPath: directory.appendingPathComponent("history.sqlite"),
                                        decider: UITestDecider(),
                                        suggestionsContainer: directory.appendingPathComponent("suggestions"))
        }
        #endif
        return try AppComposition()
    }

    #if DEBUG
    private actor UITestDecider: AssistantDeciding {
        func decide(_ request: String, context: DecisionContext, tools: [ToolDescriptor],
                    now: Date) async throws -> DecisionResult {
            .init(decision: .unknown("I do not know that yet."), source: .rules(reason: "UI fixture"))
        }
    }
    #endif

    let channel: any SessionChannel
    let session: SessionCoordinator
    public let captureCoordinator: CaptureCoordinator
    public let liveActivityController: LiveActivityController
    public let memory: any Memory
    let publishingMemory: PublishingMemory
    let turnRecorder: AssistantTurnRecorder
    var onPublishFailure: (@MainActor (String) -> Void)?
    let items: any ItemStore
    let organizer: any Organizer = ModelOrganizer()
    let reminders = ReminderWriter()
    let dumpLog = DumpLog()
    let planner: any Planner = ModelPlanner()
    let decider: any AssistantDeciding
    private let testHarness: ToolHarness?
    private(set) lazy var harness = testHarness ?? ToolHarness(
        tools: AssistantTools.all(memory: memory, items: items, reminders: reminders))
    private let captureLaunchRequestStore: CaptureLaunchRequestStore?
    private var isHandlingCaptureLaunch = false
    private let transcriber: any AudioTranscriber
    let brain: any Brain
    private var armRequestID = UUID()
    /// Ends a turn started off screen by `StartDictationIntent`; Home's pause watch is not running.
    private var backgroundTurnTask: Task<Void, Never>?

    var onCaptureLaunchError: (@MainActor (String) -> Void)?
    /// Set by Home so Talk to Piko from Control Center / Action Button runs the same voice turn.
    var onTalkRequested: (@MainActor () async -> Void)?
    var onStopRequested: (@MainActor () -> Void)?
    /// Set by the root view so the Island's "Open to confirm" (piko://confirm) lands on Home,
    /// where the pending read-back waits.
    var onConfirmRequested: (@MainActor () -> Void)?
    /// Set by Home so a queued Siri "Ask Piko" re-runs there to its confirm card or question.
    var onAskRequested: (@MainActor (String) async -> Void)?
    private(set) var lastCaptureLaunchError: String?

    #if DEBUG
    /// App-native tests use a unique SQLite file; never read or write the owner's real history.
    static func isolatedForTests(historyPath: URL, decider: any AssistantDeciding = ModelDecider(),
                                 suggestionsContainer: URL? = nil,
                                 writer: PublishingMemory.Writer? = nil,
                                 harness: ToolHarness? = nil,
                                 turnAppendBeforeCommit: (@Sendable () -> Void)? = nil) throws -> AppComposition {
        let container = suggestionsContainer ?? historyPath.appendingPathExtension("suggestions")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        return try AppComposition(historyPath: historyPath, decider: decider,
                                  suggestionsContainer: container, writer: writer, harness: harness,
                                  turnAppendBeforeCommit: turnAppendBeforeCommit)
    }
    #endif

    private init(historyPath: URL? = nil, decider: any AssistantDeciding = ModelDecider(),
                 suggestionsContainer: URL? = nil, writer: PublishingMemory.Writer? = nil,
                 harness: ToolHarness? = nil,
                 turnAppendBeforeCommit: (@Sendable () -> Void)? = nil) throws {
        self.decider = decider
        self.testHarness = harness
        guard let channel = DarwinChannel() else { throw PikoError.sharedContainerUnavailable }
        self.channel = channel
        session = SessionCoordinator(channel: channel, interruptions: AVAudioSessionInterruptionSource(), audioLevels: channel, isForeground: { UIApplication.shared.applicationState == .active })

        let transcriber: any AudioTranscriber
        #if DEBUG
        if let selection = UserDefaults.standard.string(forKey: "PikoBenchmarkEngine") {
            transcriber = try Self.makeBenchmarkTranscriber(selection)
        } else {
        #if targetEnvironment(simulator)
        transcriber = MockTranscriber()
        #else
        transcriber = SpeechTranscriberEngine()
        #endif
        }
        #else
        transcriber = SpeechTranscriberEngine()
        #endif
        self.transcriber = transcriber

        let brain: any Brain
        #if targetEnvironment(simulator)
        brain = MockBrain()
        #else
        brain = SystemBrain()
        #endif
        self.brain = brain

        let sqlite = try SQLiteMemory(path: historyPath ?? Self.historyURL())
        let publisher = try PublishingMemory(
            sqlite,
            suggestionsContainer: suggestionsContainer,
            writer: writer,
            appendBeforeCommit: turnAppendBeforeCommit
        )
        publishingMemory = publisher
        let memory: any Memory = publisher
        self.memory = memory
        turnRecorder = AssistantTurnRecorder(
            memory: publisher,
            appendTurn: { session, role, text, at, isCurrent, commitToken in
                guard let commitToken else {
                    throw CancellationError()
                }
                return try await publisher.appendTurn(
                    session: session,
                    role: role,
                    text: text,
                    at: at,
                    isCurrent: isCurrent,
                    commitToken: commitToken
                )
            }
        )
        self.items = sqlite
        self.captureLaunchRequestStore = CaptureLaunchRequestStore()

        self.captureCoordinator = CaptureCoordinator(
            session: session,
            channel: channel,
            transcriber: transcriber,
            brain: brain,
            memory: memory
        )
        self.liveActivityController = LiveActivityController()
        #if DEBUG
        if let fixture = UserDefaults.standard.string(forKey: "PikoBenchmarkCaptureFixture") {
            guard fixture == URL(fileURLWithPath: fixture).lastPathComponent,
                  fixture.hasSuffix(".wav"),
                  let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw PikoError.audioUnavailable
            }
            try captureCoordinator.setBenchmarkFixture(
                documents.appendingPathComponent("Benchmarks").appendingPathComponent(fixture))
        }
        #endif
        Task { [weak self] in
            await publisher.setFailureHandler { [weak self] message in
                Task { @MainActor in self?.onPublishFailure?(message) }
            }
            await publisher.republish()
        }
        Task { [weak self] in
            guard let channel = self?.channel else { return }
            for await signal in channel.signals {
                guard let self else { return }
                if signal == .stopRequested {
                    await self.stopFromLiveActivity()
                } else {
                    await self.captureCoordinator.handleSignal(signal)
                }
            }
        }

        Task { [weak self] in
            guard let session = self?.session else { return }
            for await phase in session.phase {
                guard let self else { return }
                await self.liveActivityController.update(phase: phase)
            }
        }

        Task { [weak self] in
            guard let channel = self?.channel else { return }
            for await signal in channel.signals {
                guard signal == .captureRequested, let self else { continue }
                await self.handlePendingCaptureRequest()
            }
        }

        Task { [weak self] in
            guard let channel = self?.channel else { return }
            for await signal in channel.signals {
                guard let self else { return }
                guard signal == .draftUpdated else { continue }
                if let draft = self.channel.readDraft() {
                    await self.liveActivityController.updateWords(from: draft.text)
                }
            }
        }

        captureCoordinator.onTidyingChange = { [weak self] isTidying in
            Task { @MainActor in
                await self?.liveActivityController.setTidying(isTidying)
            }
        }
    }

    static func historyURL() throws -> URL {
        var appSupportURL = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        var storageValues = URLResourceValues()
        storageValues.isExcludedFromBackup = true
        try appSupportURL.setResourceValues(storageValues)
        return appSupportURL.appendingPathComponent("history.sqlite")
    }

    /// Arms the session, then starts (or adopts) the Live Activity in the same foreground call path.
    func armSession() async throws {
        try Task.checkCancellation()
        #if DEBUG
        if UserDefaults.standard.string(forKey: "PikoBenchmarkFixtureManifest") != nil
            || UserDefaults.standard.string(forKey: "PikoBenchmarkFixture") != nil {
            throw PikoError.benchmarkInProgress
        }
        #endif
        guard UIApplication.shared.applicationState == .active else { throw PikoError.notForeground }
        let requestID = UUID()
        armRequestID = requestID
        let allowed = await AVAudioApplication.requestRecordPermission()
        try Task.checkCancellation()
        guard armRequestID == requestID else { throw CancellationError() }
        guard allowed else { throw PikoError.microphoneDenied }
        try await prepareSpeech()
        try Task.checkCancellation()
        guard armRequestID == requestID else { throw CancellationError() }
        guard UIApplication.shared.applicationState == .active else { throw PikoError.notForeground }
        try await session.arm()
    }

    /// The Live Activity is only shown while Piko is actively listening or working on a request,
    /// and only for captures started in the foreground (ActivityKit's own rule).
    func showLiveActivity() async {
        guard UIApplication.shared.applicationState == .active else { return }
        await liveActivityController.start(skin: channel.readState()?.skin ?? .cute)
    }

    var isOnScreen: Bool { UIApplication.shared.applicationState == .active }

    /// Talk to Piko while Piko is on screen: the same path Home and a foregrounded launch use.
    func talkOnScreen() async throws {
        try queueTalkOnScreen()
        await handlePendingCaptureRequest()
    }

    /// Leaves a request that `handlePendingCaptureRequest()` consumes once Piko is active.
    func queueTalkOnScreen() throws {
        guard let store = captureLaunchRequestStore else { throw PikoError.sharedContainerUnavailable }
        try store.write(CaptureLaunchRequest())
    }

    /// A Siri "Ask Piko" turn that needs the user: keep the request in the App Group so opening Piko
    /// (from "Open to confirm" or otherwise) re-runs it on Home. Valid for `CaptureLaunchRequest.askLifetime`.
    func queueAskForHome(_ text: String) {
        guard let store = captureLaunchRequestStore else {
            print("AppComposition: cannot queue the ask for Home (shared container unavailable)")
            return
        }
        do { try store.write(.ask(text)) } catch {
            print("AppComposition: cannot queue the ask for Home (\(type(of: error)))")
        }
    }

    /// Home calls this once it can take a queued ask that arrived before it appeared (cold launch).
    func handlePendingAsk() async {
        guard captureLaunchRequestStore?.pending()?.ask != nil else { return }
        await handlePendingCaptureRequest()
    }

    /// Talk to Piko from `StartDictationIntent` while Piko is off screen. AudioRecordingIntent plus
    /// LiveActivityIntent are the system's sanctioned background start (CONSTRAINTS C2, C5): the Live
    /// Activity comes first because the system stops a recording without one, then the microphone,
    /// then capture. Any refusal undoes what started so the intent can continue in the foreground.
    func talkInBackground() async -> TalkLaunch.Attempt {
        if session.currentPhase == .capturing || captureCoordinator.isTidying { return .busy }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "PikoBenchmarkFixtureManifest") != nil
            || UserDefaults.standard.string(forKey: "PikoBenchmarkFixture") != nil {
            return .refused
        }
        #endif
        // A permission prompt needs the screen.
        guard AVAudioApplication.shared.recordPermission == .granted else { return .refused }
        let requestID = UUID()
        armRequestID = requestID
        let wasIdle = session.currentPhase == .idle
        var showedActivity = false
        do {
            try await transcriber.prepare(locale: Locale(identifier: "en-IN"), allowDownload: false)
            guard armRequestID == requestID else { return .stopped }
            showedActivity = await liveActivityController.start(skin: channel.readState()?.skin ?? .cute)
            guard showedActivity else { throw PikoError.audioUnavailable }
            guard armRequestID == requestID else { throw CancellationError() }
            if session.currentPhase == .idle { try await session.arm(fromSystemIntent: true) }
            guard armRequestID == requestID else { throw CancellationError() }
            guard session.currentPhase == .armed else { throw PikoError.notArmed }
            let baseline = channel.readDraft()
            try await captureCoordinator.startCapture()
            guard session.currentPhase == .capturing else { throw PikoError.audioUnavailable }
            watchBackgroundTurn(after: baseline, releaseMicrophone: wasIdle)
            return .listening
        } catch {
            let stopped = error is CancellationError || armRequestID != requestID
            print("AppComposition: background Talk to Piko \(stopped ? "stopped" : "refused") (\(type(of: error)))")
            if session.currentPhase == .capturing { await captureCoordinator.cancelCapture() }
            if wasIdle, session.currentPhase != .idle { await session.disarm() }
            if showedActivity { await liveActivityController.end() }
            return stopped ? .stopped : .refused
        }
    }

    /// Nobody is watching the screen, so end the turn on a pause the way Home does. If this turn
    /// armed the session, release the microphone so the Live Activity ends and other audio returns
    /// to normal; a session the keyboard armed stays as it was.
    private func watchBackgroundTurn(after baseline: CaptureDraft?, releaseMicrophone: Bool) {
        backgroundTurnTask?.cancel()
        backgroundTurnTask = Task { [weak self] in
            let started = Date()
            let resultBefore = self?.channel.readResult()?.id
            var heardText = ""
            var lastChange = started
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled, self.session.currentPhase == .capturing else { return }
                if let draft = self.channel.readDraft(), draft != baseline, draft.text != heardText {
                    heardText = draft.text
                    lastChange = Date()
                }
                let now = Date()
                let heard = !heardText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                guard EndOfTurn.shouldStop(heard: heard, quietFor: now.timeIntervalSince(lastChange),
                                           waited: now.timeIntervalSince(started)) else { continue }
                await self.captureCoordinator.stopCapture()
                // If Piko came on screen meanwhile, Home owns the session (follow-ups, idle release).
                if releaseMicrophone, !self.isOnScreen, self.session.currentPhase == .armed {
                    await self.session.disarm()
                } else if !self.isOnScreen, let result = self.channel.readResult(), result.id != resultBefore {
                    // The Island stayed up (another surface armed Piko): the request waits for Piko
                    // to open, so say so. Home picks it up and shows its read-back.
                    self.liveActivityController.showAssistantTurn(LiveActivityContent.confirmStatus)
                }
                return
            }
        }
    }

    /// Stop from the Live Activity: end any capture, release the microphone and remove the
    /// activity immediately. Called directly by `StopSessionIntent` in the app process.
    func stopFromLiveActivity() async {
        armRequestID = UUID()
        backgroundTurnTask?.cancel()
        backgroundTurnTask = nil
        onStopRequested?()
        if session.currentPhase == .capturing || captureCoordinator.isTidying {
            await captureCoordinator.stopCapture(endSession: true)
        }
        await session.disarm()
        await liveActivityController.end()
    }

    func prepareSpeech(allowDownload: Bool = false) async throws {
        guard UIApplication.shared.applicationState == .active else { throw PikoError.notForeground }
        try await transcriber.prepare(locale: Locale(identifier: "en-IN"), allowDownload: allowDownload)
    }

    #if DEBUG
    private static func makeBenchmarkTranscriber(_ selection: String) throws -> any AudioTranscriber {
        switch selection {
        case "apple":
            return SpeechTranscriberEngine()
        case "whisper":
            let cached = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Benchmarks/Whisper", isDirectory: true)
            guard let folder = Bundle.main.url(forResource: "Whisper", withExtension: nil) ?? cached,
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) else {
                throw PikoError.speechAssetsMissing
            }
            return WhisperTranscriberEngine(modelFolder: folder)
        default:
            throw PikoError.speechUnavailable("benchmark engine \(selection)")
        }
    }

    func prepareBenchmarkSpeech() async throws -> String {
        guard !(transcriber is MockTranscriber) else {
            throw PikoError.speechUnavailable("Simulator mock (not a speech model)")
        }
        try await prepareSpeech()
        return String(describing: type(of: transcriber))
    }

    func runBenchmarkFixture(_ name: String) async throws -> String {
        guard UIApplication.shared.applicationState == .active else { throw PikoError.notForeground }
        let previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdleTimer }
        guard name == URL(fileURLWithPath: name).lastPathComponent, name.hasSuffix(".wav"),
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let selection = UserDefaults.standard.string(forKey: "PikoBenchmarkEngine") else {
            throw PikoError.audioUnavailable
        }
        var folder = documents.appendingPathComponent("Benchmarks", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let adapter = try Self.makeBenchmarkTranscriber(selection)
        let result = try await SpeechFixtureBenchmark.run(
            transcriber: adapter, fixture: folder.appendingPathComponent(name),
            locale: Locale(identifier: "en-IN"))
        let outputName = String(name.dropLast(4)) + "." + selection + ".json"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: folder.appendingPathComponent(outputName), options: .atomic)
        return outputName
    }

    private struct FixtureManifest: Decodable {
        let locale: String
        let files: [String]
    }

    func runBenchmarkManifest(_ name: String) async throws -> String {
        guard UIApplication.shared.applicationState == .active else { throw PikoError.notForeground }
        let previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdleTimer }
        guard name == URL(fileURLWithPath: name).lastPathComponent, name.hasSuffix(".json"),
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let selection = UserDefaults.standard.string(forKey: "PikoBenchmarkEngine") else {
            throw PikoError.audioUnavailable
        }
        var folder = documents.appendingPathComponent("Benchmarks", isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let manifest = try JSONDecoder().decode(
            FixtureManifest.self, from: Data(contentsOf: folder.appendingPathComponent(name)))
        guard !manifest.files.isEmpty, Set(manifest.files).count == manifest.files.count else {
            throw PikoError.audioUnavailable
        }
        let adapter = try Self.makeBenchmarkTranscriber(selection)
        let outputName = String(name.dropLast(5)) + "." + selection + ".results.json"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var reports: [SpeechFixtureReport] = []
        for (index, file) in manifest.files.enumerated() {
            try Task.checkCancellation()
            guard file == URL(fileURLWithPath: file).lastPathComponent, file.hasSuffix(".wav") else {
                throw PikoError.audioUnavailable
            }
            reports.append(try await SpeechFixtureBenchmark.run(
                transcriber: adapter, fixture: folder.appendingPathComponent(file),
                locale: Locale(identifier: manifest.locale), sessionEpoch: index + 1))
            try encoder.encode(reports).write(to: folder.appendingPathComponent(outputName), options: .atomic)
            FileHandle.standardOutput.write(Data(
                "PIKO_FIXTURE_PROGRESS: \(index + 1)/\(manifest.files.count)\n".utf8))
        }
        return outputName
    }
    #endif

    /// Consume an intent request only after foreground activation. Keeping the request on disk
    /// until then covers both a running app and a cold process launch without a timing race.
    func handlePendingCaptureRequest() async {
        guard UIApplication.shared.applicationState == .active,
              !isHandlingCaptureLaunch,
              let store = captureLaunchRequestStore,
              let request = store.pending() else {
            return
        }

        // A queued Siri ask re-runs on Home as a typed request: no microphone, nothing approved.
        if let ask = request.ask {
            guard let onAskRequested else { return }   // Home not up yet; it calls handlePendingAsk().
            store.clear(id: request.id)
            await onAskRequested(ask)
            return
        }

        isHandlingCaptureLaunch = true
        defer { isHandlingCaptureLaunch = false }
        lastCaptureLaunchError = nil

        if session.currentPhase == .capturing || captureCoordinator.isTidying {
            store.clear(id: request.id)
            return
        }

        do {
            if session.currentPhase == .idle {
                try await armSession()
            }
            guard session.currentPhase == .armed else {
                store.clear(id: request.id)
                return
            }
            store.clear(id: request.id)
            if let onTalkRequested {
                await onTalkRequested()
            } else {
                await showLiveActivity()
                try await captureCoordinator.startCapture()
            }
        } catch is CancellationError {
            store.clear(id: request.id)
        } catch {
            store.clear(id: request.id)
            let message = PikoError.userMessage(for: error)
            lastCaptureLaunchError = message
            onCaptureLaunchError?(message)
        }
    }
}
