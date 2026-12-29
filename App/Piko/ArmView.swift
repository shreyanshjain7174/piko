import AVFAudio
import Combine
import SwiftUI
import UIKit
import PikoKit
import PikoPhotos
import PikoBrain
import PikoUI

/// Owned by one explicit voice turn, not by the changing ID of each capture/response.
/// Only actual replies and outcomes are retained, and never more than two exchanges.
struct VoiceSession {
    private(set) var owner: UUID?
    private(set) var recent: [AssistantExchange] = []

    @discardableResult
    mutating func begin() -> UUID {
        end()
        let id = UUID()
        owner = id
        return id
    }

    mutating func append(user: String, reply: String, owner id: UUID) {
        guard owner == id, !reply.isEmpty else { return }
        func bounded(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.prefix(240)))
        }
        recent.append(.init(user: bounded(user), reply: bounded(reply)))
        if recent.count > 2 { recent.removeFirst(recent.count - 2) }
    }

    mutating func appendOutcome(user: String, outcomes: [ToolOutcome], owner id: UUID) {
        let summary = outcomes.map { outcome -> String in
            switch outcome.status {
            case .done(let text): return text
            case .skipped(let reason), .failed(let reason): return "\(outcome.call.text): \(reason)"
            }
        }.joined(separator: "; ")
        append(user: user, reply: summary, owner: id)
    }

    mutating func end() {
        owner = nil
        recent.removeAll()
    }

    /// A confirmed fact mutation invalidates prior personal evidence without ending the voice turn.
    mutating func clearEvidence() {
        recent.removeAll()
    }
}

/// App-only presentation state. All capture and persistence still use the existing coordinators.
@MainActor
final class HomeViewModel: ObservableObject {
    @Published private(set) var phase: SessionPhase = .idle
    @Published private(set) var isBusy = false
    @Published var text = ""
    @Published var error: String?
    @Published private(set) var needsSpeechDownload = false
    @Published private(set) var notice: String?
    @Published private(set) var needsMicrophoneSettings = false
    @Published private(set) var skin: Skin = .cute
    /// The colour of Piko's face, shared with the widget through the app group like `skin`.
    @Published private(set) var tint: PikoTint = .white
    @Published private(set) var microphonePermission = "Not requested"
    @Published private(set) var assistant: AssistantState? {
        didSet { if assistant != oldValue { showIsland(Self.islandStatus(for: assistant)) } }
    }
    @Published private(set) var weeklyDumps = 0
    @Published private(set) var companionPreferences = PikoCompanionPreferences()
    @Published private(set) var companionPreferenceError: String?
    /// Tools the user lets Piko run without asking (Settings › Let Piko do without asking).
    @Published private(set) var toolGrants: ToolGrants
    @Published private(set) var greeting: String?
    @Published private(set) var isCompanionActive = false
    @Published private(set) var isSpeaking = false
    @Published private(set) var isExecutingTools = false
    @Published private(set) var isCelebrating = false
    @Published private(set) var spokenRepliesEnabled = true
    /// Which engine decided, for tests and debugging. Never shown: how Piko works stays out of the way.
    @Published private(set) var engineCaption: String?
    private var companionStore: PikoCompanionStore?
    private var hasOfferedGreeting = false
    private var usesVoiceFollowUp = true
    private var responseID = UUID()
    private let responseTransition = ResponseTransition()
    private var responseTask: Task<Void, Never>?
    private var proposalTask: Task<Void, Never>?
    private var proposalTaskID: UUID?
    private var captureStartupTask: Task<Void, Never>?
    private var captureStartupID = UUID()
    private var celebrationTask: Task<Void, Never>?
    private var proposalCard: ProposalCard?
    private var conversation = Conversation()
    private var followUpPolicy = FollowUpPolicy()
    var voiceSession = VoiceSession()
    #if DEBUG
    /// Isolated app tests exercise follow-up decisions without activating the microphone.
    var suppressAutomaticCaptureForTests = false
    var celebrationDuration: Duration? = .milliseconds(1600)
    var pauseTypedRequestBeforeRouteForTests: (@MainActor () async -> Void)?
    var pauseBeforeRecordingForTests: (@MainActor () async -> Void)?
    #endif
    private struct Clarification {
        let original: String
        let question: String
        let session: UUID?
    }
    private struct PersonalFactReceipt {
        let key: String
        let revision: Int64?
        let sourceTurn: Int64?
    }
    private final class ResponseTransition: @unchecked Sendable {
        private let permit = MemoryTurnCommitPermit()

        func rotate() {
            permit.invalidate()
        }

        func commitToken() -> MemoryTurnCommitToken {
            permit.token()
        }
    }
    private var clarification: Clarification?
    /// The photo search on screen, which the next words may add to.
    private var shownMoments: MomentAnswer?
    /// Set by "Tell me more": the next words are about that photo, whatever they are.
    private var isRefiningMoments = false
    /// The picture being talked about. The next question may be about it too.
    private var lookedAt: LookedAtPicture?
    private var actionRequest: String?
    /// What `holdForHome` queues: the original request of a clarified turn. Set with `actionRequest`.
    private var actionHomeRequest: String?
    private var actionSession: UUID?
    private var actionCaptureID: UUID?
    private let speaker = Speaker()
    private let calendar = EventKitCalendar()
    private var pauseWatch: Task<Void, Never>?
    private var lastDraftChange = Date()
    private var isFollowUp = false
    #if DEBUG
    func simulateFollowUpForTests() { isFollowUp = true }
    #endif
    /// Set when listening is cancelled by a tap, so the clipped words are not treated as speech.
    private var discardNextResult = false
    let activity = VoiceActivityModel()
    private var lastResultID: UUID?
    let app: AppComposition

    private func setResponseID(_ id: UUID) {
        responseTransition.rotate()
        responseID = id
    }

    /// Mirrors the turn to an already-running Live Activity; never starts one.
    private func showIsland(_ status: AssistantIslandStatus?) {
        app.liveActivityController.showAssistantTurn(status)
    }

    /// What the Island says for what Home shows. Labels stay generic (see LiveActivityContent).
    private static func islandStatus(for state: AssistantState?) -> AssistantIslandStatus? {
        switch state {
        case nil: nil
        case .thinking: LiveActivityContent.thinkingStatus
        case .answer, .personalAnswer, .moments, .picture: LiveActivityContent.answerStatus
        case .clarifying, .contextProposals: LiveActivityContent.confirmStatus
        case .proposed(let plan, _, let canConfirm):
            canConfirm ? LiveActivityContent.confirmStatus(for: plan) : LiveActivityContent.confirmStatus
        case .done(let outcomes): LiveActivityContent.islandStatus(for: outcomes)
        }
    }

    private func resetResponseID() {
        setResponseID(UUID())
    }

    /// `toolGrants` defaults to the saved Settings; tests pass their own so they never read or
    /// depend on the host's stored grants.
    init(app: AppComposition, toolGrants: ToolGrants = ToolGrantsStore().load()) {
        self.app = app
        self.toolGrants = toolGrants
        spokenRepliesEnabled = speaker.isEnabled
        do {
            let store = try PikoCompanionStore()
            companionStore = store
            companionPreferences = store.preferences
        } catch {
            companionPreferences.quietMode = true
            companionPreferenceError = "Piko could not load companion preferences. Learning is paused until you reset them."
            notice = companionPreferenceError
            print("Piko companion preferences: load failed: \(error)")
        }
        speaker.onSpeakingChange = { [weak self] speaking in self?.isSpeaking = speaking }
        #if DEBUG
        // Device screenshot checks of the "You said" card, with no typing needed.
        if ProcessInfo.processInfo.arguments.contains("-PikoUITestStub"),
           let seeded = UserDefaults.standard.string(forKey: "PikoUITestHomeText") {
            text = seeded
        }
        #endif
        lastResultID = app.channel.readResult()?.id
        app.captureCoordinator.onFailure = { [weak self] in self?.present($0) }
        app.captureCoordinator.onCleanupBypassed = { [weak self] in self?.notice = $0 }
        app.captureCoordinator.onCaptureStarted = { [weak self] in self?.prewarmDecisionModel() }
        app.captureCoordinator.onNothingHeard = { [weak self, weak app] in
            guard let self, app?.captureCoordinator.lastCaptureFromKeyboard == false else { return }
            if !self.isFollowUp {
                self.notice = "I didn’t catch that. Tap Talk to Piko and try again."
            }
            let owner = self.responseID
            Task { await self.finishTurn(requestID: owner) }
        }
        app.onPublishFailure = { [weak self] message in self?.notice = message }
        Task { [weak self] in
            if let message = await app.publishingMemory.publishError { self?.notice = message }
        }
        app.onTalkRequested = { [weak self] in await self?.talk() }
        app.onStopRequested = { [weak self] in
            guard let self else { return }
            self.responseTask?.cancel()
            self.proposalTask?.cancel()
            self.clearCancelledTransitionState()
            self.followUpPolicy.endVoiceTurn()
            self.usesVoiceFollowUp = false
            self.voiceSession.end()
            self.clarification = nil
            self.proposalCard = nil
            self.cancelProposalWork()
            self.actionSession = nil
            self.actionCaptureID = nil
            self.actionRequest = nil
            self.conversation = Conversation()
            self.captureStartupTask?.cancel()
            self.resetResponseID()
            self.responseTask = nil
            if self.isExecutingTools {
                self.notice = "The approved action may finish after Stop. Check its destination before retrying."
                if case .done = self.assistant { } else {
                    self.assistant = nil
                    self.engineCaption = nil
                }
                self.speaker.stop()
                return
            }
            self.speaker.stop()
            self.pauseWatch?.cancel()
            self.conversation = Conversation()
            self.assistant = nil
            self.engineCaption = nil
        }
        refresh()
        weeklyDumps = app.dumpLog.countLastSevenDays()
    }

    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canEdit: Bool { !isBusy && !isExecutingTools && assistant != .thinking && phase != .capturing && phase != .tidying }
    var sessionActive: Bool { phase != .idle }
    var canSubmitRequest: Bool {
        !isBusy && !isExecutingTools && phase != .capturing && phase != .tidying && assistant != .thinking
    }

    var petActivity: PikoPetActivity {
        if phase == .capturing { return .listening }
        if isSpeaking { return .speaking }
        if phase == .tidying || assistant == .thinking { return .thinking }
        return isCelebrating ? .happy : .idle
    }

    func setCompanionActive(_ active: Bool) {
        guard active != isCompanionActive else {
            if !active, let proposalCard { dismissProposalCard(proposalCard.id) }
            return
        }
        isCompanionActive = active
        // Home is on screen: an "Open to confirm" from Siri or a background turn has landed.
        if active { app.liveActivityController.clearNeedsConfirm() }
        if !active {
            responseTask?.cancel()
            proposalTask?.cancel()
            clearCancelledTransitionState()
            followUpPolicy.endVoiceTurn()
            usesVoiceFollowUp = false
            voiceSession.end()
            clarification = nil
            proposalCard = nil
            cancelProposalWork()
            if case .contextProposals = assistant { assistant = nil }
            resetResponseID()
            responseTask = nil
            if isExecutingTools {
                conversation = Conversation()
                actionRequest = nil
                actionSession = nil
                actionCaptureID = nil
                if case .done = assistant { } else {
                    assistant = nil
                    engineCaption = nil
                }
                notice = "The approved action may finish while Piko is inactive. Check its destination before retrying."
            } else {
                conversation = Conversation()
                actionRequest = nil
                actionSession = nil
                actionCaptureID = nil
                if assistant == .thinking { assistant = nil; engineCaption = nil }
                if case .proposed = assistant { assistant = nil; engineCaption = nil }
                if case .clarifying = assistant { assistant = nil; engineCaption = nil }
            }
            cancelAutomaticCapture()
            greeting = nil
            speaker.stop()
            celebrationTask?.cancel()
            isCelebrating = false
        } else if !hasOfferedGreeting {
            hasOfferedGreeting = true
            if assistant == nil, companionPreferences.shouldPresentRoutine(.greeting) {
                greeting = companionPreferences.personality.greeting
            }
        }
    }

