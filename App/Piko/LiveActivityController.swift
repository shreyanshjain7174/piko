import Foundation

#if os(iOS)
@preconcurrency import ActivityKit
import PikoKit

/// The only ActivityKit importer in the codebase. Owns the `Activity<PikoAttributes>` lifecycle;
/// every displayed phase is routed through `LiveActivityContent.effectivePhase(...)` so `.tidying`
/// (which `SessionPhase` itself never emits) can actually reach the Lock Screen.
@MainActor
public final class LiveActivityController {
    private var activity: Activity<PikoAttributes>?
    private var currentWords: Int = 0
    private var currentPhase: SessionPhase = .idle
    private var isTidyingOverride: Bool = false
    private var beat = 0
    /// The assistant turn shown alongside Piko's face; nil while only the session shows.
    private var assistant: AssistantIslandStatus?
    /// Bumped whenever a newer turn starts, so a finished turn's delayed clear can tell it is stale.
    private var assistantTurn = 0
    private var assistantClear: Task<Void, Never>?
    /// Steps Piko through blinks and glances while the session runs. The armed audio session keeps
    /// the app alive in the background, so these local updates keep coming with the app closed.
    private var heartbeat: Task<Void, Never>?
    private var endingActivityIDs: Set<String> = []

    public init() {}

    /// Adopts an already-running Activity (process relaunched mid-session) instead of
    /// requesting a duplicate — 07-RESEARCH.md Pattern 2.
    /// Returns whether an Activity is showing, so an AudioRecordingIntent can refuse to record
    /// without one (the system stops a recording that has no Live Activity).
    @discardableResult
    public func start(skin: Skin, tint: PikoTint = .white) async -> Bool {
        defer {
            currentPhase = .armed
            currentWords = 0
            newAssistantTurn()
        }

        if let activity, activity.activityState == .active, !endingActivityIDs.contains(activity.id) { return true }
        activity = nil
        if let existing = Activity<PikoAttributes>.activities.first(where: {
            $0.activityState == .active && !endingActivityIDs.contains($0.id)
        }) {
            activity = existing
            startHeartbeat()
            return true
        }

        let attributes = PikoAttributes(skin: skin, tint: tint)
        let initialState = PikoAttributes.ContentState(
            phase: .armed,
            words: 0,
            levels: LiveActivityContent.placeholderLevels()
        )
        let content = ActivityContent(state: initialState, staleDate: Date().addingTimeInterval(10 * 60))

        // A failed request must not throw out of start(skin:tint:) — arming the mic must succeed
        // regardless of whether the supplementary Live Activity could be created.
        do {
            activity = try Activity<PikoAttributes>.request(attributes: attributes, content: content, pushType: nil)
            startHeartbeat()
            return true
        } catch {
            print("LiveActivityController: Live Activity unavailable (\(type(of: error)))")
            return false
        }
    }

    /// Every `session.phase` emission reaches here; `.idle` ends the Activity instead of updating it.
    public func update(phase: SessionPhase) async {
        if phase != currentPhase { beat = 0 }   // each phase opens on its resting face
        // A new capture starts a new turn: drop the last turn's "done" or "needs you".
        if phase == .capturing { newAssistantTurn() }
        currentPhase = phase
        if LiveActivityContent.shouldEndActivity(for: phase) {
            isTidyingOverride = false
            await end()
            return
        }
        await refreshContent()
    }

    /// Wired to `CaptureCoordinator.onTidyingChange`. No-ops once the Activity has already
    /// ended so a late-arriving call can never resurrect it.
    public func setTidying(_ tidying: Bool) async {
        if tidying != isTidyingOverride { beat = 0 }
        isTidyingOverride = tidying
        guard currentPhase != .idle else { return }
        await refreshContent()
    }

    /// Wired to draft arrival; recomputes the live word count.
    public func updateWords(from text: String) async {
        let words = LiveActivityContent.wordCount(in: text)
        guard words != currentWords else { return }
        currentWords = words
        await refreshContent()
    }

