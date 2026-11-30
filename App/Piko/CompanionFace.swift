import PikoKit
import PikoUI
import SwiftUI

/// Home's pat feedback and liveliness, apart from any view so it can be tested.
///
/// A pat shows Piko's done face for `patLength` while Piko is otherwise idle, and calls the
/// model's `patPiko`. Nothing happens while Home is off screen, and leaving the screen clears a pat.
@MainActor
@Observable
final class PikoPatState {
    static let defaultPatLength: Duration = .milliseconds(1_400)
    /// Waits out a pat. Injected so tests can end a pat on cue rather than by wall clock.
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private(set) var activity: PikoPetActivity = .idle
    private(set) var isActive = false
    private(set) var reduceMotion = false
    private(set) var isPatted = false
    @ObservationIgnored let patLength: Duration
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private var onPat: (@MainActor () -> Void)?
    /// The pending end of the current pat, if any. Internal so tests can await it.
    @ObservationIgnored private(set) var resetTask: Task<Void, Never>?
    @ObservationIgnored private var disposed = false

    #if DEBUG
    /// The face Home is showing, for the developer-only device check in `PlanProbe`.
    private(set) static weak var onScreen: PikoPatState?
    #endif

    init(patLength: Duration = PikoPatState.defaultPatLength,
         sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.patLength = patLength
        self.sleep = sleep
    }

    func configure(activity: PikoPetActivity, isActive: Bool, reduceMotion: Bool,
                   onPat: @escaping @MainActor () -> Void) {
        guard !disposed else { return }
        self.activity = activity
        self.reduceMotion = reduceMotion
        self.onPat = onPat
        if self.isActive != isActive { self.isActive = isActive }
        if !isActive { clearPat() }
        #if DEBUG
        if isActive {
            Self.onScreen = self
        } else if Self.onScreen === self {
            Self.onScreen = nil
        }
        #endif
    }

    /// A tap, or VoiceOver's default action. False, and nothing happens, while inactive.
    @discardableResult
    func pat() -> Bool {
        guard isActive, !disposed else { return false }
        isPatted = true
        resetTask?.cancel()
        let length = patLength
        let sleep = sleep
        resetTask = Task { @MainActor [weak self] in
            do {
                try await sleep(length)
            } catch {
                return
            }
            // A pat cleared by leaving Home, or replaced by a newer pat, must not end the next one.
            guard !Task.isCancelled else { return }
            self?.clearPat()
        }
        onPat?()
        return true
    }

    /// The view is gone for good.
    func shutdown() {
        disposed = true
        isActive = false
        onPat = nil
        clearPat()
        #if DEBUG
        if Self.onScreen === self { Self.onScreen = nil }
        #endif
    }

    func mood(blinking: Bool) -> PikoMood {
        PikoMood.home(activity, patted: isPatted, blinking: blinking && isAnimating)
    }

    /// Whether a tap or VoiceOver can pat Piko now. Drives the button's enabled state, so VoiceOver
    /// reads Piko as dimmed and its double-tap fails while Home is off screen.
    var canPat: Bool { isActive }

    /// Breathing and blinking run only while Home shows Piko and Reduce Motion is off.
    var isAnimating: Bool { isActive && !reduceMotion }

    var accessibilityValue: String {
        switch activity {
        case .idle: isPatted ? "Enjoying a pat" : "Quietly here"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .happy: "Happy"
        }
    }

    private func clearPat() {
        resetTask?.cancel()
        resetTask = nil
        if isPatted { isPatted = false }
    }
}

/// Piko on Home: the face in the user's colour, breathing gently and blinking every few seconds.
/// Tap to pat. With Reduce Motion, or while Home is off screen, Piko holds still.
///
/// A real `Button` carries the pat so its accessibility follows `.disabled`: while inactive the
/// element is "dimmed" (not enabled) and VoiceOver's default action fails rather than silently
/// succeeding, as the old UIKit surface's `accessibilityActivate()` returning false did.
struct CompanionFace: View {
    let activity: PikoPetActivity
    let tint: PikoTint
    let isActive: Bool
    let onPat: @MainActor () -> Void
    @State private var pat = PikoPatState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Inputs: Equatable {
        let activity: PikoPetActivity
        let isActive: Bool
        let reduceMotion: Bool
    }

    var body: some View {
        Button {
            pat.pat()
        } label: {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !pat.isAnimating)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                PikoFace(mood: pat.mood(blinking: PikoFaceRhythm.isBlinking(at: time)), tint: tint)
                    .scaleEffect(pat.isAnimating ? PikoFaceRhythm.breathScale(at: time) : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(FaceButtonStyle())
        .disabled(!pat.canPat)
        .accessibilityLabel("Piko")
        .accessibilityValue(pat.accessibilityValue)
        .accessibilityHint("Double-tap to pat Piko.")
        .onAppear { configure(isActive: isActive) }
        .onChange(of: Inputs(activity: activity, isActive: isActive, reduceMotion: reduceMotion)) { _, inputs in
            configure(isActive: inputs.isActive)
        }
        .onDisappear { configure(isActive: false) }
    }

    private func configure(isActive: Bool) {
        pat.configure(activity: activity, isActive: isActive, reduceMotion: reduceMotion, onPat: onPat)
    }
}

/// The face is its own feedback: no pressed or disabled dimming.
private struct FaceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