    private func cancelAutomaticCapture() {
        captureStartupTask?.cancel()
        guard isFollowUp, app.session.currentPhase == .capturing else { return }
        let owner = responseID
        let captureID = captureStartupID
        Task { [weak self] in
            guard let self, self.responseID == owner, self.captureStartupID == captureID else { return }
            await self.stopListeningQuietly()
            guard self.responseID == owner, self.captureStartupID == captureID else { return }
            await self.finishTurn(requestID: owner)
        }
    }

    func patPiko() {
        let offeredGreeting = greeting != nil
        if offeredGreeting {
            recordAttention(.engaged, for: .greeting)
            greeting = nil
        }
        guard offeredGreeting, isCompanionActive, !companionPreferences.quietMode,
              canSubmitRequest, assistant == nil else { return }
        let requestID = responseID
        Task { [weak self] in
            guard let self, self.responseID == requestID, self.isCompanionActive,
                  !self.companionPreferences.quietMode, self.canSubmitRequest,
                  self.assistant == nil else { return }
            await self.speaker.say(self.companionPreferences.personality.greeting,
                                   personality: self.companionPreferences.personality)
        }
    }

    func dismissGreeting() {
        guard greeting != nil else { return }
        recordAttention(.dismissed, for: .greeting)
        greeting = nil
    }

    func setPersonality(_ personality: PikoPersonality) {
        let previous = companionPreferences.personality
        var preferences = companionPreferences
        preferences.personality = personality
        saveCompanionPreferences(preferences)
        if greeting != nil { greeting = companionPreferences.personality.greeting }
        if companionPreferences.personality != previous {
            prewarmDecisionModel()
        }
    }

    func prewarmDecisionModel() {
        app.prewarmDecisionModel(personality: companionPreferences.personality)
    }

    func setQuietMode(_ quiet: Bool) {
        var preferences = companionPreferences
        preferences.quietMode = quiet
        saveCompanionPreferences(preferences)
        if quiet {
            responseTask?.cancel()
            proposalTask?.cancel()
            clearCancelledTransitionState()
            followUpPolicy.endVoiceTurn()
            usesVoiceFollowUp = false
            voiceSession.end()
            clarification = nil
            cancelProposalWork()
            resetResponseID()
            responseTask = nil
            if isExecutingTools {
                conversation = Conversation()
                actionRequest = nil
                actionSession = nil
                actionCaptureID = nil
                if case .done = assistant { } else {
                    assistant = nil
                    engineCaption = nil
                }
                notice = "The approved action may finish while Piko is inactive. Check its destination before retrying."
            } else {
                conversation = Conversation()
                actionRequest = nil
                actionSession = nil
                actionCaptureID = nil
                if assistant == .thinking { assistant = nil; engineCaption = nil }
                if case .proposed = assistant { assistant = nil; engineCaption = nil }
                if case .clarifying = assistant { assistant = nil; engineCaption = nil }
            }
            cancelAutomaticCapture()
            speaker.stop()
            greeting = nil
            celebrationTask?.cancel()
            isCelebrating = false
        }
    }

    func setToolGrant(_ tool: String, allowed: Bool) {
        var grants = toolGrants
        grants.set(tool, allowed: allowed)
        do {
            try ToolGrantsStore().save(grants)
            toolGrants = grants
        } catch {
            notice = "Piko could not save that setting. Please try again."
            print("Piko tool grants: save failed: \(error)")
        }
    }