    /// Shows (or clears, with nil) the assistant turn: thinking, needs you, done or failed.
    /// No-ops once the Activity has ended so a late result can never resurrect it.
    public func setAssistant(_ status: AssistantIslandStatus?) async {
        guard applyAssistant(status), activity != nil else { return }
        await refreshContent()
    }

    /// A real assistant turn's status, callable from synchronous code (a `didSet`, an intent).
    /// Thinking opens a new turn. Done and failed clear themselves after
    /// `LiveActivityContent.assistantClearDelay` unless a newer turn has started by then; a
    /// needs-you `queuedForHome` clears the same way when its queued ask expires.
    /// Only touches an Activity that is already running; never starts one.
    public func showAssistantTurn(_ status: AssistantIslandStatus?, queuedForHome: Bool = false) {
        guard activity != nil || status == nil else { return }
        if status == nil || status?.kind == .thinking { assistantTurn &+= 1 }
        assistantClear?.cancel()
        assistantClear = nil
        if let status, let delay = LiveActivityContent.clearDelay(for: status.kind, queuedForHome: queuedForHome) {
            let turn = assistantTurn
            assistantClear = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.assistantTurn == turn, self.assistant == status else { return }
                await self.setAssistant(nil)
            }
        }
        guard applyAssistant(status), activity != nil else { return }
        Task { await self.refreshContent() }
    }

    /// Once Piko is open, "Open to confirm" has done its job; whatever still waits shows in the app.
    public func clearNeedsConfirm() {
        guard assistant?.kind == .needsConfirm else { return }
        showAssistantTurn(nil)
    }

    /// Whether any Piko Activity is running, including one adopted from an earlier launch.
    public var hasRunningActivity: Bool {
        Activity<PikoAttributes>.activities.contains {
            $0.activityState == .active && !endingActivityIDs.contains($0.id)
        }
    }

    /// Stores the status; returns false when nothing changed.
    private func applyAssistant(_ status: AssistantIslandStatus?) -> Bool {
        guard status != assistant else { return false }
        if status?.kind != assistant?.kind { beat = 0 }
        assistant = status
        return true
    }

    /// A new turn (capture, start or end) invalidates a pending clear of the last one.
    private func newAssistantTurn() {
        assistantTurn &+= 1
        assistantClear?.cancel()
        assistantClear = nil
        assistant = nil
    }

    #if DEBUG
    public func activeActivityCount() -> Int {
        Activity<PikoAttributes>.activities.filter { $0.activityState == .active }.count
    }
    #endif

    public func end() async {
        heartbeat?.cancel()
        heartbeat = nil
        newAssistantTurn()
        let ending = Activity<PikoAttributes>.activities.filter { !endingActivityIDs.contains($0.id) }
        endingActivityIDs.formUnion(ending.map(\.id))
        activity = nil
        // Also end activities adopted from an earlier launch, so nothing is left behind.
        for running in ending {
            // Immediate: a finished request should leave nothing behind on the Lock Screen.
            await running.end(nil, dismissalPolicy: .immediate)
            endingActivityIDs.remove(running.id)
        }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                let phase = self.map {
                    LiveActivityContent.effectivePhase(sessionPhase: $0.currentPhase, isTidying: $0.isTidyingOverride)
                } ?? .idle
                // An idle phase still waits a moment: start() sets .armed only as it returns.
                try? await Task.sleep(for: LiveActivityContent.beatInterval(for: phase) ?? .seconds(1))
                guard let self, !Task.isCancelled, self.activity != nil else { return }
                guard LiveActivityContent.beatInterval(for: phase) != nil else { continue }
                self.beat &+= 1
                await self.refreshContent()
            }
        }
    }

    private func refreshContent() async {
        let state = PikoAttributes.ContentState(
            phase: LiveActivityContent.effectivePhase(sessionPhase: currentPhase, isTidying: isTidyingOverride),
            words: currentWords,
            levels: LiveActivityContent.placeholderLevels(),
            beat: beat,
            assistant: assistant
        )
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(10 * 60))
        if let activity {
            await activity.update(content)
        }
    }
}
#endif
