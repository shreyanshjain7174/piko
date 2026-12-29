import Foundation
import AVFAudio
import PikoAudio
import PikoBrain
import PikoBridge
import PikoKit
import PikoMemory
import PikoPhotos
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
    let pictureAnswer: PictureAnswer
    /// Speaks the reply to a turn that ran off screen. Home has its own.
    private let speaker = Speaker()
    let publishingMemory: PublishingMemory
    let turnRecorder: AssistantTurnRecorder
    var onPublishFailure: (@MainActor (String) -> Void)?
    let items: any ItemStore
    let organizer: any Organizer = ModelOrganizer()
    let reminders = ReminderWriter()
    let dumpLog = DumpLog()
    let photos = PhotoRecall()
    let alwaysListening: AlwaysListening
    let planner: any Planner = ModelPlanner()
    private let thinking: EarlyThinking
    var decider: any AssistantDeciding { thinking }
    var noteAnswer: any NoteAnswering { thinking }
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
    /// A background turn is deciding its transcript; another Talk waits until it is done.
    private var isDecidingBackgroundTurn = false
    /// A background turn armed the microphone and still holds it (the Island shows its outcome).
    /// A Talk that arrives meanwhile takes over releasing it.
    private var backgroundTurnOwnsMicrophone = false
    /// Turns already decided off screen. Home leaves those, and stale results, alone.
    private(set) var resultPickup = ResultPickup()

    var onCaptureLaunchError: (@MainActor (String) -> Void)?
    /// Set by Home so Talk to Piko from Control Center / Action Button runs the same voice turn.
    var onTalkRequested: (@MainActor () async -> Void)?
    var onStopRequested: (@MainActor () -> Void)?
    /// Set by the root view so the Island's "Open to confirm" (piko://confirm) lands on Home,
    /// where the pending read-back waits.
    var onConfirmRequested: (@MainActor () -> Void)?
    /// A picture another app handed over. Home takes it when it is ready.
    private(set) var openedPicture: CGImage?
    var onPictureOpened: (@MainActor () -> Void)?
    /// Set by Home so a queued "Ask Piko" re-runs there to its confirm card or question. Home calls
    /// `accepted` once it takes the request; only then does the ask leave the store.
    var onAskRequested: (@MainActor (String, _ accepted: @escaping @MainActor () -> Void) async -> Void)?
    private(set) var lastCaptureLaunchError: String?

    #if DEBUG
    /// App-native tests use a unique SQLite file; never read or write the owner's real history.
    static func isolatedForTests(historyPath: URL, decider: any AssistantDeciding = ModelDecider(),
                                 suggestionsContainer: URL? = nil,
                                 writer: PublishingMemory.Writer? = nil,
                                 harness: ToolHarness? = nil,
                                 pickNote: @escaping NoteAnswer.Pick = { _, _ in nil },
                                 pictureAnswer: PictureAnswer = PictureAnswer(),
                                 turnAppendBeforeCommit: (@Sendable () -> Void)? = nil) throws -> AppComposition {
        let container = suggestionsContainer ?? historyPath.appendingPathExtension("suggestions")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        return try AppComposition(historyPath: historyPath, decider: decider,
                                  suggestionsContainer: container, writer: writer, harness: harness,
                                  pickNote: pickNote, pictureAnswer: pictureAnswer, turnAppendBeforeCommit: turnAppendBeforeCommit)
    }
    #endif

    private init(historyPath: URL? = nil, decider: any AssistantDeciding = ModelDecider(),
                 suggestionsContainer: URL? = nil, writer: PublishingMemory.Writer? = nil,
                 harness: ToolHarness? = nil,
                 pickNote: @escaping NoteAnswer.Pick = NoteAnswer.pickOnDevice,
                 pictureAnswer: PictureAnswer = PictureAnswer(),
                 turnAppendBeforeCommit: (@Sendable () -> Void)? = nil) throws {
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

        // Missing only in a build made without the model: notes are then found by their words.
        let meaning = Bundle.main.url(forResource: "meaning", withExtension: nil)
            .flatMap { try? CoreMLMeaningEncoder(directory: $0) }
        let sqlite = try SQLiteMemory(path: historyPath ?? Self.historyURL(), encoder: meaning)
        let publisher = try PublishingMemory(
            sqlite,
            suggestionsContainer: suggestionsContainer,
            writer: writer,
            appendBeforeCommit: turnAppendBeforeCommit
        )
        publishingMemory = publisher
        let memory: any Memory = publisher
        self.memory = memory
        thinking = EarlyThinking(decider: decider, notes: NoteAnswer(memory: memory, pick: pickNote))
        self.pictureAnswer = pictureAnswer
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
        self.alwaysListening = AlwaysListening(
            session: session, listener: SpeechWakeListener(locale: Locale(identifier: "en-IN")))
        alwaysListening.onCall = { [weak self] in await self?.answerCall() }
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
        // Notes from before this version, or from a run that was cut short.
        Task(priority: .background) { await sqlite.readNewNotes() }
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
                // A cancelled turn lets go of the microphone. Piko goes back to waiting for its name.
                if phase == .idle, AlwaysListening.isOn {
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        try? await self.resumeAlwaysListening()
                    }
                }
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

    /// Prewarms the on-device decision model while Piko is in the foreground (`.active` or `.inactive`,
    /// covering cold-launch hooks before UIKit flips to `.active`). Never prewarms from `.background`;
    /// `DecisionModelWarmer` throttles repeated prewarms with the same instructions to once per 20 s.
    func prewarmDecisionModel(personality: PikoPersonality) {
        let appState = UIApplication.shared.applicationState
        guard appState == .active || appState == .inactive else {
            #if DEBUG
            Self.emitPrewarmLog("PIKO_PREWARM skipped reason=background")
            #endif
            return
        }
        guard decider.usesOnDeviceModel else {
            #if DEBUG
            Self.emitPrewarmLog("PIKO_PREWARM skipped reason=non_model_decider")
            #endif
            return
        }
        let tools = harness.actionDescriptors
        #if DEBUG
        let stateLabel = appState == .active ? "active" : "inactive"
        Task {
            let outcome = await DecisionModelWarmer.shared.prewarmWithOutcome(
                personality: personality,
                tools: tools
            )
            switch outcome {
            case .fired:
                Self.emitPrewarmLog("PIKO_PREWARM fired reason=foreground_\(stateLabel)")
            case .skippedUnavailable:
                Self.emitPrewarmLog("PIKO_PREWARM skipped reason=model_unavailable")
            case .skippedThrottled:
                Self.emitPrewarmLog("PIKO_PREWARM skipped reason=throttled")
            }
        }
        #else
        DecisionModelWarmer.prewarm(personality: personality, tools: tools)
        #endif
    }

    #if DEBUG
    private nonisolated static func emitPrewarmLog(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
    #endif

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
        backgroundTurnOwnsMicrophone = false   // Piko is on screen: Home owns the session now.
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

    /// "Hey Piko" was heard: the same turn as tapping Talk, with the words that followed the name.
    private func answerCall() async {
        captureCoordinator.isCalledByName = true
        if isOnScreen {
            do { try await talkOnScreen() } catch {
                print("AppComposition: could not answer Hey Piko (\(type(of: error)))")
            }
        } else {
            _ = await talkInBackground()
        }
        captureCoordinator.isCalledByName = false
    }

    /// Says a reply. Returns true when someone talked over it: Piko is quiet by then, and the next capture
    /// starts with their words.
    func say(_ reply: String, with speaker: Speaker, personality: PikoPersonality) async -> Bool {
        let talkedOver = await alwaysListening.say(reply, with: speaker, personality: personality)
        captureCoordinator.isTalkedOver = talkedOver
        return talkedOver
    }

    /// Switches "always listen" on or off. On needs the microphone, so it can throw.
    func setAlwaysListening(_ on: Bool) async throws {
        alwaysListening.set(on)
        if on {
            do { try await resumeAlwaysListening() } catch PikoError.notForeground {
                return   // Piko left the screen first. It starts when Piko opens again.
            } catch is CancellationError {
                return   // A newer start took over.
            } catch {
                alwaysListening.set(false)
                throw error
            }
        } else if session.currentPhase == .armed {
            await session.disarm()
        }
    }

    /// iOS only lets the microphone start while Piko is on screen, so this runs each time it opens.
    func resumeAlwaysListening() async throws {
        guard AlwaysListening.isOn, isOnScreen, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        if session.currentPhase == .idle { try await armSession() }
        guard AlwaysListening.isOn else {   // Switched off again while the microphone was starting.
            if session.currentPhase == .armed { await session.disarm() }
            return
        }
        await showLiveActivity()
    }

    /// Ends the Island when a turn is over, unless Piko stays there waiting for "Hey Piko".
    func endTurnActivity() async {
        guard !AlwaysListening.isOn || session.currentPhase != .armed else { return }
        await liveActivityController.end()
    }

    /// The Live Activity is only shown while Piko is actively listening or working on a request,
    /// and only for captures started in the foreground (ActivityKit's own rule).
    func showLiveActivity() async {
        guard UIApplication.shared.applicationState == .active else { return }
        let saved = channel.readState()
        await liveActivityController.start(skin: saved?.skin ?? .cute, tint: saved?.tint ?? .white)
    }

    var isOnScreen: Bool { UIApplication.shared.applicationState == .active }

    /// Talk to Piko while Piko is on screen: the same path Home and a foregrounded launch use.
    func talkOnScreen() async throws {
        try queueTalkOnScreen()
        await handlePendingCaptureRequest()
    }

    /// Leaves a request that `handlePendingCaptureRequest()` consumes once Piko is active.
    /// The store has one slot, so Talk (the user's newest request) replaces a queued ask. That is
    /// deliberate: the ask's "Open to confirm" goes with it, so the Island never points at nothing.
    func queueTalkOnScreen() throws {
        guard let store = captureLaunchRequestStore else { throw PikoError.sharedContainerUnavailable }
        if store.pending()?.ask != nil {
            print("AppComposition: Talk to Piko replaces a queued ask")
            liveActivityController.clearNeedsConfirm()
        }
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

    /// The Island status of a turn decided off Home (Siri "Ask Piko" or a background Talk). A needs-you
    /// status means the request was queued for Home, so it clears when that queued ask expires.
    func showOffScreenTurn(_ status: AssistantIslandStatus) {
        liveActivityController.showAssistantTurn(status, queuedForHome: LiveActivityContent.queuesForHome(status))
    }

    /// Decides a finished background turn the way Siri's "Ask Piko" does: local and granted tools run,
    /// other external ones are never approved, and a turn that needs the user or the screen is queued for Home. The result is
    /// marked handled first, so Home never runs it again. Returns the reply, nil if it threw.
    @discardableResult
    func decideOffScreen(_ result: CaptureResult) async -> String? {
        resultPickup.markHandled(result.id)
        isDecidingBackgroundTurn = true
        defer { isDecidingBackgroundTurn = false }
        do {
            return try await PikoIntentRunner.ask(
                result.shipped, memory: memory, notes: noteAnswer, asking: result.id,
                decider: decider, harness: harness,
                grants: ToolGrantsStore().load(),
                calendar: EventKitCalendar(),
                look: { await self.answerFromScreenshot($0, $1) },
                island: { self.showOffScreenTurn($0) },
                queueForHome: { text in
                    // Stop during the decision drops the turn; do not leave it waiting for Home.
                    guard !Task.isCancelled else { return }
                    self.queueAskForHome(text)
                })
        } catch {
            print("AppComposition: background turn could not be decided (\(type(of: error)))")
            return nil
        }
    }

    /// Starts on the reply to a request that may not be finished yet, unless it will not need the model.
    func thinkEarly(_ text: String, context: DecisionContext) async {
        guard !SpokenRequest.needsTidying(text), LookRequest.parse(text) == nil, MomentQuery.parse(text) == nil,
              PersonalIntent.parse(text) == nil, !ContextAnswer.recognizes(text),
              await brain.route(text) != .recall, !Task.isCancelled else { return }
        await thinking.start(text, context: context, tools: harness.actionDescriptors, now: .now)
    }

    func thinkEarlyOffScreen(_ text: String) async {
        await thinkEarly(text, context: await PikoIntentRunner.boundedContext(for: text, memory: memory))
    }

    func openPicture(at url: URL) {
        guard let image = PictureInView.opened(url) else { return }
        openedPicture = image
        onPictureOpened?()
    }

    func takeOpenedPicture() -> CGImage? {
        defer { openedPicture = nil }
        return openedPicture
    }

    /// "Hey Piko, what does this say?" from any app: answers from the screenshot just taken.
    func answerFromScreenshot(_ question: String, _ request: LookRequest) async -> String {
        guard PhotoRecall.hasAccess else { return "Open Piko and ask me again, so I can see your screenshots." }
        guard let image = await PictureInView.newestScreenshot(anyAge: request.namesScreen) else {
            return "Take a screenshot, then ask me again."
        }
        return await pictureAnswer.reply(to: question, about: image).text
    }

    /// Home calls this once it can take a queued ask: when it appears (cold launch) and when it is
    /// free again after refusing one while busy.
    func handlePendingAsk() async {
        guard captureLaunchRequestStore?.pending()?.ask != nil else { return }
        await handlePendingCaptureRequest()
    }

    /// Talk to Piko from `StartDictationIntent` while Piko is off screen. AudioRecordingIntent plus
    /// LiveActivityIntent are the system's sanctioned background start (CONSTRAINTS C2, C5): the Live
    /// Activity comes first because the system stops a recording without one, then the microphone,
    /// then capture. Any refusal undoes what started so the intent can continue in the foreground.
    func talkInBackground() async -> TalkLaunch.Attempt {
        if session.currentPhase == .capturing || captureCoordinator.isTidying || isDecidingBackgroundTurn {
            return .busy
        }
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
        // A previous background turn still holding the microphone hands its release to this one.
        let wasIdle = session.currentPhase == .idle || backgroundTurnOwnsMicrophone
        backgroundTurnTask?.cancel()
        backgroundTurnTask = nil
        var showedActivity = false
        var createdActivity = false
        do {
            try await transcriber.prepare(locale: Locale(identifier: "en-IN"), allowDownload: false)
            guard armRequestID == requestID else { return .stopped }
            let hadActivity = liveActivityController.hasRunningActivity
            let saved = channel.readState()
            showedActivity = await liveActivityController.start(
                skin: saved?.skin ?? .cute, tint: saved?.tint ?? .white)
            createdActivity = showedActivity && !hadActivity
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
            if wasIdle { backgroundTurnOwnsMicrophone = false }
            // Only end an Activity this turn owns: one a keyboard-armed session already had stays,
            // like its microphone.
            if showedActivity, wasIdle || createdActivity { await liveActivityController.end() }
            return stopped ? .stopped : .refused
        }
    }

    /// Nobody is watching the screen, so end the turn on a pause the way Home does, then finish it
    /// with `finishBackgroundTurn`. Whether the keyboard or this turn armed the session, the turn
    /// is decided the same way; only who releases the microphone differs.
    private func watchBackgroundTurn(after baseline: CaptureDraft?, releaseMicrophone: Bool, talkedOver: Bool = false) {
        backgroundTurnTask?.cancel()
        backgroundTurnOwnsMicrophone = releaseMicrophone
        backgroundTurnTask = Task { [weak self] in
            let started = Date()
            let resultBefore = self?.channel.readResult()?.id
            var heardText = ""
            var lastChange = started
            var early = EarlyStart()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled, self.session.currentPhase == .capturing else { return }
                if let draft = self.channel.readDraft(), draft != baseline, draft.text != heardText {
                    heardText = draft.text
                    lastChange = Date()
                }
                switch early.next(heardText, micQuietFor: self.session.quietFor,
                                  wordsQuietFor: Date().timeIntervalSince(lastChange)) {
                case .think: Task { [heardText] in await self.thinkEarlyOffScreen(heardText) }
                case .sayingMore: self.captureCoordinator.onCaptureStarted?()
                case nil: break
                }
                let now = Date()
                let heard = !heardText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                guard EndOfTurn.isFinished(heardText, micQuietFor: self.session.quietFor)
                    || EndOfTurn.shouldStop(heard: heard, quietFor: now.timeIntervalSince(lastChange),
                                            waited: now.timeIntervalSince(started)) else { continue }
                await self.captureCoordinator.stopCapture()
                await self.finishBackgroundTurn(after: resultBefore, releaseMicrophone: releaseMicrophone,
                                                talkedOver: talkedOver)
                return
            }
        }
    }

    /// The transcript is final. Decide it before anything is released (the armed microphone keeps
    /// Piko running), show the outcome on the Island, keep the Island up for the same
    /// `assistantClearDelay` a done or failed status shows, then release the microphone if this
    /// turn armed it. A keyboard-armed session keeps its Island; the status clears on its own.
    private func finishBackgroundTurn(after resultBefore: UUID?, releaseMicrophone: Bool, talkedOver: Bool) async {
        // If Piko came on screen meanwhile, Home owns the session and decides the result itself.
        guard !isOnScreen else {
            backgroundTurnOwnsMicrophone = false
            return
        }
        // "Stop" said over Piko only means stop talking.
        if let result = channel.readResult(), result.id != resultBefore,
           !(talkedOver && FollowUpPolicy.isClosing(result.shipped)) {
            let reply = await decideOffScreen(result)
            guard !Task.isCancelled else { return }
            if isOnScreen {
                // Piko opened during the decision: a turn that needs the user lands on its card now.
                backgroundTurnOwnsMicrophone = false
                await handlePendingAsk()
                return
            }
            // They asked out loud, so answer out loud. The microphone session keeps Piko running meanwhile.
            if let reply, let preferences = try? PikoCompanionStore().preferences, !preferences.quietMode {
                let talkedOver = await withTaskCancellationHandler {
                    await say(reply, with: speaker, personality: preferences.personality)
                } onCancel: {
                    Task { @MainActor in self.speaker.stop() }
                }
                guard !Task.isCancelled else { return }
                if talkedOver, !isOnScreen {
                    let baseline = channel.readDraft()
                    try? await captureCoordinator.startCapture()
                    if session.currentPhase == .capturing {
                        watchBackgroundTurn(after: baseline, releaseMicrophone: releaseMicrophone, talkedOver: true)
                        return
                    }
                }
            }
            if releaseMicrophone {
                try? await Task.sleep(for: LiveActivityContent.assistantClearDelay)
                guard !Task.isCancelled else { return }
            }
        }
        if releaseMicrophone, !isOnScreen, session.currentPhase == .armed {
            await session.disarm()
        }
        backgroundTurnOwnsMicrophone = false
    }

    /// Stop from the Live Activity: end any capture, release the microphone and remove the
    /// activity immediately. Called directly by `StopSessionIntent` in the app process.
    func stopFromLiveActivity() async {
        alwaysListening.set(false)   // Stop means stop: the microphone does not come back by itself.
        armRequestID = UUID()
        backgroundTurnTask?.cancel()
        backgroundTurnTask = nil
        backgroundTurnOwnsMicrophone = false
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

        // A queued ask re-runs on Home as a typed request: no microphone, nothing approved. It leaves
        // the store only once Home accepted it. Home not up yet: it calls handlePendingAsk() when it
        // appears. Home busy: the ask stays, and Home calls handlePendingAsk() once it is free.
        if let ask = request.ask {
            guard let onAskRequested else { return }
            await onAskRequested(ask) { store.clear(id: request.id) }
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