    func setSpokenReplies(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Speaker.enabledKey)
        spokenRepliesEnabled = enabled
        if !enabled { speaker.stop() }
    }

    func resetCompanionLearning() {
        do {
            if companionStore == nil {
                UserDefaults.standard.removeObject(forKey: PikoCompanionStore.preferencesKey)
                companionStore = try PikoCompanionStore()
            }
            var preferences = companionPreferences
            preferences.resetLearning()
            guard let companionStore else { throw PikoCompanionStorageError.invalidStoredValue }
            try companionStore.save(preferences)
            companionPreferences = preferences
            companionPreferenceError = nil
            notice = "Piko's learned attention patterns have been reset."
        } catch {
            companionPreferenceError = "Piko could not reset companion learning. Your history is unchanged."
            print("Piko companion preferences: reset failed: \(error)")
        }
    }

    private func saveCompanionPreferences(_ preferences: PikoCompanionPreferences) {
        do {
            guard let companionStore else { throw PikoCompanionStorageError.invalidStoredValue }
            try companionStore.save(preferences)
            companionPreferences = preferences
            companionPreferenceError = nil
        } catch {
            companionPreferenceError = "Piko could not save companion preferences. Reset them in Settings to resume learning."
            notice = companionPreferenceError
            print("Piko companion preferences: save failed: \(error)")
        }
    }

    private func recordAttention(_ feedback: PikoAttentionFeedback, for kind: PikoAttentionKind) {
        var preferences = companionPreferences
        preferences.record(feedback, for: kind)
        saveCompanionPreferences(preferences)
    }

    /// Returns true when they talked over it. Listening next picks up from their first word.
    @discardableResult
    private func speak(_ text: String) async -> Bool {
        guard usesVoiceFollowUp, isCompanionActive, !companionPreferences.quietMode else { return false }
        let talkedOver = await app.say(text, with: speaker, personality: companionPreferences.personality)
        // They are talking to Piko by themselves, so the count of automatic listens starts again.
        if talkedOver, followUpPolicy.isVoiceTurnActive { followUpPolicy.beginVoiceTurn() }
        return talkedOver
    }

    /// Also used when Control Center delivers a result before Home initiated capture.
    func beginVoiceTurn() {
        followUpPolicy.beginVoiceTurn()
        usesVoiceFollowUp = true
        voiceSession.begin()
        cancelProposalWork()
        proposalCard = nil
        if case .contextProposals = assistant { assistant = nil }
        clarification = nil
    }

    /// `accepted` runs once Home takes the request, before any work starts; a refused request never
    /// calls it. A queued ask uses it to leave the store only when Home really has it.
    func submitTypedRequest(_ request: String,
                            accepted: (@MainActor () -> Void)? = nil) async -> Bool {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else {
            notice = "Tell Piko what you would like help with."
            return false
        }
        guard canSubmitRequest else {
            notice = "Finish or stop the current request before starting another."
            return false
        }
        accepted?()
        if let card = proposalCard {
            // Typed input cannot confirm a card that belongs to a voice session.
            if card.session == nil && Self.isCardYes(request) {
                let requestID = UUID()
                responseTask?.cancel()
                proposalTask?.cancel()
                setResponseID(requestID)
                isBusy = true
                assistant = .thinking
                error = nil
                notice = nil
                if greeting != nil { recordAttention(.engaged, for: .greeting) }
                greeting = nil
                speaker.stop()
                followUpPolicy.endVoiceTurn()
                usesVoiceFollowUp = false
                voiceSession.end()
                captureStartupTask?.cancel()
                responseTask = nil
                defer { isBusy = false; refresh() }
                #if DEBUG
                if let pause = pauseTypedRequestBeforeRouteForTests {
                    await pause()
                    guard responseID == requestID, !Task.isCancelled else {
                        if responseID == requestID {
                            clearCancelledTransitionState()
                        }
                        return false
                    }
                }
                #endif
                let route = await app.brain.route(request)
                guard responseID == requestID, !Task.isCancelled else {
                    if responseID == requestID {
                        clearCancelledTransitionState()
                    }
                    return false
                }
                let result = CaptureResult(raw: request, shipped: request, route: route)
                await app.memory.record(result)
                guard responseID == requestID, !Task.isCancelled else {
                    if responseID == requestID {
                        clearCancelledTransitionState()
                    }
                    return false
                }
                text = request
                await saveProposalCard(card.id, requestID: requestID,
                                       captureID: result.id, userText: request)
                let completed = responseID == requestID && !Task.isCancelled
                if !completed, responseID == requestID {
                    clearCancelledTransitionState()
                }
                return completed
            }
            dismissProposalCard(card.id)
        }
        error = nil
        notice = nil
        if greeting != nil { recordAttention(.engaged, for: .greeting) }
        greeting = nil
        speaker.stop()
        let typedRequestID = UUID()
        responseTask?.cancel()
        proposalTask?.cancel()
        setResponseID(typedRequestID)
        followUpPolicy.endVoiceTurn()
        usesVoiceFollowUp = false
        voiceSession.end()
        if clarification?.session != nil { clarification = nil }
        actionSession = nil
        if !conversation.isWaiting { actionCaptureID = nil }
        captureStartupTask?.cancel()
        responseTask = nil
        assistant = .thinking
        defer { refresh() }
        #if DEBUG
        if let pause = pauseTypedRequestBeforeRouteForTests {
            await pause()
            guard responseID == typedRequestID, !Task.isCancelled else {
                if responseID == typedRequestID {
                    clearCancelledTransitionState()
                }
                return false
            }
        }
        #endif
        let route = await app.brain.route(request)
        guard responseID == typedRequestID, !Task.isCancelled else {
            if responseID == typedRequestID {
                clearCancelledTransitionState()
            }
            return false
        }
        let result = CaptureResult(raw: request, shipped: request, route: route)
        await app.memory.record(result)
        guard responseID == typedRequestID, !Task.isCancelled else {
            if responseID == typedRequestID {
                clearCancelledTransitionState()
            }
            return false
        }
        text = request
        return await respond(to: result, voiceFollowUp: false)
    }

    private func clearVisibleState() {
        assistant = nil
        engineCaption = nil
    }

    private func clearCancelledTransitionState() {
        responseTransition.rotate()
        let preserveDone: Bool
        if case .done = assistant {
            preserveDone = true
        } else {
            preserveDone = false
        }
        conversation = Conversation()
        actionRequest = nil
        actionSession = nil
        actionCaptureID = nil
        clarification = nil
        proposalCard = nil
        cancelProposalWork()
        if !preserveDone {
            clearVisibleState()
        }
    }

    func refresh() {
        let app = self.app
        let nextPhase = app.captureCoordinator.isTidying ? SessionPhase.tidying : app.session.currentPhase
        if phase != nextPhase { phase = nextPhase }
        let saved = app.channel.readState()
        let nextSkin = saved?.skin ?? .cute
        if skin != nextSkin { skin = nextSkin }
        let nextTint = saved?.tint ?? .white
        if tint != nextTint { tint = nextTint }
        activity.setActive(phase == .capturing)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: microphonePermission = "Allowed"
        case .denied: microphonePermission = "Off"
        default: microphonePermission = "Not requested"
        }
    }

    func observe() async {
        refresh()
        let channel = app.channel
        // A capture stopped from the Dynamic Island can finish while Piko is in the background,
        // when nothing is listening. Pick up that result as soon as Piko is back on screen.
        if let result = channel.readResult(), result.id != lastResultID {
            lastResultID = result.id
            text = result.shipped
            // Not one a background turn already decided, and not one from long ago.
            if !app.captureCoordinator.lastCaptureFromKeyboard, app.resultPickup.shouldDecide(result) {
                Task { await self.respond(to: result) }
            }
        }
        for await signal in channel.signals {
            guard !Task.isCancelled else { return }
            if signal == .audioLevelUpdated {
                if let sample = (channel as? any AudioLevelChannel)?.readAudioLevel() {
                    activity.receive(sample)
                }
                continue
            }
            refresh()
            if signal == .draftUpdated, phase == .capturing, let draft = channel.readDraft() {
                if draft.text != text { lastDraftChange = .now }
                text = draft.text
            }
            if signal == .resultReady, let result = channel.readResult(), result.id != lastResultID {
                lastResultID = result.id
                text = result.shipped
                if !app.captureCoordinator.lastCaptureFromKeyboard, app.resultPickup.shouldDecide(result) {
                    Task { await self.respond(to: result) }
                }
            }
        }
    }

    func toggleCapture() async {
        guard !isBusy, !isExecutingTools, assistant != .thinking, !app.captureCoordinator.isTidying else { return }
        isBusy = true
        error = nil
        notice = nil
        defer { isBusy = false; refresh() }
        let app = self.app
        if app.session.currentPhase == .capturing {
            pauseWatch?.cancel()
            await app.captureCoordinator.stopCapture()
            return
        }
        await listen(followUp: conversation.isWaiting || proposalCard != nil)
    }

    /// Talk to Piko from Control Center, the Action Button or Siri.
    func talk() async {
        guard !isBusy, !isExecutingTools, assistant != .thinking,
              app.session.currentPhase != .capturing, !app.captureCoordinator.isTidying else { return }
        if UIApplication.shared.applicationState == .active { setCompanionActive(true) }
        await listen(followUp: conversation.isWaiting || proposalCard != nil)
    }

    /// Starts listening and ends the turn on its own when the speaker pauses — no "I'm done" tap.
    private func listen(followUp: Bool, requestID: UUID? = nil) async {
        guard !Task.isCancelled, requestID.map({ $0 == responseID }) ?? true else { return }
        let owner = requestID ?? UUID()
        if requestID == nil {
            guard isCompanionActive, UIApplication.shared.applicationState == .active else { return }
            app.captureCoordinator.isTalkedOver = false
            beginVoiceTurn()
            responseTask?.cancel()
            setResponseID(owner)
            responseTask = nil
        } else if !followUpPolicy.takeAutomaticListen(
            voiceInitiated: usesVoiceFollowUp, isQuiet: companionPreferences.quietMode,
            isForeground: UIApplication.shared.applicationState == .active,
            isCurrent: isCompanionActive && responseID == owner,
            succeeded: true, isExecutingTools: isExecutingTools
        ) {
            await finishTurn(requestID: owner)
            return
        }
        #if DEBUG
        if requestID != nil && suppressAutomaticCaptureForTests { return }
        #endif
        let captureID = UUID()
        captureStartupID = captureID
        captureStartupTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performListen(followUp: followUp, requestID: owner, captureID: captureID,
                                     automatic: requestID != nil)
        }
        captureStartupTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if captureStartupID == captureID { captureStartupTask = nil }
    }

    private func checkCaptureStartup(requestID: UUID, captureID: UUID, automatic: Bool) throws {
        try Task.checkCancellation()
        guard responseID == requestID, captureStartupID == captureID, isCompanionActive,
              UIApplication.shared.applicationState == .active,
              !automatic || (followUpPolicy.isVoiceTurnActive && usesVoiceFollowUp
                             && !companionPreferences.quietMode && !isExecutingTools) else {
            throw CancellationError()
        }
    }

    private func performListen(followUp: Bool, requestID: UUID, captureID: UUID,
                               automatic: Bool) async {
        let wasIdle = app.session.currentPhase == .idle
        do {
            try checkCaptureStartup(requestID: requestID, captureID: captureID, automatic: automatic)
            if greeting != nil { recordAttention(.engaged, for: .greeting); greeting = nil }
            speaker.stop()
            error = nil
            if !followUp { notice = nil }
            try await prepareSession()
            try checkCaptureStartup(requestID: requestID, captureID: captureID, automatic: automatic)
            text = ""
            discardNextResult = false
            await app.showLiveActivity()
            try checkCaptureStartup(requestID: requestID, captureID: captureID, automatic: automatic)
            try await app.captureCoordinator.startCapture()
            try checkCaptureStartup(requestID: requestID, captureID: captureID, automatic: automatic)
            isFollowUp = followUp
            lastDraftChange = .now
            watchForPause()
        } catch {
            guard captureStartupID == captureID else { return }
            if error is CancellationError || Task.isCancelled || responseID != requestID || !isCompanionActive {
                if app.session.currentPhase == .capturing {
                    discardNextResult = true
                    await app.captureCoordinator.cancelCapture()
                }
                guard captureStartupID == captureID else { return }
                if wasIdle, app.session.currentPhase == .armed { await app.session.disarm() }
                guard captureStartupID == captureID, responseID == requestID else { return }
                await app.endTurnActivity()
                return
            }
            present(error)
            await finishTurn(requestID: requestID)
        }
    }

    private func watchForPause() {
        pauseWatch?.cancel()
        let started = Date()
        pauseWatch = Task { [weak self] in
            var early = EarlyStart()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled, self.app.session.currentPhase == .capturing else { return }
                let heard = !self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let quiet = Date().timeIntervalSince(self.lastDraftChange)
                let waited = Date().timeIntervalSince(started)
                switch early.next(self.text, micQuietFor: self.app.session.quietFor, wordsQuietFor: quiet) {
                case .think: Task { [text = self.text] in await self.thinkEarly(text) }
                case .sayingMore: self.prewarmDecisionModel()
                case nil: break
                }
                if EndOfTurn.isFinished(self.text, micQuietFor: self.app.session.quietFor)
                    || (heard && quiet >= EndOfTurn.pause) || (!heard && waited >= (self.isFollowUp ? 6 : 10)) {
                    await self.app.captureCoordinator.stopCapture()
                    return
                }
            }
        }
    }

    func startSession() async {
        guard !isBusy, !sessionActive else { return }
        isBusy = true
        error = nil
        defer { isBusy = false; refresh() }
        do { try await prepareSession() } catch { present(error) }
    }

    func setAlwaysListening(_ on: Bool) async {
        error = nil
        do { try await app.setAlwaysListening(on) } catch { present(error) }
        refresh()
    }

    func endSession() async {
        guard !isBusy, !app.captureCoordinator.isTidying else { return }
        isBusy = true
        app.alwaysListening.set(false)
        defer { isBusy = false; refresh() }
        responseTask?.cancel()
        proposalTask?.cancel()
        followUpPolicy.endVoiceTurn()
        usesVoiceFollowUp = false
        voiceSession.end()
        clarification = nil
        proposalCard = nil
        cancelProposalWork()
        clearCancelledTransitionState()
        if case .contextProposals = assistant { assistant = nil }
        resetResponseID()
        responseTask = nil
        conversation = Conversation()
        actionRequest = nil
        actionSession = nil
        actionCaptureID = nil
        if isExecutingTools {
            if case .done = assistant { } else {
                assistant = nil
                engineCaption = nil
            }
            notice = "The approved action may finish after Piko stops. Check its destination before retrying."
        }
        captureStartupTask?.cancel()
        let app = self.app
        if app.session.currentPhase == .capturing { await app.captureCoordinator.stopCapture(endSession: true) }
        await app.session.disarm()
        await app.liveActivityController.end()
    }

    /// One voice turn: answer a pending question, or plan a new request, on-device.
    @discardableResult
    func respond(to result: CaptureResult, voiceFollowUp: Bool = true) async -> Bool {
        pauseWatch?.cancel()
        if discardNextResult, voiceFollowUp {
            discardNextResult = false
            return false
        }
        if !voiceFollowUp {
            followUpPolicy.endVoiceTurn()
            usesVoiceFollowUp = false
            voiceSession.end()
            proposalCard = nil
            if clarification?.session != nil { clarification = nil }
            actionSession = nil
            if !conversation.isWaiting { actionCaptureID = nil }
        } else if voiceSession.owner == nil {
            // A capture launched from Control Center may arrive without Home having called listen.
            guard isCompanionActive, !companionPreferences.quietMode,
                  UIApplication.shared.applicationState == .active else { return false }
            beginVoiceTurn()
        }
        guard !isExecutingTools else {
            notice = "Let the approved action finish before starting another request."
            return false
        }
        let requestID = UUID()
        responseTask?.cancel()
        proposalTask?.cancel()
        setResponseID(requestID)
        captureStartupTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performResponse(to: result, voiceFollowUp: voiceFollowUp, requestID: requestID)
        }
        responseTask = task
        let transition = responseTransition
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            transition.rotate()
        }
        let completed = responseID == requestID && !Task.isCancelled
        if responseID == requestID {
            responseTask = nil
            if !completed {
                clearCancelledTransitionState()
            }
        }
        return completed
    }

    private func isCurrent(_ requestID: UUID, session: UUID?) -> Bool {
        guard responseID == requestID, !Task.isCancelled else { return false }
        guard let session else { return true }
        return voiceSession.owner == session && followUpPolicy.isVoiceTurnActive
            && usesVoiceFollowUp && isCompanionActive
            && UIApplication.shared.applicationState == .active
    }

    @discardableResult
    private func recordTurn(_ event: AssistantTurnEvent, captureID: UUID,
                            requestID: UUID? = nil, session: UUID? = nil) async -> Bool {
        let transitionID = requestID ?? responseID
        let commitToken = responseTransition.commitToken()
        if let requestID {
            guard isCurrent(requestID, session: session) else { return false }
        } else {
            guard responseID == transitionID, !Task.isCancelled else { return false }
        }
        #if DEBUG
        if let pause = pauseBeforeRecordingForTests {
            await pause()
            if let requestID {
                guard isCurrent(requestID, session: session) else { return false }
            } else {
                guard responseID == transitionID, !Task.isCancelled else { return false }
            }
        }
        #endif
        do {
            try await app.turnRecorder.record(
                event,
                captureID: captureID,
                at: .now,
                isCurrent: { [weak self] in
                    await MainActor.run {
                        guard let self else { return false }
                        if let requestID {
                            return self.isCurrent(requestID, session: session)
                        }
                        return self.responseID == transitionID && !Task.isCancelled
                    }
                },
                commitToken: commitToken
            )
            return true
        } catch {
            if let requestID {
                guard isCurrent(requestID, session: session) else { return false }
            } else {
                guard responseID == transitionID, !Task.isCancelled else { return false }
            }
            notice = "Piko showed the result, but could not save this conversation turn."
            return false
        }
    }

    private func recordExchange(user: String, reply: String, requestID: UUID, session: UUID?) {
        guard let session, isCurrent(requestID, session: session) else { return }
        voiceSession.append(user: user, reply: reply, owner: session)
    }

    private func personalFactReceipt(for call: ToolCall, requestID: UUID,
                                     session: UUID?) async -> PersonalFactReceipt? {
        guard isCurrent(requestID, session: session),
              let intent = PersonalIntent.parse(call.text) else { return nil }
        var sourceTurn: Int64?
        if let sourceCaptureID = call.sourceCaptureID {
            sourceTurn = (try? await app.memory.captureTurn(forCapture: sourceCaptureID))?.lsn
            guard isCurrent(requestID, session: session) else { return nil }
        }
        let currentRevision = (try? await app.memory.fact(forKey: intent.key))?.lsn
        guard isCurrent(requestID, session: session) else { return nil }
        return PersonalFactReceipt(
            key: intent.key,
            revision: currentRevision ?? call.expectedFactLSN,
            sourceTurn: sourceTurn
        )
    }

    private static func caption(for source: EngineSource) -> String {
        switch source {
        case .model: "On-device model"
        case .rules(let reason): "Rules · \(reason.replacingOccurrences(of: "\n", with: " "))"
        }
    }

    private static func contextAnswerKey(for question: String) -> String? {
        let edge = CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: ".!?")
        )
        let text = question.trimmingCharacters(in: edge)
        let patterns: [(String, String)] = [
            (#"^what does ([\p{L}]+) drink$"#, "usual"),
            (#"^what does ([\p{L}]+) usually have$"#, "usual"),
            (#"^what[\u0027’]s ([\p{L}]+)[\u0027’]s usual$"#, "usual"),
            (#"^when do I meet ([\p{L}]+)$"#, "meets"),
        ]
        for (pattern, suffix) in patterns {
            guard let regex = try? NSRegularExpression(
                      pattern: pattern, options: [.caseInsensitive]
                  ),
                  let match = regex.firstMatch(
                      in: text, range: NSRange(text.startIndex..., in: text)
                  ),
                  let range = Range(match.range(at: 1), in: text) else {
                continue
            }
            return "person/" + text[range].lowercased() + "/" + suffix
        }
        return nil
    }

    /// Only confirmed facts are offered to general decisions. Raw dictations are searched
    /// separately for explicit history quotes, never as generic evidence after a fact was forgotten.
    private func decisionContext(for result: CaptureResult, request: String,
                                 requestID: UUID, session: UUID?) async throws -> DecisionContext {
        let origin = try? await app.memory.captureTurn(forCapture: result.id)
        guard isCurrent(requestID, session: session) else { throw CancellationError() }
        // A missing history insert cannot ground a proposal, but does not prevent
        // unrelated requests from using independently verified saved facts.
        if let origin, origin.role != .user || origin.session != result.id || origin.text != result.shipped {
            throw PikoError.storageUnavailable
        }
        let facts = try await savedFacts(for: request) { self.isCurrent(requestID, session: session) }
        return DecisionContext(facts: facts, recent: session != nil && session == voiceSession.owner
                               ? voiceSession.recent : [], personality: companionPreferences.personality)
    }

    private func savedFacts(for request: String, stillWanted: () -> Bool) async throws -> [MemoryFact] {
        let keywords = Array(RecallQuery.keywords(from: request).prefix(4))
        var facts: [MemoryFact] = []
        if keywords.isEmpty {
            // Still test the throwing read path instead of silently treating a broken store as empty.
            _ = try await app.memory.facts(matching: nil, limit: 1)
            guard stillWanted() else { throw CancellationError() }
        }
        for keyword in keywords {
            let matches = try await app.memory.facts(matching: keyword, limit: 5)
            guard stillWanted() else { throw CancellationError() }
            for fact in matches where !facts.contains(where: { $0.key == fact.key }) {
                facts.append(fact)
                if facts.count == 5 { break }
            }
            if facts.count == 5 { break }
        }
        return facts
    }

    /// They paused, so start on the reply. A request that continues something on screen waits for its end.
    func thinkEarly(_ text: String) async {
        guard !conversation.isWaiting, proposalCard == nil, clarification == nil, shownMoments == nil, lookedAt == nil,
              let facts = try? await savedFacts(for: text, stillWanted: { !Task.isCancelled }) else { return }
        await app.thinkEarly(text, context: DecisionContext(
            facts: facts, recent: voiceSession.recent, personality: companionPreferences.personality))
    }

    private func quotedHistory(for result: CaptureResult, requestID: UUID,
                               session: UUID?) async throws -> [CaptureResult] {
        let origin = try? await app.memory.captureTurn(forCapture: result.id)
        guard isCurrent(requestID, session: session) else { throw CancellationError() }
        // A missing history insert cannot ground a proposal, but does not prevent
        // unrelated requests from using independently verified saved facts.
        if let origin, origin.role != .user || origin.session != result.id || origin.text != result.shipped {
            throw PikoError.storageUnavailable
        }
        var history: [CaptureResult] = []
        for keyword in RecallQuery.keywords(from: result.shipped).prefix(4) {
            let matches = await app.memory.search(keyword, limit: 5)
            guard isCurrent(requestID, session: session) else { throw CancellationError() }
            for match in matches where match.id != result.id
                && !history.contains(where: { $0.id == match.id }) {
                let source = try await app.memory.captureTurn(forCapture: match.id)
                guard isCurrent(requestID, session: session) else { throw CancellationError() }
                guard source.role == .user, source.session == match.id,
                      source.text == match.shipped else { throw PikoError.storageUnavailable }
                history.append(match)
                if history.count == 5 { break }
            }
            if history.count == 5 { break }
        }
        return history
    }

    private func performResponse(to result: CaptureResult, voiceFollowUp: Bool, requestID: UUID) async {
        let session = voiceFollowUp ? voiceSession.owner : nil
        guard isCurrent(requestID, session: session) else { return }
        usesVoiceFollowUp = voiceFollowUp
        celebrationTask?.cancel()
        isCelebrating = false
        let app = self.app
        let wasWaiting = conversation.isWaiting
        let pendingCard = proposalCard
        // A closing voice turn leaves the prior answer visible; keep its source label.
        if !wasWaiting, !(voiceFollowUp && isFollowUp && FollowUpPolicy.isClosing(result.shipped)) {
            engineCaption = nil
        }
        if wasWaiting,
           let reply = await hear(result.shipped, requestID: requestID) {
            guard isCurrent(requestID, session: session) else { return }
            await handle(reply, requestID: requestID, userText: result.shipped,
                         captureID: result.id)
            return
        }
        guard isCurrent(requestID, session: session) else { return }
        if let pendingCard {
            if pendingCard.session == session && voiceFollowUp {
                if Self.isCardYes(result.shipped) {
                    await saveProposalCard(
                        pendingCard.id, voice: true, requestID: requestID,
                        captureID: result.id, userText: result.shipped
                    )
                    return
                }
                if Self.isCardNo(result.shipped) || FollowUpPolicy.isClosing(result.shipped) {
                    dismissProposalCard(pendingCard.id, invalidateTransition: false)
                    await finishTurn(requestID: requestID)
                    return
                }
            }
            dismissProposalCard(pendingCard.id, invalidateTransition: false)
        }
        if wasWaiting {
            conversation = Conversation()
            actionRequest = nil
            actionSession = nil
            actionCaptureID = nil
            engineCaption = nil
        }
        if voiceFollowUp, isFollowUp, !wasWaiting,
           FollowUpPolicy.isClosing(result.shipped) {
            await finishTurn(requestID: requestID)
            return
        }
        assistant = .thinking
        if await respondToPicture(result, requestID: requestID, session: session) { return }
        guard isCurrent(requestID, session: session) else { return }
        if let (query, turnedDown) = momentSearch(in: result.shipped) {
            clarification = nil
            let answer = await app.photos.find(query, turnedDown: turnedDown)
            guard isCurrent(requestID, session: session) else { return }
            shownMoments = answer
            assistant = .moments(answer)
            recordExchange(user: result.shipped, reply: answer.line, requestID: requestID, session: session)
            await recordTurn(.answer(answer.line), captureID: result.id, requestID: requestID, session: session)
            guard isCurrent(requestID, session: session) else { return }
            await speak(answer.line)
            guard isCurrent(requestID, session: session) else { return }
            await listen(followUp: true, requestID: requestID)
            return
        }
        if let intent = PersonalIntent.parse(result.shipped) {
            clarification = nil
            engineCaption = nil
            await respondToPersonal(intent, capture: result, requestID: requestID)
            return
        }
        do {
            if ContextAnswer.recognizes(result.shipped) {
                let reply = try await ContextAnswer(memory: app.memory).answer(result.shipped)
                guard isCurrent(requestID, session: session) else { return }
                let key = Self.contextAnswerKey(for: result.shipped) ?? "unknown/context"
                let answer: String
                let source: String?
                var revision: Int64?
                var sourceTurn: Int64?
                switch reply {
                case .unknown:
                    answer = "I don't know that yet. Tell me and I can save it."
                    source = nil
                case .grounded(_, let quote, let lsn, let date):
                    answer = quote + (quote.hasSuffix(".") ? "" : ".")
                    source = "You said on \(date.formatted(date: .abbreviated, time: .omitted)): \"\(quote)\""
                    let fact = try await app.memory.fact(forKey: key)
                    guard isCurrent(requestID, session: session) else { return }
                    revision = fact?.lsn
                    sourceTurn = lsn
                }
                engineCaption = "Rules · Saved context"
                assistant = .personalAnswer(answer, source: source)
                recordExchange(user: result.shipped, reply: answer,
                               requestID: requestID, session: session)
                await recordTurn(
                    .personalFactAnswer(
                        key: key,
                        revision: revision,
                        sourceTurn: sourceTurn
                    ),
                    captureID: result.id,
                    requestID: requestID,
                    session: session
                )
                guard isCurrent(requestID, session: session) else { return }
                await speak(answer)
                guard isCurrent(requestID, session: session) else { return }
                await listen(followUp: true, requestID: requestID)
                return
            }
            // A missing history turn must not prevent unrelated recall or model requests.
            let turn = try? await app.memory.captureTurn(forCapture: result.id)
            guard isCurrent(requestID, session: session) else { return }
            let candidates = turn.flatMap { turn in
                turn.role == .user && turn.session == result.id && turn.text == result.shipped
                    ? RuleContextProposer().propose(from: turn) : nil
            } ?? []
            if !candidates.isEmpty {
                var items: [ProposalCard.Item] = []
                var unchanged = 0
                var blocked = 0
                let organizer = ContextOrganizer(memory: app.memory)
                for candidate in candidates {
                    do {
                        let staged = try await organizer.stage(candidate)
                        guard isCurrent(requestID, session: session) else { return }
                        if case .unchanged = staged { unchanged += 1 }
                        else { items.append(ProposalCard.Item(staged: staged)) }
                    } catch ProposalGateError.sensitiveContent {
                        blocked += 1
                    }
                }
                if !items.isEmpty {
                    let card = ProposalCard(session: session, items: items)
                    proposalCard = card
                    engineCaption = "Rules · Suggested context"
                    assistant = .contextProposals(card)
                    let prompt = "I can save \(items.count) things about \(items.first?.proposal.entityName ?? "you"). Save them?"
                    recordExchange(user: result.shipped, reply: prompt,
                                   requestID: requestID, session: session)
                    await recordTurn(.question(prompt), captureID: result.id,
                                     requestID: requestID, session: session)
                    guard isCurrent(requestID, session: session), proposalCard?.id == card.id else { return }
                    await speak(prompt)
                    guard isCurrent(requestID, session: session), proposalCard?.id == card.id else { return }
                    await listen(followUp: true, requestID: requestID)
                    return
                }
                if unchanged > 0 || blocked == candidates.count {
                    let answer = unchanged > 0 ? "I already have that."
                        : "Piko doesn't save passwords, payment, codes or ID numbers."
                    assistant = .answer(answer)
                    recordExchange(user: result.shipped, reply: answer,
                                   requestID: requestID, session: session)
                    await recordTurn(.answer(answer), captureID: result.id,
                                     requestID: requestID, session: session)
                    guard isCurrent(requestID, session: session) else { return }
                    await speak(answer)
                    guard isCurrent(requestID, session: session) else { return }
                    await listen(followUp: true, requestID: requestID)
                    return
                }
            }
            // Any question may be about something they said before, however it is worded.
            let asksPiko = result.route == .recall
                || (clarification == nil && NoteAnswer.isQuestion(result.shipped))
            let said = asksPiko ? await app.noteAnswer.note(answering: result.shipped, asking: result.id) : nil
            guard isCurrent(requestID, session: session) else { return }
            if result.route == .recall || said?.isSure == true {
                clarification = nil
                let answer: String
                if let said {
                    answer = said.reply
                } else {
                    let history = try await quotedHistory(for: result, requestID: requestID, session: session)
                    guard isCurrent(requestID, session: session) else { return }
                    answer = try await RuleOrganizer().answer(result.shipped, from: history)
                    guard isCurrent(requestID, session: session) else { return }
                }
                engineCaption = "Rules · Quoted dictation history"
                assistant = .answer(answer)
                // A history quote may contain a previously forgotten value. Do not retain it
                // as implicit evidence for the next general model request.
                recordExchange(user: result.shipped, reply: answer,
                               requestID: requestID, session: session)
                await recordTurn(.answer(answer), captureID: result.id,
                                 requestID: requestID, session: session)
                guard isCurrent(requestID, session: session) else { return }
                await speak(answer)
                guard isCurrent(requestID, session: session) else { return }
                await listen(followUp: true, requestID: requestID)
            } else {
                let pending = clarification?.session == session ? clarification : nil
                // Only actual user words can ground an action. The prior model question stays
                // separately quoted in context, never in the current request.
                let request = pending.map { "\($0.original)\n\(result.shipped)" } ?? result.shipped
                clarification = nil
                let baseContext = try await decisionContext(for: result, request: request,
                                                        requestID: requestID, session: session)
                guard isCurrent(requestID, session: session) else { return }
                let context = DecisionContext(facts: baseContext.facts, history: baseContext.history,
                                              recent: baseContext.recent, personality: baseContext.personality,
                                              pendingClarification: pending.map {
                                                  PendingClarification(originalRequest: $0.original,
                                                                       question: $0.question)
                                              })
                let tools = app.harness.actionDescriptors
                let decision = try await app.decider.decide(request, context: context, tools: tools, now: .now)
                guard isCurrent(requestID, session: session) else { return }
                engineCaption = Self.caption(for: decision.source)
                switch decision.decision {
                case .answer(var answer), .unknown(var answer):
                    if case .unknown = decision.decision, let said { answer = said.reply }
                    assistant = .answer(answer)
                    showIsland(LiveActivityContent.islandStatus(for: decision.decision))
                    recordExchange(user: result.shipped, reply: answer, requestID: requestID, session: session)
                    await recordTurn(.answer(answer), captureID: result.id,
                                     requestID: requestID, session: session)
                    guard isCurrent(requestID, session: session) else { return }
                    await speak(answer)
                    guard isCurrent(requestID, session: session) else { return }
                    await listen(followUp: true, requestID: requestID)
                case .ask(let question):
                    clarification = Clarification(original: request, question: question, session: session)
                    assistant = .clarifying(question)
                    recordExchange(user: result.shipped, reply: question, requestID: requestID, session: session)
                    await recordTurn(.question(question), captureID: result.id,
                                     requestID: requestID, session: session)
                    guard isCurrent(requestID, session: session) else { return }
                    await speak(question)
                    guard isCurrent(requestID, session: session) else { return }
                    await listen(followUp: true, requestID: requestID)
                case .act(let plan):
                    guard !plan.isEmpty, plan.count <= app.harness.maxSteps,
                          plan.allSatisfy({ call in
                              tools.contains(where: { $0.name == call.tool })
                                  && !call.tool.lowercased().hasPrefix("memory.")
                          }) else {
                        engineCaption = "Rules · Unregistered model action"
                        assistant = .answer("I couldn't safely run that action. Please try again.")
                        showIsland(LiveActivityContent.failureStatus)
                        let answer = "I couldn't safely run that action. Please try again."
                        recordExchange(user: result.shipped, reply: answer,
                                       requestID: requestID, session: session)
                        await recordTurn(.answer(answer), captureID: result.id,
                                         requestID: requestID, session: session)
                        guard isCurrent(requestID, session: session) else { return }
                        await finishTurn(requestID: requestID)
                        return
                    }
                    var talk = Conversation()
                    let reply = await talk.begin(plan, context: calendar, now: .now,
                                                 descriptors: app.harness.descriptors,
                                                 requiresExplicitConfirmation: pending != nil
                                                     || decision.requiresExplicitConfirmation,
                                                 grants: toolGrants)
                    guard isCurrent(requestID, session: session) else { return }
                    conversation = talk
                    actionRequest = request
                    // Home has no clarification state for "original\nanswer"; it re-asks the original.
                    actionHomeRequest = pending?.original ?? request
                    actionSession = session
                    actionCaptureID = result.id
                    await handle(reply, requestID: requestID, userText: result.shipped,
                                 captureID: result.id)
                }
            }
        } catch {
            guard isCurrent(requestID, session: session) else { return }
            assistant = nil
            engineCaption = nil
            self.error = "I couldn't check your saved information just now. Please try again."
            showIsland(LiveActivityContent.failureStatus)
            await finishTurn(requestID: requestID)
        }
    }

    /// Shows a picture another app handed over, ready for a question.
    func showOpenedPicture() {
        guard !isExecutingTools, let image = app.takeOpenedPicture() else { return }
        dismissAssistant()
        text = ""
        error = nil
        let picture = LookedAtPicture(image: image, line: "What would you like to know about this?")
        lookedAt = picture
        assistant = .picture(picture)
    }

    /// "What does this say?", "add this to my calendar". False when the words are not about a picture.
    private func respondToPicture(_ result: CaptureResult, requestID: UUID, session: UUID?) async -> Bool {
        let shown = lookedAt
        lookedAt = nil
        let asked = clarification == nil ? LookRequest.parse(result.shipped) : nil
        // With a picture on screen, any question may be about it.
        let isFollowUp = asked == nil && shown != nil && NoteAnswer.isQuestion(result.shipped)
        guard let request = asked ?? (isFollowUp ? LookRequest(wish: .answer) : nil) else { return false }

        let (image, problem) = await pictureInView(for: request, shown: shown)
        guard isCurrent(requestID, session: session) else { return true }
        guard let image else {
            // "Add this" with nothing in view may be about what was just said.
            guard request.wish == .answer else { return false }
            await finishPictureTurn(.answer(problem), line: problem, result, requestID: requestID, session: session)
            return true
        }
        if request.wish != .answer {
            let call = await app.pictureAnswer.draft(request.wish, from: image)
            guard isCurrent(requestID, session: session) else { return true }
            guard let call, app.harness.actionDescriptors.contains(where: { $0.name == call.tool }) else {
                let line = "I can't see what to add from this."
                let picture = LookedAtPicture(image: image, line: line)
                lookedAt = picture
                await finishPictureTurn(.picture(picture), line: line, result, requestID: requestID, session: session)
                return true
            }
            var talk = Conversation()
            // The details come from a picture, not from the user, so this always asks first.
            let reply = await talk.begin([call], context: calendar, now: .now, descriptors: app.harness.descriptors,
                                         requiresExplicitConfirmation: true, grants: toolGrants)
            guard isCurrent(requestID, session: session) else { return true }
            conversation = talk
            actionRequest = result.shipped
            actionHomeRequest = result.shipped
            actionSession = session
            actionCaptureID = result.id
            await handle(reply, requestID: requestID, userText: result.shipped, captureID: result.id)
            return true
        }
        let answer = await app.pictureAnswer.reply(to: result.shipped, about: image)
        guard isCurrent(requestID, session: session) else { return true }
        if isFollowUp, !answer.isShown { return false }
        let picture = LookedAtPicture(image: image, line: answer.text)
        lookedAt = picture
        await finishPictureTurn(.picture(picture), line: answer.text, result, requestID: requestID, session: session)
        return true
    }

    private func pictureInView(for request: LookRequest, shown: LookedAtPicture?) async -> (CGImage?, problem: String) {
        if !request.namesScreen {
            if let shown { return (shown.image, "") }
            if let photo = shownMoments?.matches.first?.record, !photo.isVideo, let image = await PictureInView.photo(photo.id) {
                return (image, "")
            }
        }
        guard await PhotoRecall.requestAccess() else { return (nil, PhotoRecall.noAccess) }
        return (await PictureInView.newestScreenshot(anyAge: request.namesScreen), "Take a screenshot, then ask me again.")
    }

    private func finishPictureTurn(_ state: AssistantState, line: String, _ result: CaptureResult,
                                   requestID: UUID, session: UUID?) async {
        clarification = nil
        assistant = state
        // What a picture says must not reach the next model request as if someone had said it.
        recordExchange(user: result.shipped, reply: "I answered from a picture.", requestID: requestID, session: session)
        await recordTurn(.answer(line), captureID: result.id, requestID: requestID, session: session)
        guard isCurrent(requestID, session: session) else { return }
        await speak(line)
        guard isCurrent(requestID, session: session) else { return }
        await listen(followUp: true, requestID: requestID)
    }

    /// A new photo request, or more about the one on screen. Nil for everything else.
    private func momentSearch(in text: String) -> (query: MomentQuery, turnedDown: Set<String>)? {
        let shown = shownMoments
        let isRefining = isRefiningMoments
        shownMoments = nil
        isRefiningMoments = false
        if let query = MomentQuery.parse(text) { return (query, []) }
        guard let shown, isRefining || MomentQuery.isCorrection(text) else { return nil }
        return (MomentQuery.refine(shown.query, with: text),
                shown.turnedDown.union(shown.matches.map(\.record.id).prefix(1)))
    }

    /// The face that goes with the name they said. Remembers it and looks again.
    func rememberFace(_ face: SeenFace) async {
        guard let asked = shownMoments, case .moments = assistant else { return }
        let answer = await app.photos.remember(face, for: asked)
        // Something else may have been asked meanwhile.
        guard shownMoments == asked, case .moments = assistant else { return }
        shownMoments = answer
        assistant = .moments(answer)
    }

    /// Replaces an early guess once every photo has been looked through, if it is still on screen.
    func improveMoment(_ guess: MomentAnswer) async {
        guard guess.isEarlyGuess else { return }
        await app.photos.finishLooking()
        guard !Task.isCancelled else { return }
        let answer = await app.photos.find(guess.query, turnedDown: guess.turnedDown)
        guard !Task.isCancelled, shownMoments == guess, case .moments = assistant else { return }
        shownMoments = answer
        assistant = .moments(answer)
    }

    /// "Not it? Tell me more": listens for a detail to add.
    func tellMoreAboutMoment() async {
        isRefiningMoments = shownMoments != nil
        await talk()
    }

    private func respondToPersonal(_ intent: PersonalIntent, capture: CaptureResult, requestID: UUID) async {
        let session = usesVoiceFollowUp ? voiceSession.owner : nil
        do {
            switch intent {
            case .ask(let key, let subject):
                let fact = try await app.memory.fact(forKey: key)
                guard isCurrent(requestID, session: session) else { return }
                let source: MemoryTurn?
                if let sourceTurn = fact?.sourceTurn {
                    source = try await app.memory.turn(lsn: sourceTurn)
                } else {
                    source = nil
                }
                guard isCurrent(requestID, session: session) else { return }
                let answer = PersonalAnswer.reply(subject: subject, fact: fact)
                let sourceLabel = source.flatMap {
                    $0.role == .user
                        ? "From what you told Piko on \($0.at.formatted(date: .abbreviated, time: .omitted))"
                        : nil
                }
                engineCaption = "Rules · Personal fact lookup"
                assistant = .personalAnswer(answer, source: sourceLabel)
                recordExchange(user: capture.shipped, reply: answer, requestID: requestID, session: session)
                await recordTurn(
                    .personalFactAnswer(
                        key: key,
                        revision: fact?.lsn,
                        sourceTurn: fact?.sourceTurn
                    ),
                    captureID: capture.id,
                    requestID: requestID,
                    session: session
                )
                guard isCurrent(requestID, session: session) else { return }
                await speak(answer)
                guard isCurrent(requestID, session: session) else { return }
                await listen(followUp: true, requestID: requestID)

            case .remember, .forget:
                let origin = try await app.memory.captureTurn(forCapture: capture.id)
                guard isCurrent(requestID, session: session) else { return }
                guard origin.role == .user, origin.session == capture.id,
                      PersonalIntent.parse(origin.text) == intent else {
                    throw PersonalFactToolError.unverifiedOrigin
                }
                let existing = try await app.memory.fact(forKey: intent.key)
                guard isCurrent(requestID, session: session) else { return }
                if case .forget = intent, existing == nil {
                    let answer = "I don't have a saved fact about your \(intent.subject) to forget."
                    engineCaption = "Rules · No saved personal fact"
                    assistant = .personalAnswer(answer, source: nil)
                    recordExchange(user: capture.shipped, reply: answer, requestID: requestID, session: session)
                    await recordTurn(
                        .personalFactAnswer(
                            key: intent.key,
                            revision: nil,
                            sourceTurn: nil
                        ),
                        captureID: capture.id,
                        requestID: requestID,
                        session: session
                    )
                    guard isCurrent(requestID, session: session) else { return }
                    await speak(answer)
                    guard isCurrent(requestID, session: session) else { return }
                    await listen(followUp: true, requestID: requestID)
                    return
                }
                let tool = if case .remember = intent { ToolName.remember } else { ToolName.forget }
                let call = ToolCall(tool: tool, text: origin.text, sourceCaptureID: capture.id,
                                    expectedFactLSN: existing?.lsn)
                var talk = conversation
                let reply = await talk.begin([call], context: nil, now: .now,
                                             descriptors: app.harness.descriptors)
                guard isCurrent(requestID, session: session) else { return }
                conversation = talk
                engineCaption = "Rules · Explicit personal memory"
                actionRequest = origin.text
                actionHomeRequest = origin.text
                actionSession = session
                actionCaptureID = capture.id
                if let existing, case .confirm(let prompt) = reply {
                    await handle(.confirm("I have your \(intent.subject) saved as \(existing.value). \(prompt)"),
                                 requestID: requestID, captureID: capture.id)
                } else {
                    await handle(reply, requestID: requestID, captureID: capture.id)
                }
            }
        } catch {
            guard isCurrent(requestID, session: session) else { return }
            engineCaption = "Rules · Personal memory unavailable"
            let answer = (error as? PersonalFactToolError)?.userMessage
                ?? (error as? PersonalMemoryError).flatMap {
                    if case .sourceCaptureMissing = $0 {
                        return PersonalFactToolError.unverifiedOrigin.userMessage
                    }
                    return nil
                }
                ?? "I couldn't check your saved facts just now. Please try again."
            assistant = .personalAnswer(answer, source: nil)
            showIsland(LiveActivityContent.failureStatus)
            recordExchange(user: capture.shipped, reply: answer,
                           requestID: requestID, session: session)
            await recordTurn(
                .personalFactAnswer(
                    key: intent.key,
                    revision: nil,
                    sourceTurn: nil
                ),
                captureID: capture.id,
                requestID: requestID,
                session: session
            )
            guard isCurrent(requestID, session: session) else { return }
            await finishTurn(requestID: requestID)
        }
    }

    /// Conversation is a value type; copy, update across the suspension, then store back.
    private func hear(_ text: String, requestID: UUID) async -> Conversation.Reply? {
        guard responseID == requestID, !Task.isCancelled else { return nil }
        var talk = conversation
        let reply = await talk.hear(text, context: calendar, now: .now)
        guard responseID == requestID, !Task.isCancelled else { return nil }
        conversation = talk
        return reply
    }

    private func handle(_ reply: Conversation.Reply, requestID: UUID, userText: String? = nil,
                        captureID: UUID? = nil) async {
        let session = actionSession
        guard isCurrent(requestID, session: session) else { return }
        let personalWrite = conversation.plan.allSatisfy {
            $0.tool == ToolName.remember || $0.tool == ToolName.forget
        }
        switch reply {
        case .ask(let prompt), .confirm(let prompt):
            let canConfirm = conversation.waiting == .confirm
            assistant = .proposed(conversation.plan, prompt: prompt, canConfirm: canConfirm)
            if personalWrite {
                if let call = conversation.plan.first {
                    let metadata = await personalFactReceipt(
                        for: call, requestID: requestID, session: session
                    )
                    guard isCurrent(requestID, session: session) else { return }
                    if let captureID, let metadata {
                        await recordTurn(
                            .personalFactQuestion(
                                key: metadata.key,
                                revision: metadata.revision,
                                sourceTurn: metadata.sourceTurn
                            ),
                            captureID: captureID,
                            requestID: requestID,
                            session: session
                        )
                    } else {
                        notice = "Piko showed the result, but could not save this conversation turn."
                    }
                } else {
                    notice = "Piko showed the result, but could not save this conversation turn."
                }
                guard isCurrent(requestID, session: session) else { return }
            } else {
                recordExchange(user: userText ?? actionRequest ?? "", reply: prompt,
                               requestID: requestID, session: session)
                if let captureID {
                    await recordTurn(.question(prompt), captureID: captureID,
                                     requestID: requestID, session: session)
                    guard isCurrent(requestID, session: session) else { return }
                }
            }
            await speak(prompt)
            // The user may have tapped Do it or Discard while Piko was speaking.
            guard isCurrent(requestID, session: session),
                  case .proposed = assistant, conversation.isWaiting else { return }
            await listen(followUp: true, requestID: requestID)
        case .run(let ack):
            await execute(conversation.plan, ack: ack, requestID: requestID,
                          userText: userText ?? actionRequest ?? "",
                          captureID: captureID ?? actionCaptureID)
        case .cancelled(let message):
            assistant = nil
            notice = message
            if !personalWrite {
                recordExchange(user: userText ?? actionRequest ?? "", reply: message,
                               requestID: requestID, session: session)
            }
            if let captureID {
                let persisted = await recordTurn(
                    .cancellation(message), captureID: captureID,
                    requestID: requestID, session: session
                )
                guard isCurrent(requestID, session: session) else { return }
                if !persisted {
                    notice = "\(message) Piko could not save this conversation turn."
                }
            }
            conversation = Conversation()
            actionRequest = nil
            actionSession = nil
            actionCaptureID = nil
            await speak(message)
            guard responseID == requestID, !Task.isCancelled else { return }
            await listen(followUp: true, requestID: requestID)
        }
    }

    private static func cardAnswer(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".!?"))).lowercased()
    }

    private static func isCardYes(_ text: String) -> Bool {
        ["yes", "save", "save them", "yes please"].contains(cardAnswer(text))
    }

    private static func isCardNo(_ text: String) -> Bool {
        ["no", "no thanks", "cancel", "not now", "dismiss"].contains(cardAnswer(text))
    }

    func dismissProposalCard(_ id: UUID, invalidateTransition: Bool = true) {
        guard proposalCard?.id == id else { return }
        if invalidateTransition {
            responseTask?.cancel()
            cancelProposalWork()
            resetResponseID()
            responseTask = nil
            followUpPolicy.endVoiceTurn()
            usesVoiceFollowUp = false
            voiceSession.end()
        }
        proposalCard = nil
        if case .contextProposals = assistant { assistant = nil; engineCaption = nil }
    }

    private func cancelProposalWork() {
        proposalTask?.cancel()
        proposalTask = nil
        proposalTaskID = nil
    }

    private func trackProposalWork(_ operation: @escaping @MainActor () async -> Void) async {
        cancelProposalWork()
        let id = UUID()
        let task = Task { @MainActor in await operation() }
        proposalTaskID = id
        proposalTask = task
        let transition = responseTransition
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            transition.rotate()
        }
        if proposalTaskID == id {
            proposalTask = nil
            proposalTaskID = nil
        }
    }

    func saveProposalCard(_ id: UUID, voice: Bool = false, requestID: UUID? = nil,
                          captureID: UUID? = nil, userText: String? = nil) async {
        await trackProposalWork { [weak self] in
            await self?.performSaveProposalCard(
                id,
                voice: voice,
                requestID: requestID,
                captureID: captureID,
                userText: userText
            )
        }
    }

    private func performSaveProposalCard(
        _ id: UUID,
        voice: Bool,
        requestID: UUID?,
        captureID: UUID?,
        userText: String?
    ) async {
        guard let card = proposalCard, card.id == id else { return }
        let transitionID = requestID ?? responseID
        for item in card.items where item.status == .pending {
            await applyProposal(
                id, row: item.id, resolution: nil,
                requestID: requestID, captureID: captureID
            )
            if let requestID {
                guard isCurrent(requestID, session: card.session) else { return }
            } else {
                guard responseID == transitionID, !Task.isCancelled else { return }
            }
        }
        guard responseID == transitionID, !Task.isCancelled,
              let updated = proposalCard, updated.id == id else { return }
        let saved = updated.items.filter { $0.status == .saved }.count
        let failed = updated.items.filter { if case .failed = $0.status { return true }; return false }.count
        let changed = updated.items.filter { $0.status == .conflict || $0.changed }.count
        let message = [saved > 0 ? "Saved \(saved)." : nil,
                       failed > 0 ? "Could not save \(failed)." : nil,
                       changed > 0 ? "Review \(changed) changes on the card." : nil]
            .compactMap { $0 }.joined(separator: " ")
        if !updated.items.contains(where: { $0.status == .pending || $0.status == .conflict }) {
            dismissProposalCard(id, invalidateTransition: false)
            assistant = .answer(message)
            recordExchange(
                user: userText ?? updated.items.map { $0.proposal.sourceTurn.text }
                    .joined(separator: "\n"),
                reply: message,
                requestID: requestID ?? responseID,
                session: updated.session
            )
            let receiptCaptureID = captureID
                ?? updated.items.first?.proposal.sourceTurn.session
            if let receiptCaptureID {
                await recordTurn(
                    .answer(message),
                    captureID: receiptCaptureID,
                    requestID: requestID,
                    session: updated.session
                )
                if let requestID {
                    guard isCurrent(requestID, session: updated.session) else { return }
                } else {
                    guard responseID == transitionID, !Task.isCancelled else { return }
                }
            }
        }
        if voice {
            await speak(message)
            guard let requestID else { return }
            if isCurrent(requestID, session: updated.session) {
                await listen(followUp: true, requestID: requestID)
            } else {
                await finishTurn(requestID: requestID)
            }
        }
    }

    func saveProposal(_ id: UUID, row: UUID) async {
        await trackProposalWork { [weak self] in
            await self?.applyProposal(
                id, row: row, resolution: nil, requestID: nil, captureID: nil
            )
        }
    }

    func resolveProposal(_ id: UUID, row: UUID, decision: ContextOrganizer.Resolution) async {
        await trackProposalWork { [weak self] in
            await self?.applyProposal(
                id, row: row, resolution: decision, requestID: nil, captureID: nil
            )
        }
    }

    private func applyProposal(_ id: UUID, row: UUID,
                               resolution: ContextOrganizer.Resolution?,
                               requestID: UUID?, captureID: UUID?) async {
        guard let card = proposalCard, card.id == id,
              card.session == nil || card.session == voiceSession.owner || voiceSession.owner == nil,
              let item = card.items.first(where: { $0.id == row }),
              resolution != nil ? item.status == .conflict : item.status == .pending else { return }
        let transitionID = requestID ?? responseID
        if let requestID {
            guard isCurrent(requestID, session: card.session) else { return }
        }
        voiceSession.clearEvidence()
        let organizer = ContextOrganizer(memory: app.memory)
        var receipt: ToolOutcome?
        do {
            let outcome: ContextOrganizer.Outcome
            if let resolution {
                outcome = try await organizer.resolve(resolution, on: item.staged, observedLSN: item.observedLSN)
            } else {
                outcome = try await organizer.confirm(item.staged, observedLSN: item.observedLSN)
            }
            guard proposalCard?.id == id,
                  let index = proposalCard?.items.firstIndex(where: { $0.id == row }) else { return }
            if let requestID {
                guard isCurrent(requestID, session: card.session) else { return }
            } else {
                guard responseID == transitionID, !Task.isCancelled else { return }
            }
            switch outcome {
            case .saved, .unchanged:
                proposalCard?.items[index].status = .saved
                if case .saved = outcome {
                    receipt = ToolOutcome(
                        call: ToolCall(
                            id: item.id,
                            tool: "memory.fact.set",
                            text: item.proposal.key,
                            sourceCaptureID: item.proposal.sourceTurn.session
                        ),
                        status: .done("Saved context fact")
                    )
                    if companionPreferences.shouldPresentRoutine(.completion), isCompanionActive {
                        isCelebrating = true
                        celebrationTask?.cancel()
                        celebrationTask = Task { [weak self] in
                            guard let delay = self?.celebrationDelay else { return }
                            do { try await Task.sleep(for: delay) } catch { return }
                            self?.isCelebrating = false
                        }
                    }
                }
            case .conflict:
                await restageProposal(id, row: row, item: item)
                return
            }
        } catch PersonalMemoryError.factConflict {
            await restageProposal(id, row: row, item: item)
            return
        } catch {
            guard proposalCard?.id == id,
                  let index = proposalCard?.items.firstIndex(where: { $0.id == row }) else { return }
            guard responseID == transitionID, !Task.isCancelled else { return }
            proposalCard?.items[index].status = .failed("Could not save this fact. Try again later.")
        }
        if let proposalCard { assistant = .contextProposals(proposalCard) }
        if let receipt {
            let receiptCaptureID = captureID ?? item.proposal.sourceTurn.session
            await recordTurn(
                .tool(receipt),
                captureID: receiptCaptureID,
                requestID: requestID,
                session: card.session
            )
            if let requestID {
                guard isCurrent(requestID, session: card.session) else { return }
            } else {
                guard responseID == transitionID, !Task.isCancelled,
                      proposalCard?.id == id else { return }
            }
        }
    }

    private func restageProposal(_ id: UUID, row: UUID, item: ProposalCard.Item) async {
        do {
            let staged = try await ContextOrganizer(memory: app.memory).stage(item.proposal)
            guard proposalCard?.id == id,
                  let index = proposalCard?.items.firstIndex(where: { $0.id == row }) else { return }
            var updated = ProposalCard.Item(staged: staged, id: row)
            updated.changed = true
            proposalCard?.items[index] = updated
            if let proposalCard { assistant = .contextProposals(proposalCard) }
        } catch {
            guard proposalCard?.id == id,
                  let index = proposalCard?.items.firstIndex(where: { $0.id == row }) else { return }
            proposalCard?.items[index].status = .failed("This changed. Please ask again.")
            if let proposalCard { assistant = .contextProposals(proposalCard) }
        }
    }

    private var celebrationDelay: Duration? {
        #if DEBUG
        celebrationDuration
        #else
        .milliseconds(1600)
        #endif
    }

    /// Hands the request to the queued-ask path, so opening Piko re-runs it on Home. The Island says
    /// "Open to finish" until that queued ask expires. Nothing ran, so there is no outcome to record.
    private func holdForHome(_ request: String) {
        app.queueAskForHome(request)
        conversation = Conversation()
        actionRequest = nil
        actionHomeRequest = nil
        actionSession = nil
        actionCaptureID = nil
        assistant = nil
        engineCaption = nil
        app.showOffScreenTurn(LiveActivityContent.finishStatus)
    }

    private func execute(_ plan: [ToolCall], ack: String, requestID: UUID, userText: String,
                         captureID: UUID?) async {
        let session = actionSession
        guard isCurrent(requestID, session: session), plan == conversation.plan,
              plan.allSatisfy({ !conversation.requiresConfirmation($0) || conversation.isConfirmed($0) }) else {
            notice = "That action needs a fresh confirmation."
            return
        }
        // The user left while the turn was deciding: what needs the screen or a permission prompt
        // waits for Home, the way a Siri ask does. Background-capable steps still run.
        if !app.isOnScreen, let request = actionRequest,
           ToolGrants.backgroundRoute(for: plan, authorization: OffScreenAuthorization.current()) == .queueForHome {
            holdForHome(actionHomeRequest ?? request)
            return
        }
        let decided = conversation
        let receiptCaptureID = captureID ?? actionCaptureID
        let personalWrite = plan.allSatisfy {
            $0.tool == ToolName.remember || $0.tool == ToolName.forget
        }
        if personalWrite {
            voiceSession.clearEvidence()
            clarification = nil
        }
        isExecutingTools = true
        defer { isExecutingTools = false }
        assistant = .thinking
        // Exactly the steps of this plan the user confirmed or lets Piko do without asking.
        let outcomes = await app.harness.run(plan, approve: { decided.isApproved($0) })
        guard isCurrent(requestID, session: session) else { return }
        if !personalWrite, outcomes.contains(where: {
            if case .done = $0.status { true } else { false }
        }) {
            app.dumpLog.record()
            weeklyDumps = app.dumpLog.countLastSevenDays()
        }
        if !personalWrite {
            if let session, isCurrent(requestID, session: session) {
                voiceSession.appendOutcome(user: userText, outcomes: outcomes, owner: session)
            }
        }
        conversation = Conversation()
        actionRequest = nil
        actionSession = nil
        actionCaptureID = nil
        assistant = .done(outcomes)
        if let receiptCaptureID {
            for outcome in outcomes {
                if personalWrite,
                   let metadata = await personalFactReceipt(
                        for: outcome.call, requestID: requestID, session: session
                   ) {
                    await recordTurn(
                        .personalFactTool(
                            outcome,
                            key: metadata.key,
                            revision: metadata.revision,
                            sourceTurn: metadata.sourceTurn
                        ),
                        captureID: receiptCaptureID,
                        requestID: requestID,
                        session: session
                    )
                } else {
                    await recordTurn(
                        .tool(outcome),
                        captureID: receiptCaptureID,
                        requestID: requestID,
                        session: session
                    )
                }
                guard isCurrent(requestID, session: session) else { return }
            }
        } else {
            notice = "Piko showed the result, but could not save this conversation turn."
        }
        let allDone = !outcomes.isEmpty && outcomes.count == plan.count
            && outcomes.allSatisfy { if case .done = $0.status { true } else { false } }
        if allDone, companionPreferences.shouldPresentRoutine(.completion), isCompanionActive {
            isCelebrating = true
            celebrationTask?.cancel()
            celebrationTask = Task { [weak self] in
                guard let delay = self?.celebrationDelay else { return }
                do { try await Task.sleep(for: delay) } catch { return }
                self?.isCelebrating = false
            }
        }
        var talkedOver = false
        if !allDone || companionPreferences.shouldPresentRoutine(.completion) {
            let memoryOutcome: String? = plan.count == 1
                && (plan[0].tool == ToolName.remember || plan[0].tool == ToolName.forget)
                ? outcomes.first.flatMap { if case .done(let text) = $0.status { text } else { nil } }
                : nil
            talkedOver = await speak(allDone ? (memoryOutcome ?? (ack == "Saved." ? "Saved." : "Done."))
                                : "Some of that didn’t work. Have a look.")
        }
        guard isCurrent(requestID, session: session) else { return }
        isExecutingTools = false
        if allDone || talkedOver {
            await listen(followUp: true, requestID: requestID)
        } else {
            await finishTurn(requestID: requestID)
        }
    }

    /// "Do it" on the card — the same as saying yes.
    func runPlan() async {
        guard !isBusy, !isExecutingTools else {
            notice = "The current action is still finishing."
            return
        }
        guard case .proposed(let visible, _, true) = assistant,
              conversation.waiting == .confirm, visible == conversation.plan else {
            notice = "That action needs a fresh confirmation."
            return
        }
        isBusy = true
        defer { isBusy = false }
        let requestID = UUID()
        responseTask?.cancel()
        proposalTask?.cancel()
        setResponseID(requestID)
        followUpPolicy.endVoiceTurn()
        usesVoiceFollowUp = false
        voiceSession.end()
        if clarification?.session != nil { clarification = nil }
        actionSession = nil
        captureStartupTask?.cancel()
        let captureID = actionCaptureID
        let task = Task { [weak self] in
            guard let self else { return }
            await self.stopListeningQuietly()
            guard let reply = await self.hear("yes", requestID: requestID) else { return }
            await self.handle(reply, requestID: requestID, captureID: captureID)
        }
        responseTask = task
        let transition = responseTransition
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            transition.rotate()
        }
        if responseID == requestID { responseTask = nil }
    }

    func dismissAssistant(engaged: Bool = false) {
        // The photo was the answer. What was asked stays in History, not on Home.
        switch assistant {
        case .moments, .picture: text = ""
        default: break
        }
        let wasExecutingTools = isExecutingTools
        let completedActionWasVisible: Bool
        if case .done = assistant {
            completedActionWasVisible = true
        } else {
            completedActionWasVisible = false
        }
        if let assistant {
            switch assistant {
            case .answer, .personalAnswer, .moments, .picture, .done:
                recordAttention(engaged ? .engaged : .dismissed, for: .completion)
            default: break
            }
        }
        responseTask?.cancel()
        cancelProposalWork()
        resetResponseID()
        followUpPolicy.endVoiceTurn()
        usesVoiceFollowUp = false
        voiceSession.end()
        clarification = nil
        actionRequest = nil
        actionSession = nil
        actionCaptureID = nil
        captureStartupTask?.cancel()
        responseTask = nil
        celebrationTask?.cancel()
        isCelebrating = false
        speaker.stop()
        conversation = Conversation()
        proposalCard = nil
        if wasExecutingTools && completedActionWasVisible {
            // The external result crossed its completion boundary before cancellation.
        } else {
            assistant = nil
            engineCaption = nil
        }
        if wasExecutingTools {
            notice = "The approved action may finish after dismissal. Check its destination before retrying."
        }
        let cleanupID = responseID
        let captureID = captureStartupID
        Task {
            guard self.responseID == cleanupID, self.captureStartupID == captureID else { return }
            await stopListeningQuietly()
            guard self.responseID == cleanupID, self.captureStartupID == captureID else { return }
            await finishTurn(requestID: cleanupID)
        }
    }

    private func stopListeningQuietly() async {
        pauseWatch?.cancel()
        speaker.stop()
        guard app.session.currentPhase == .capturing else { return }
        discardNextResult = true
        await app.captureCoordinator.cancelCapture()
    }

    /// Ends the visible part of a turn: nothing left in the Dynamic Island or on the Lock Screen.
    private func finishTurn(requestID: UUID) async {
        guard responseID == requestID else { return }
        responseTransition.rotate()
        followUpPolicy.endVoiceTurn()
        if let session = voiceSession.owner {
            if clarification?.session == session { clarification = nil }
            if actionSession == session { actionSession = nil }
            if actionCaptureID != nil { actionCaptureID = nil }
            voiceSession.end()
        }
        pauseWatch?.cancel()
        isFollowUp = false
        await app.endTurnActivity()
    }

    func selectSkin(_ skin: Skin) {
        SkinSelection.apply(skin, via: app.channel)
        self.skin = skin
    }

    /// A running Live Activity keeps its colour; the next one starts in this one.
    func selectTint(_ tint: PikoTint) {
        TintSelection.apply(tint, via: app.channel)
        self.tint = tint
    }

    private func prepareSession() async throws {
        if app.session.currentPhase == .idle {
            try await app.armSession()
        }
    }

    func downloadSpeechAssets() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false; refresh() }
        do {
            try await app.prepareSpeech(allowDownload: true)
            needsSpeechDownload = false
            error = nil
            notice = "Speech is ready for offline use. Start a session when you are ready."
        } catch { present(error) }
    }

    private func present(_ failure: any Error) {
        needsMicrophoneSettings = (failure as? PikoError).map {
            if case .microphoneDenied = $0 { return true }
            return false
        } ?? false
        needsSpeechDownload = (failure as? PikoError).map {
            if case .speechAssetsMissing = $0 { return true }
            return false
        } ?? false
        error = PikoError.userMessage(for: failure)
    }
}

