import SwiftUI
import UIKit
import PikoKit
import PikoUI

struct RootView: View {
    var body: some View {
        switch AppComposition.shared {
        case .success(let app):
            PikoRootContent(app: app)
        case .failure(let error):
            ContentUnavailableView {
                Label("Piko could not start", systemImage: "exclamationmark.triangle")
            } description: {
                Text((error as? PikoError)?.userMessage
                     ?? PikoError.storageUnavailable.userMessage)
            }
            .onAppear { print("Piko startup failed: \(error)") }
        }
    }
}

private struct PikoRootContent: View {
    let app: AppComposition
    @State private var selection: Screen = .home
    @StateObject private var model: HomeViewModel
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppComposition) {
        self.app = app
        _model = StateObject(wrappedValue: HomeViewModel(app: app))
    }

    enum Screen: Hashable {
        case home, filed, settings
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "house", value: .home) {
                ArmView(model: model)
            }
            Tab("Filed", systemImage: "tray.full", value: .filed) {
                NavigationStack { FiledView(app: app) }
            }
            Tab("Settings", systemImage: "slider.horizontal.3", value: .settings) {
                SettingsView(model: model, memory: app.memory, photos: app.photos)
            }
        }
        .pikoThemed(model.skin)
        .environment(\.pikoTint, model.tint)
        .task(id: scenePhase) {
            model.setCompanionActive(scenePhase == .active && selection == .home)
            guard scenePhase == .active else { app.photos.pause(); return }
            app.photos.catchUp()
            model.prewarmDecisionModel()
            try? await app.resumeAlwaysListening()
            await model.observe()
        }
        .onChange(of: selection) { _, screen in
            model.refresh()
            model.setCompanionActive(scenePhase == .active && screen == .home)
        }
        .onChange(of: model.canSubmitRequest) { _, canSubmit in
            // A queued ask that arrived while Home was busy runs once Home is free.
            if canSubmit { Task { await app.handlePendingAsk() } }
        }
        .onAppear {
            let homeTab = $selection
            app.onTalkRequested = { [weak model] in
                homeTab.wrappedValue = .home
                await model?.talk()
            }
            app.onConfirmRequested = { homeTab.wrappedValue = .home }
            app.onPictureOpened = { [weak model] in
                homeTab.wrappedValue = .home
                model?.showOpenedPicture()
            }
            model.showOpenedPicture()   // One that launched Piko came before this was set.
            app.onAskRequested = { [weak model] text, accepted in
                // Busy: leave the ask queued; the canSubmitRequest change above retries it.
                guard let model, model.canSubmitRequest else { return }
                homeTab.wrappedValue = .home
                _ = await model.submitTypedRequest(text, accepted: accepted)
            }
            Task { await app.handlePendingAsk() }
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: HomeViewModel
    private static let version = ["CFBundleShortVersionString", "CFBundleVersion"]
        .compactMap { Bundle.main.object(forInfoDictionaryKey: $0) as? String }.joined(separator: " build ")
    let memory: any Memory
    let photos: PhotoRecall
    @State private var showSetup = false
    @State private var showResetLearning = false
    @Environment(\.pikoTheme) private var theme
    @AppStorage(KeyboardPreferences.autoListenKey, store: UserDefaults(suiteName: AppGroup.identifier))
    private var autoListen = true
    @AppStorage(AlwaysListening.key) private var alwaysListens = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        PersonalMemoryView(memory: memory)
                    } label: {
                        Label("What Piko knows", systemImage: "brain.head.profile")
                    }
                    NavigationLink {
                        PhotoPeopleView(photos: photos)
                    } label: {
                        Label("People in your photos", systemImage: "person.2")
                    }
                } header: {
                    Text("Personal memory")
                } footer: {
                    Text("Inspect and forget facts you explicitly asked Piko to remember. This does not reset your dictation history.")
                }

                Section {
                    Picker("Personality", selection: Binding(
                        get: { model.companionPreferences.personality },
                        set: { model.setPersonality($0) }
                    )) {
                        ForEach(PikoPersonality.allCases, id: \.self) { personality in
                            Text(personality.displayName).tag(personality)
                        }
                    }
                    Toggle("Quiet mode", isOn: Binding(
                        get: { model.companionPreferences.quietMode },
                        set: { model.setQuietMode($0) }
                    ))
                    Toggle("Spoken replies", isOn: Binding(
                        get: { model.spokenRepliesEnabled },
                        set: { model.setSpokenReplies($0) }
                    ))
                    LabeledContent("Greeting feedback",
                                   value: "\(model.companionPreferences.greetings.engagedCount) accepted / \(model.companionPreferences.greetings.dismissedCount) dismissed")
                    LabeledContent("Result feedback",
                                   value: "\(model.companionPreferences.completions.engagedCount) accepted / \(model.companionPreferences.completions.dismissedCount) dismissed")
                    if let message = model.companionPreferenceError {
                        Text(message).font(.footnote).foregroundStyle(theme.ink2)
                    }
                    Button(model.companionPreferenceError == nil ? "Reset learned attention" : "Reset damaged companion preferences") {
                        showResetLearning = true
                    }
                        .accessibilityIdentifier("companion.resetLearning")
                } header: {
                    Text("Your quiet sidekick")
                } footer: {
                    Text("Piko keeps the last 8 explicit responses to greetings and results on this iPhone. Repeated dismissals quiet routine nudges. Results, approvals and errors stay visible. Piko does not watch other apps or guess your mood.")
                }

                Section {
                    ForEach(ToolGrants.grantable, id: \.self) { tool in
                        Toggle(ToolGrants.label(for: tool), isOn: Binding(
                            get: { model.toolGrants.allows(tool) },
                            set: { model.setToolGrant(tool, allowed: $0) }
                        ))
                    }
                } header: {
                    Text("Let Piko do without asking")
                } footer: {
                    Text("Turned off, Piko asks first. Messages and emails still wait for your Send. Changes to what Piko remembers about you always ask.")
                }

                Section {
                    SkinPicker(selection: model.skin) { model.selectSkin($0) }
                        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
                } header: {
                    Text("Pick your Piko")
                } footer: {
                    Text("Piko’s look colours the whole app and the Piko keyboard.")
                }

                Section {
                    TintPicker(selection: model.tint) { model.selectTint($0) }
                        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                } header: {
                    Text("Piko colour")
                } footer: {
                    Text("The colour of Piko’s coat on Home, in the Dynamic Island and on the Lock Screen. A Live Activity already showing keeps its colour until the next one starts.")
                }

                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(model.weeklyDumps)")
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .foregroundStyle(theme.ink)
                            .contentTransition(.numericText())
                        Text(model.weeklyDumps == 1 ? "brain-dump in the last 7 days" : "brain-dumps in the last 7 days")
                            .foregroundStyle(theme.ink2)
                    }
                } header: {
                    Text("Your week")
                } footer: {
                    Text("Talk to Piko from anywhere: add Talk to Piko to the Action Button (Settings › Action Button › Shortcut) or to Control Center.")
                }

                Section {
                    Button { showSetup = true } label: {
                        Label("Set up the Piko keyboard", systemImage: "keyboard")
                    }
                    Toggle("Listen when the Piko keyboard opens", isOn: $autoListen)
                } header: {
                    Text("Type into other apps")
                }

                Section {
                    Toggle("Always listen for “Hey Piko”", isOn: Binding(
                        get: { alwaysListens },
                        set: { on in Task { await model.setAlwaysListening(on) } }))
                    if let error = model.error { Text(error).foregroundStyle(.red) }
                    DisclosureGroup("Use “Hey Piko” when Piko is closed") {
                        Text("1. Open Settings › Accessibility › Vocal Shortcuts and tap Set Up or Add Action.\n2. Choose Talk to Piko.\n3. Type Hey Piko, then say it when asked.")
                            .foregroundStyle(theme.ink2)
                    }
                } header: {
                    Text("Hey Piko")
                } footer: {
                    Text("Piko listens for its name on this iPhone and forgets everything else it hears. The orange microphone dot stays on, and the battery drains faster. A phone call or Low Power Mode stops it until you open Piko again.")
                }

                Section {
                    LabeledContent("Microphone", value: model.microphonePermission)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("App permissions", systemImage: "arrow.up.forward.app")
                    }
                } header: {
                    Text("Permissions")
                } footer: {
                    Text(alwaysListens
                         ? "While Piko is ready, the microphone stays active and idle audio is discarded."
                         : "While Piko is ready, the microphone stays active and idle audio is discarded. Piko switches itself off after 5 quiet minutes.")
                }

                Section {
                    Label("Listening and sorting happen on this iPhone", systemImage: "iphone")
                    Label("No account. No cloud.", systemImage: "lock.fill")
                } header: {
                    Text("Private by design")
                } footer: {
                    Text("Copying or sharing text is always your choice. You can delete individual dictations from History.")
                }

                Section {
                    LabeledContent("Version", value: Self.version)
                    #if DEBUG
                    LabeledContent("Talking over", value: model.app.alwaysListening.lastTalkOver)
                    #endif
                }

                if model.sessionActive {
                    Section {
                        Button(role: .destructive) {
                            Task { await model.endSession() }
                        } label: {
                            Label("End voice session", systemImage: "power")
                        }
                        .disabled(model.isBusy || model.phase == .tidying)
                    }
                }
            }
            .pikoForm()
            .navigationTitle("Settings")
            .sheet(isPresented: $showSetup) { OnboardingView(isPresented: $showSetup) }
            .alert(model.companionPreferenceError == nil ? "Reset Piko's learned attention?" : "Reset Piko's companion preferences?",
                   isPresented: $showResetLearning) {
                Button(model.companionPreferenceError == nil ? "Reset patterns" : "Reset preferences", role: .destructive) {
                    model.resetCompanionLearning()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(model.companionPreferenceError == nil
                     ? "This clears only companion feedback. Your personality, quiet choice and history stay unchanged."
                     : "This replaces unreadable companion preferences with the choices currently shown. Your history and keyboard settings are unchanged.")
            }
        }
    }
}

