import SwiftUI
import PikoKit
import PikoMemory

@main
struct PikoApp: App {
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var benchmarkStarted = false

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--piko-reconcile-development-history") else { return }
        guard arguments.contains("--keep-original-history-on-device") else {
            print("PIKO_HISTORY_RECOVERY_FAILED: explicit on-device backup confirmation required")
            return
        }
        do {
            switch try SQLiteMemory.reconcileDevelopmentHistory(path: AppComposition.historyURL()) {
            case .alreadyCurrent:
                print("PIKO_HISTORY_RECOVERY_ALREADY_CURRENT")
            case .reconciled:
                print("PIKO_HISTORY_RECOVERY_COMPLETE: original retained on device; history preservation verified")
            }
        } catch {
            print("PIKO_HISTORY_RECOVERY_FAILED: \(error)")
        }
    }
    #endif

    @ViewBuilder private var rootView: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--piko-unit-test-host")
            || Self.isUnisolatedLiveActivityProbe(in: ProcessInfo.processInfo.arguments) {
            Color.clear
        } else if UserDefaults.standard.bool(forKey: "PikoLopLab") {
            LopLab()
        } else {
            RootView()
        }
        #else
        RootView()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            rootView
                #if DEBUG
                .overlay(alignment: .top) {
                    if UserDefaults.standard.string(forKey: "PikoBenchmarkFixtureManifest") != nil
                        || UserDefaults.standard.string(forKey: "PikoBenchmarkFixture") != nil {
                        Text("Developer file benchmark. No microphone. Keep Piko in the foreground.")
                            .font(.caption)
                            .padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .padding(.top, 48)
                    }
                }
                #endif
                // The Island's "Open to confirm" (piko://confirm): land on Home, where the
                // pending read-back waits.
                .onOpenURL { url in
                    if url.isFileURL {
                        if case .success(let app) = AppComposition.shared { app.openPicture(at: url) }
                        return
                    }
                    guard url == AssistantIslandStatus.confirmURL else { return }
                    #if DEBUG
                    print("PIKO_ISLAND open_url=\(url.absoluteString)")
                    #endif
                    if case .success(let app) = AppComposition.shared { app.onConfirmRequested?() }
                }
        }
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                guard newPhase == .active else { return }
                #if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                guard !arguments.contains("--piko-unit-test-host") else { return }
                if Self.isUnisolatedLiveActivityProbe(in: arguments) {
                    guard !benchmarkStarted else { return }
                    benchmarkStarted = true
                    Self.emitLiveActivityProbeLine("PIKO_LIVE_ACTIVITY_PROBE_REFUSED reason=missing_ui_test_stub")
                    return
                }
                #endif
                if case .success(let app) = AppComposition.shared {
                    #if DEBUG
                    let defaults = UserDefaults.standard
                    if defaults.string(forKey: "PikoBenchmarkFixtureManifest") != nil
                        || defaults.string(forKey: "PikoBenchmarkFixture") != nil
                        || defaults.bool(forKey: "PikoBenchmarkPrepare") {
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                    }
                    if arguments.contains("-PikoIslandTaskProof") {
                        guard arguments.contains(Self.uiTestStubFlag) else {
                            Self.emitLiveActivityProbeLine("PIKO_ISLAND_REFUSED reason=missing_ui_test_stub")
                            return
                        }
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                        Task { await PlanProbe.islandTaskProof(app: app) }
                        return
                    }
                    if arguments.contains("-PikoLiveTaskProofPart2") {
                        guard arguments.contains(Self.uiTestStubFlag) else {
                            Self.emitLiveActivityProbeLine("PIKO_LIVE_TASK2_REFUSED reason=missing_ui_test_stub")
                            return
                        }
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                        Task { await PlanProbe.liveTaskProofPart2(app: app) }
                        return
                    }
                    if arguments.contains("-PikoLiveTaskProof") {
                        guard arguments.contains(Self.uiTestStubFlag) else {
                            Self.emitLiveActivityProbeLine("PIKO_LIVE_TASK_REFUSED reason=missing_ui_test_stub")
                            return
                        }
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                        Task { await PlanProbe.liveTaskProof(app: app) }
                        return
                    }
                    if let probe = defaults.string(forKey: "PikoDeciderProbe") {
                        guard arguments.contains(Self.uiTestStubFlag) else {
                            Self.emitLiveActivityProbeLine("PIKO_DECIDE_REFUSED reason=missing_ui_test_stub")
                            return
                        }
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                        Task { await PlanProbe.decide(probe, app: app) }
                        return
                    }
                    if let eval = defaults.string(forKey: "PikoPlanEval") {
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                        Task { await PlanProbe.evaluate(eval, app: app) }
                        return
                    }
                    if let probe = defaults.string(forKey: "PikoPlanProbe") {
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                        Task { await PlanProbe.run(probe, app: app) }
                        return
                    }
                    if let manifest = defaults.string(forKey: "PikoBenchmarkFixtureManifest") {
                        Task {
                            do {
                                let report = try await app.runBenchmarkManifest(manifest)
                                FileHandle.standardOutput.write(Data("PIKO_FIXTURE_RESULT: \(report)\n".utf8))
                            } catch {
                                FileHandle.standardOutput.write(Data(
                                    "PIKO_FIXTURE_FAILED: \(type(of: error)).\(error)\n".utf8))
                            }
                        }
                        return
                    }
                    if let fixture = UserDefaults.standard.string(forKey: "PikoBenchmarkFixture") {
                        Task {
                            do {
                                let report = try await app.runBenchmarkFixture(fixture)
                                FileHandle.standardOutput.write(Data("PIKO_FIXTURE_RESULT: \(report)\n".utf8))
                            } catch {
                                FileHandle.standardOutput.write(Data(
                                    "PIKO_FIXTURE_FAILED: \(type(of: error)).\(error)\n".utf8))
                            }
                        }
                        return
                    }
                    if UserDefaults.standard.bool(forKey: "PikoBenchmarkPrepare") {
                        Task {
                            do {
                                let engine = try await app.prepareBenchmarkSpeech()
                                FileHandle.standardOutput.write(Data(
                                    "PIKO_BENCHMARK_READY: \(engine); microphone not opened\n".utf8))
                            } catch {
                                let failure = (error as? PikoError) ?? .transcriptionFailed
                                app.captureCoordinator.onFailure?(failure)
                                FileHandle.standardOutput.write(Data(
                                    "PIKO_BENCHMARK_FAILED: \(type(of: error)).\(error)\n".utf8))
                            }
                        }
                        return
                    }
                    if let duration = Self.liveActivityProbeDuration(from: arguments) {
                        guard !benchmarkStarted else { return }
                        benchmarkStarted = true
                        Task {
                            await Self.runLiveActivityProbe(
                                controller: app.liveActivityController,
                                durationSeconds: duration
                            )
                        }
                        return
                    }
                    #endif
                    Task { await app.handlePendingCaptureRequest() }
                }
            }
    }

    #if DEBUG
    private static let liveActivityProbeFlag = "-PikoLiveActivityProbe"
    private static let uiTestStubFlag = "-PikoUITestStub"
    private static let liveActivityProbeDefaultSeconds: TimeInterval = 15
    private static let liveActivityProbeMinSeconds: TimeInterval = 1
    private static let liveActivityProbeMaxSeconds: TimeInterval = 120

    private static func isUnisolatedLiveActivityProbe(in arguments: [String]) -> Bool {
        arguments.contains(liveActivityProbeFlag) && !arguments.contains(uiTestStubFlag)
    }

    private static func liveActivityProbeDuration(from arguments: [String]) -> TimeInterval? {
        guard let flagIndex = arguments.firstIndex(of: liveActivityProbeFlag) else { return nil }
        let valueIndex = arguments.index(after: flagIndex)
        guard valueIndex < arguments.endIndex,
              let parsed = Double(arguments[valueIndex]),
              parsed.isFinite else {
            return liveActivityProbeDefaultSeconds
        }
        return min(max(parsed, liveActivityProbeMinSeconds), liveActivityProbeMaxSeconds)
    }

    private static func emitLiveActivityProbeLine(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    @MainActor
    private static func runLiveActivityProbe(
        controller: LiveActivityController,
        durationSeconds: TimeInterval
    ) async {
        await controller.start(skin: .cute)
        let activeAfterStart = controller.activeActivityCount()
        guard activeAfterStart > 0 else {
            emitLiveActivityProbeLine(
                "PIKO_LIVE_ACTIVITY_PROBE_FAILED reason=no_active_activity active_count=\(activeAfterStart)"
            )
            await controller.end()
            return
        }

        emitLiveActivityProbeLine(
            "PIKO_LIVE_ACTIVITY_PROBE_READY active_count=\(activeAfterStart) duration_seconds=\(Int(durationSeconds.rounded()))"
        )

        await controller.update(phase: .armed)
        emitLiveActivityProbeLine(
            "PIKO_LIVE_ACTIVITY_PROBE_STATE phase=armed active_count=\(controller.activeActivityCount())"
        )
        try? await Task.sleep(for: .milliseconds(300))

        await controller.update(phase: .capturing)
        emitLiveActivityProbeLine(
            "PIKO_LIVE_ACTIVITY_PROBE_STATE phase=capturing active_count=\(controller.activeActivityCount())"
        )
        try? await Task.sleep(for: .milliseconds(300))

        await controller.setTidying(true)
        emitLiveActivityProbeLine(
            "PIKO_LIVE_ACTIVITY_PROBE_STATE phase=tidying active_count=\(controller.activeActivityCount())"
        )
        try? await Task.sleep(for: .milliseconds(300))

        await controller.setTidying(false)
        await controller.update(phase: .armed)

        try? await Task.sleep(for: .seconds(durationSeconds))

        await controller.end()
        let activeAfterEnd = controller.activeActivityCount()
        if activeAfterEnd == 0 {
            emitLiveActivityProbeLine("PIKO_LIVE_ACTIVITY_PROBE_ENDED active_count=0")
        } else {
            emitLiveActivityProbeLine(
                "PIKO_LIVE_ACTIVITY_PROBE_FAILED reason=cleanup_incomplete active_count=\(activeAfterEnd)"
            )
        }
    }
    #endif
}