enum AssistantState: Equatable {
    case thinking
    case contextProposals(ProposalCard)
    case proposed([ToolCall], prompt: String, canConfirm: Bool)
    case answer(String)
    case clarifying(String)
    case personalAnswer(String, source: String?)
    case moments(MomentAnswer)
    case picture(LookedAtPicture)
    case done([ToolOutcome])
}

/// The work leads; a small Piko stays nearby without taking over the screen.
struct ArmView: View {
    @ObservedObject var model: HomeViewModel
    @State private var showSetup = false
    @State private var copiedText: String?
    @State private var typedRequest = ""
    @State private var showHistory = false
    @State private var isTypingOpen = false
    @FocusState private var isEditing: Bool
    @FocusState private var isTypingRequest: Bool
    @Environment(\.pikoTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHomeVisible = false

    /// The photo or video that fills the screen. Listening for more, or a problem, brings Piko back.
    private var shownMoment: MomentAnswer? {
        guard !isHearing, model.error == nil, case .moments(let answer) = model.assistant else { return nil }
        return answer
    }

    private var shownPicture: LookedAtPicture? {
        guard !isHearing, model.error == nil, case .picture(let picture) = model.assistant else { return nil }
        return picture
    }

    private var isHearing: Bool { model.phase == .capturing || model.phase == .tidying }

    /// Something to read or act on, so Piko steps back to make room.
    private var hasContent: Bool {
        isHearing || model.hasText || model.error != nil || (model.assistant != nil && model.assistant != .thinking)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.ground.ignoresSafeArea()
                if let shownMoment {
                    MomentStage(answer: shownMoment, onFace: { face in Task { await model.rememberFace(face) } }) {
                        Task { await model.tellMoreAboutMoment() }
                    }
                    .task(id: shownMoment) { await model.improveMoment(shownMoment) }
                    .transition(.opacity)
                } else if let shownPicture {
                    LookStage(picture: shownPicture).transition(.opacity)
                } else {
                    stage.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: model.phase)
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: model.assistant)
            .safeAreaInset(edge: .bottom) { talkBar }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showHistory = true } label: { Label("Earlier", systemImage: "clock") }
                        .accessibilityIdentifier("home.earlier")
                }
                if shownMoment != nil || shownPicture != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { model.dismissAssistant() } label: { Label("Close", systemImage: "xmark") }
                            .accessibilityIdentifier("assistant.dismiss")
                    }
                } else {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { model.setQuietMode(!model.companionPreferences.quietMode) } label: {
                            Image(systemName: model.companionPreferences.quietMode ? "moon.fill" : "moon")
                        }
                        .accessibilityLabel(model.companionPreferences.quietMode ? "Turn Quiet mode off" : "Turn Quiet mode on")
                        .accessibilityIdentifier("companion.quiet")
                        Button { showSetup = true } label: { Image(systemName: "questionmark") }
                            .accessibilityLabel("How to use Piko")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    // Not while typing a request: it would sit right beside Send.
                    if isEditing {
                        Spacer()
                        Button("Done") { isEditing = false }
                    }
                }
            }
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .tint(theme.ink)
            .sheet(isPresented: $showSetup) { OnboardingView(isPresented: $showSetup) }
            .sheet(isPresented: $showHistory) { history }
            .onChange(of: model.text) { _, _ in copiedText = nil }
            .onAppear {
                isHomeVisible = true
                if scenePhase != .background {
                    model.prewarmDecisionModel()
                }
            }
            .onDisappear {
                isHomeVisible = false
                model.setCompanionActive(false)
            }
            .onChange(of: showSetup || showHistory) { _, covered in
                model.setCompanionActive(!covered && isHomeVisible && scenePhase == .active)
            }
        }
    }

    // MARK: The stage

    private var stage: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 20) {
                    #if DEBUG
                    if UserDefaults.standard.string(forKey: "PikoBenchmarkCaptureFixture") != nil {
                        Text("Developer fixture replay. Microphone input is discarded.")
                            .font(.caption)
                            .foregroundStyle(theme.ink2)
                    }
                    #endif
                    CompanionPet(model: model, isActive: !showSetup && !showHistory)
                        .frame(width: hasContent ? 120 : 232, height: hasContent ? 120 : 232)
                        .accessibilityIdentifier("companion.pet")
                    if let line = stageLine {
                        Text(line)
                            .font(.title.weight(.semibold))
                            .foregroundStyle(theme.ink)
                            .multilineTextAlignment(.center)
                            .contentTransition(.opacity)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !hasContent, model.assistant == nil { invitation }
                    if model.phase == .capturing {
                        VoiceWave(activity: model.activity, tint: theme.accent).frame(height: 44)
                    }
                    if model.assistant == .thinking {
                        Button("Cancel") { model.dismissAssistant() }
                            .buttonStyle(.pikoQuiet)
                            .disabled(model.isExecutingTools)
                            .accessibilityLabel("Cancel planning")
                            .accessibilityIdentifier("assistant.dismiss")
                    } else if !isHearing, let assistant = model.assistant {
                        assistantBubble(assistant)
                    }
                    if model.needsSpeechDownload {
                        Button("Download the speech pack") { Task { await model.downloadSpeechAssets() } }
                            .buttonStyle(.pikoQuiet)
                            .disabled(model.isBusy)
                    }
                    if model.hasText {
                        if model.canEdit { yourBubble } else {
                            Text(model.text)
                                .font(.title3)
                                .foregroundStyle(theme.ink2)
                                .multilineTextAlignment(.center)
                                .accessibilityIdentifier("home.transcript")
                        }
                    }
                    if let error = model.error { errorBubble(error) }
                    if let notice = model.notice {
                        Text(notice)
                            .font(.subheadline)
                            .foregroundStyle(theme.ink2)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: hasContent ? .top : .center)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { drag in
                // With nothing to scroll, swiping up brings back what was asked before.
                guard !hasContent, drag.translation.height < -70,
                      abs(drag.translation.width) < -drag.translation.height / 2 else { return }
                showHistory = true
            })
        }
    }

    private var stageLine: String? {
        if model.phase == .capturing { return "I’m listening." }
        if model.phase == .tidying { return "Thinking it over…" }
        if model.assistant == .thinking { return "Sorting that out…" }
        return hasContent ? nil : "What’s on your mind?"
    }

    @ViewBuilder
    private var invitation: some View {
        if let greeting = model.greeting {
            HStack(spacing: 8) {
                Text(greeting)
                    .font(.body)
                    .foregroundStyle(theme.ink2)
                    .multilineTextAlignment(.center)
                Button { model.dismissGreeting() } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(theme.ink2)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Dismiss Piko's greeting")
                .accessibilityIdentifier("companion.dismissGreeting")
            }
            .accessibilityIdentifier("companion.greeting")
        } else {
            Text("Find a photo, set a reminder, or ask about something you told me.")
                .font(.body)
                .foregroundStyle(theme.ink2)
                .multilineTextAlignment(.center)
        }
    }

    private var history: some View {
        NavigationStack {
            HistoryView(app: model.app)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { showHistory = false } }
                }
        }
        .pikoThemed(model.skin)
    }

    // MARK: You speak

    private var yourBubble: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("You said")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.ink2)

            TextEditor(text: $model.text)
                .font(.title3)
                .foregroundStyle(theme.ink)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 72, maxHeight: 180)
                .focused($isEditing)
                .accessibilityLabel("Dictation text")
                .accessibilityIdentifier("home.transcript")

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = model.text
                    copiedText = model.text
                } label: {
                    Label(copiedText == model.text ? "Copied" : "Copy",
                          systemImage: copiedText == model.text ? "checkmark" : "doc.on.doc")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.pikoQuiet)
                ShareLink(item: model.text) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.pikoQuiet)
                Spacer(minLength: 0)
                Button {
                    model.text = ""
                    isEditing = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.ink2)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Clear text from Home")
            }
        }
        .bubble(from: .you, fill: theme.wash)
    }

    // MARK: Piko answers

    @ViewBuilder
    private func assistantBubble(_ state: AssistantState) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Piko").font(.caption.weight(.semibold)).foregroundStyle(theme.ink2)
                    Spacer()
                    Button { model.dismissAssistant() } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(theme.ink2)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(model.isExecutingTools)
                    .accessibilityLabel("Dismiss Piko's response")
                    .accessibilityIdentifier("assistant.dismiss")
                }
                switch state {
                case .thinking, .moments, .picture: EmptyView()
                case .contextProposals(let card):
                    ContextProposalCard(card: card,
                        onSaveAll: { await model.saveProposalCard($0) },
                        onSave: { await model.saveProposal($0, row: $1) },
                        onResolve: { await model.resolveProposal($0, row: $1, decision: $2) },
                        onDismiss: { model.dismissProposalCard($0) })
                case .proposed(let plan, let prompt, let canConfirm):
                    Text(prompt)
                        .font(.headline)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(plan) { call in planRow(call) }
                    }
                    HStack(spacing: 10) {
                        if canConfirm {
                            Button { Task { await model.runPlan() } } label: {
                                Text("Do it").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.piko)
                            .disabled(model.isBusy || model.isExecutingTools)
                            .accessibilityIdentifier("assistant.save")
                        } else {
                            Label("Just say it", systemImage: "waveform")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(theme.ink2)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        Button("Not now") { model.dismissAssistant() }
                            .buttonStyle(.pikoQuiet)
                    }
                case .answer(let answer):
                    Text(answer)
                        .font(.body)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if answer == PhotoRecall.noAccess { PhotoSettingsButton() }
                    Button("Thanks, Piko") { model.dismissAssistant(engaged: true) }
                        .buttonStyle(.pikoQuiet)
                case .clarifying(let question):
                    Text(question)
                        .font(.headline)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Tell Piko the answer to continue.")
                        .font(.subheadline)
                        .foregroundStyle(theme.ink2)
                    Button("Not now") { model.dismissAssistant() }
                        .buttonStyle(.pikoQuiet)
                case .personalAnswer(let answer, let source):
                    Text(answer)
                        .font(.body)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if let source {
                        Text(source).font(.caption).foregroundStyle(theme.ink2)
                    }
                    Button("Thanks, Piko") { model.dismissAssistant(engaged: true) }
                        .buttonStyle(.pikoQuiet)
                case .done(let outcomes):
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(outcomes, id: \.call.id) { outcome in
                            switch outcome.status {
                            case .done(let message):
                                Label(message, systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(theme.ink)
                                    .labelIconTint(theme.accent)
                            case .skipped(let reason), .failed(let reason):
                                Label("\(outcome.call.text): \(reason)", systemImage: "exclamationmark.circle")
                                    .foregroundStyle(theme.ink2)
                            }
                        }
                    }
                    .font(.body)
                    Button("All good") { model.dismissAssistant(engaged: true) }
                        .buttonStyle(.pikoQuiet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .bubble(from: .piko, fill: theme.card)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.card")
    }

    private func planRow(_ call: ToolCall) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: AssistantTools.symbol(for: call.tool))
                .foregroundStyle(theme.accent)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(call.text).font(.body).foregroundStyle(theme.ink)
                if let when = call.when {
                    Text(when.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline)
                        .foregroundStyle(theme.ink2)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(call.tool): \(call.text)")
    }

    private func errorBubble(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message)
                .font(.body)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if model.needsMicrophoneSettings {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.piko)
                }
                Button("OK") { model.error = nil }
                    .buttonStyle(.pikoQuiet)
            }
        }
        .bubble(from: .piko, fill: theme.blush.opacity(0.18))
    }

    // MARK: The one thing to do

    private var talkBar: some View {
        VStack(spacing: 10) {
            if isTypingOpen { requestField } else {
                HStack(spacing: 10) {
                    talkButton
                    Button { isTypingOpen = true } label: {
                        Image(systemName: "keyboard")
                            .font(.title3)
                            .foregroundStyle(theme.ink)
                            .frame(width: 64, height: 64)
                            .background(theme.card, in: Circle())
                    }
                    .disabled(!model.canSubmitRequest)
                    .accessibilityLabel("Type to Piko")
                    .accessibilityIdentifier("home.type")
                }
            }
            Label("Heard and kept on this iPhone", systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(theme.ink2)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(theme.ground)
    }

    private var requestField: some View {
        HStack(spacing: 4) {
            Button {
                typedRequest = ""
                isTypingRequest = false
                isTypingOpen = false
            } label: {
                Image(systemName: "mic")
                    .font(.headline)
                    .foregroundStyle(theme.ink2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Talk instead")
            TextField("Ask Piko...", text: $typedRequest)
                .font(.body)
                .foregroundStyle(theme.ink)
                .submitLabel(.send)
                .focused($isTypingRequest)
                .onAppear { isTypingRequest = true }
                .onChange(of: isTypingRequest) { _, focused in
                    if focused { model.prewarmDecisionModel() } else { isTypingOpen = !typedRequest.isEmpty }
                }
                .disabled(!model.canSubmitRequest)
                .onSubmit { sendTypedRequest() }
                .accessibilityIdentifier("home.request")
            Button { sendTypedRequest() } label: {
                Image(systemName: "arrow.up")
                    .font(.headline)
                    .foregroundStyle(theme.onPiko)
                    .frame(width: 44, height: 44)
                    .background(theme.piko, in: Circle())
            }
            .disabled(!model.canSubmitRequest || typedRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Send request to Piko")
            .accessibilityIdentifier("home.send")
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(theme.card, in: Capsule())
    }

    private var talkButton: some View {
        Button {
            isEditing = false
            Task { await model.toggleCapture() }
        } label: {
            HStack(spacing: 12) {
                if model.isBusy || model.phase == .tidying {
                    ProgressView().tint(theme.onPiko)
                } else {
                    Image(systemName: model.phase == .capturing ? "stop.fill" : "mic.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(talkTitle)
            }
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(.piko)
        .disabled(model.isBusy || model.isExecutingTools || model.assistant == .thinking || model.phase == .tidying)
        .accessibilityIdentifier("home.dictate")
        .sensoryFeedback(.impact(weight: .medium), trigger: model.phase == .capturing)
    }

    private func sendTypedRequest() {
        let request = typedRequest
        isTypingRequest = false
        Task {
            _ = await model.submitTypedRequest(request) {
                typedRequest = ""
                isTypingOpen = false
            }
        }
    }

    private var talkTitle: String {
        switch model.phase {
        case .capturing: "I’m done"
        case .tidying: "Thinking…"
        case .armed, .idle: "Talk to Piko"
        }
    }
}

private struct CompanionPet: View {
    @ObservedObject var model: HomeViewModel
    let isActive: Bool

    var body: some View {
        CompanionFace(activity: model.petActivity, tint: model.tint,
                      isActive: model.isCompanionActive && isActive, onPat: model.patPiko)
    }
}

/// Who is speaking decides which top corner of a bubble is pinched toward them.
enum BubbleSide { case piko, you }

private struct Bubble: ViewModifier {
    let from: BubbleSide
    let fill: Color

    func body(content: Content) -> some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: UnevenRoundedRectangle(
                topLeadingRadius: from == .piko ? 6 : 26,
                bottomLeadingRadius: 26,
                bottomTrailingRadius: 26,
                topTrailingRadius: from == .you ? 6 : 26,
                style: .continuous))
            .padding(from == .you ? .leading : .trailing, 28)
    }
}

extension View {
    func bubble(from speaker: BubbleSide, fill: Color) -> some View {
        modifier(Bubble(from: speaker, fill: fill))
    }

    /// Tints only a Label's icon, keeping its title in the surrounding ink.
    func labelIconTint(_ color: Color) -> some View {
        labelStyle(TintedIconLabelStyle(tint: color))
    }
}

private struct TintedIconLabelStyle: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}