/// Four Pikos side by side; the chosen one sits on Piko's own colour. Choosing repaints the app.
private struct SkinPicker: View {
    let selection: Skin
    let onSelect: (Skin) -> Void
    @Environment(\.pikoTheme) private var theme
    @Environment(\.pikoTint) private var tint

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Skin.allCases, id: \.self) { skin in
                let chosen = skin == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.35)) { onSelect(skin) }
                } label: {
                    VStack(spacing: 8) {
                        PikoFace(mood: chosen ? .done : .rest, tint: tint)
                            .frame(height: 58)
                        Text(skin.displayName)
                            .font(.subheadline.weight(chosen ? .bold : .medium))
                            .foregroundStyle(chosen ? theme.onPiko : theme.ink2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(chosen ? theme.piko : theme.cardRaised,
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(skin.displayName): \(skin.tagline)")
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// Piko's coat colour: four round swatches with their names. Cloud blue is the default.
private struct TintPicker: View {
    let selection: PikoTint
    let onSelect: (PikoTint) -> Void
    @Environment(\.pikoTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(PikoTint.allCases, id: \.self) { tint in
                let chosen = tint == selection
                Button {
                    onSelect(tint)
                } label: {
                    VStack(spacing: 8) {
                        Circle()
                            .fill(tint.faceFill)
                            .overlay(Circle().strokeBorder(theme.ink3.opacity(0.5), lineWidth: 1))
                            .frame(width: 36, height: 36)
                            .padding(4)
                            .overlay(Circle().strokeBorder(chosen ? theme.accent : .clear, lineWidth: 2.5))
                        Text(tint.displayName)
                            .font(.footnote.weight(chosen ? .bold : .medium))
                            .foregroundStyle(chosen ? theme.ink : theme.ink2)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tint.displayName)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("settings.tint.\(tint.rawValue)")
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

extension View {
    /// A grouped Form or List set in the skin's room instead of system grey.
    func pikoForm() -> some View {
        modifier(PikoFormStyle())
    }
}

private struct PikoFormStyle: ViewModifier {
    @Environment(\.pikoTheme) private var theme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(theme.ground)
            .toolbarBackground(theme.ground, for: .navigationBar)
    }
}
