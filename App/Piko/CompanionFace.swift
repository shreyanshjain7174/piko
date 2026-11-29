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

    private(set) var activity: PikoPetActivity = .idle
    private(set) var isActive = false
    private(set) var reduceMotion = false
    private(set) var isPatted = false
    @ObservationIgnored let patLength: Duration
    @ObservationIgnored private var onPat: (@MainActor () -> Void)?
    @ObservationIgnored private var resetTask: Task<Void, Never>?
    @ObservationIgnored private var disposed = false

    #if DEBUG
    /// The face Home is showing, for the developer-only device check in `PlanProbe`.
    private(set) static weak var onScreen: PikoPatState?
    #endif

    init(patLength: Duration = PikoPatState.defaultPatLength) {
        self.patLength = patLength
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
        resetTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: length)
            } catch {
                return
            }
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
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !pat.isAnimating)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            PikoFace(mood: pat.mood(blinking: PikoFaceRhythm.isBlinking(at: time)), tint: tint)
                .scaleEffect(pat.isAnimating ? PikoFaceRhythm.breathScale(at: time) : 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { pat.pat() }
        .accessibilityElement()
        .accessibilityLabel("Piko")
        .accessibilityValue(pat.accessibilityValue)
        .accessibilityHint("Double-tap to pat Piko.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { pat.pat() }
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
