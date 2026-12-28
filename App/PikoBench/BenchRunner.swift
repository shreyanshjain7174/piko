import Darwin
import Foundation
import FoundationModels
import PikoBrain
import PikoKit
import UIKit

/// Which model a launch benchmarks, parsed from `-bench <provider>`.
enum BenchProvider: Equatable {
    case afm
    case afmAdvanced
    case mlx(String)
    case remote

    init?(argument: String) {
        switch argument {
        case "afm": self = .afm
        case "afm-advanced": self = .afmAdvanced
        case "remote": self = .remote
        case "mlx": self = .mlx(MLXBenchProvider.defaultName)
        default:
            guard argument.hasPrefix("mlx:") else { return nil }
            let name = String(argument.dropFirst("mlx:".count))
            self = .mlx(name.isEmpty ? MLXBenchProvider.defaultName : name)
        }
    }
}

struct BenchArguments: Equatable {
    var provider: BenchProvider?
    var rawProvider: String?
    var count: Int?

    /// `-bench <provider>` and optional `-benchCount N` (first N prompts only).
    init(_ arguments: [String]) {
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let next = arguments.index(after: index)
            let value = next < arguments.endIndex ? arguments[next] : nil
            switch arguments[index] {
            case "-bench":
                rawProvider = value
                provider = value.flatMap(BenchProvider.init(argument:))
            case "-benchCount":
                count = value.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            default:
                break
            }
            index = next
        }
    }
}

/// A provider ready to answer `ModelDecider` requests, or why it cannot.
enum BenchPreparation {
    case ready(label: String, generate: ModelDecider.Generate)
    case unavailable(label: String, reason: String)
}

/// Captures the latest draft (or error) so each prompt's raw model decision is logged.
private actor DraftCapture {
    private(set) var latest = ""
    func set(_ value: String) { latest = value }
}

@MainActor
enum BenchRunner {
    /// Spacing between model calls; AFM rate-limits bursts.
    static let callSpacing: Duration = .milliseconds(500)
    /// Discarded warm-up request; deliberately not one of the scored benchmark prompts.
    static let warmUpPrompt = DecisionBenchmark.Prompt(text: "What is the capital of France?", expected: .answer)

    static func run(status: BenchStatus) async {
        let arguments = BenchArguments(ProcessInfo.processInfo.arguments)
        let emit: (String) -> Void = { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
            status.append(line)
        }
        guard let provider = arguments.provider else {
            if let raw = arguments.rawProvider {
                emit("PIKO_BENCH_UNAVAILABLE label=\(String(reflecting: raw)) reason=\"unknown provider\"")
                emit("PIKO_BENCH_DONE label=\(String(reflecting: raw)) status=unavailable")
                finish()
            }
            status.append("Launch with -bench afm|afm-advanced|mlx:<name>|remote [-benchCount N]")
            return
        }
        // An auto-lock suspends the app mid-run (seen on device as a SIGKILL or a stalled remote run).
        UIApplication.shared.isIdleTimerDisabled = true

        let prompts = Array(DecisionBenchmark.prompts.prefix(arguments.count ?? DecisionBenchmark.prompts.count))
        emit("PIKO_BENCH_START provider=\(String(reflecting: arguments.rawProvider ?? "")) prompts=\(prompts.count) "
             + "tools=\(DecisionBenchmark.descriptors.count) footprint_mb=\(MemoryFootprint.currentMB())")

        let clock = ContinuousClock()
        let loadStart = clock.now
        let preparation = await prepare(provider, emit: emit)
        let prepareMs = milliseconds(clock.now - loadStart)

        switch preparation {
        case .unavailable(let label, let reason):
            emit("PIKO_BENCH_UNAVAILABLE label=\(String(reflecting: label)) reason=\(String(reflecting: reason))")
            emit("PIKO_BENCH_DONE label=\(String(reflecting: label)) status=unavailable load_ms=\(prepareMs)")
            finish()
        case .ready(let label, let generate):
            // Cold start belongs to load, not prompt 1: AFM loads lazily and MLX `preload()` skips the
            // Metal shader JIT. One discarded generation through the same closure pays both here.
            emit("PIKO_BENCH_BEGIN warmup prompt=\(String(reflecting: warmUpPrompt.text))")
            let warmUp: DecisionBenchmark.Record
            do {
                warmUp = try await DecisionBenchmark.evaluate(warmUpPrompt, fastPath: false, generate: generate)
            } catch {
                emit("PIKO_BENCH_ERROR label=\(String(reflecting: label)) error=\(String(reflecting: "\(error)"))")
                finish()
            }
            let loadMs = milliseconds(clock.now - loadStart)
            let afterLoad = MemoryFootprint.sample()
            emit("PIKO_BENCH_LOAD label=\(String(reflecting: label)) load_ms=\(loadMs) prepare_ms=\(prepareMs) "
                 + "warmup_ms=\(warmUp.latencyMs) warmup_pass=\(warmUp.pass) "
                 + "footprint_mb=\(afterLoad.currentMB) peak_mb=\(afterLoad.peakMB)")
            try? await Task.sleep(for: callSpacing)
            var records: [DecisionBenchmark.Record] = []
            for (offset, prompt) in prompts.enumerated() {
                if offset > 0 { try? await Task.sleep(for: callSpacing) }
                emit("PIKO_BENCH_BEGIN \(offset + 1)/\(prompts.count) prompt=\(String(reflecting: prompt.text))")
                let capture = DraftCapture()
                let record: DecisionBenchmark.Record
                do {
                    record = try await DecisionBenchmark.evaluate(prompt, fastPath: false) { instructions, userPrompt, tools in
                        do {
                            let draft = try await generate(instructions, userPrompt, tools)
                            await capture.set(describe(draft))
                            return draft
                        } catch {
                            await capture.set("error: \(error)")
                            throw error
                        }
                    }
                } catch {
                    emit("PIKO_BENCH_ERROR label=\(String(reflecting: label)) error=\(String(reflecting: "\(error)"))")
                    break
                }
                records.append(record)
                let raw = await capture.latest.replacingOccurrences(of: "\n", with: " ")
                emit("PIKO_BENCH_PROGRESS \(offset + 1)/\(prompts.count) pass=\(record.pass) "
                     + "product=\(record.productPass) ms=\(record.latencyMs) "
                     + "prompt=\(String(reflecting: prompt.text)) raw=\(String(reflecting: String(raw.prefix(400))))")
            }
            let summary = DecisionBenchmark.summary(label: label, records: records)
            summary.lines.forEach(emit)
            let end = MemoryFootprint.sample()
            emit("PIKO_BENCH_DONE label=\(String(reflecting: label)) passed=\(summary.passed)/\(summary.total) "
                 + "product=\(summary.productPassed)/\(summary.total) "
                 + "p50_ms=\(summary.p50Ms) p95_ms=\(summary.p95Ms) load_ms=\(loadMs) "
                 + "footprint_after_load_mb=\(afterLoad.currentMB) peak_mb=\(end.peakMB)")
            finish()
        }
    }

    /// Ends the run: restores the idle timer, then exits so `devicectl --console` returns.
    private static func finish() -> Never {
        UIApplication.shared.isIdleTimerDisabled = false
        exit(0)
    }

    private static func prepare(_ provider: BenchProvider, emit: (String) -> Void) async -> BenchPreparation {
        switch provider {
        case .afm: return prepareAFM(advanced: false)
        case .afmAdvanced: return prepareAFM(advanced: true)
        case .mlx(let name): return await MLXBenchProvider.prepare(name: name, emit: emit)
        case .remote: return RemoteBenchProvider.prepare(environment: ProcessInfo.processInfo.environment, emit: emit)
        }
    }

    /// Apple Foundation Models through the same generic `LanguageModel` seam as MLX.
    /// The iOS 27.2 SDK exposes `SystemLanguageModel.Variant.coreAdvanced3` only as the read-only
    /// `variant` of a model; there is no public initializer that selects it, so `afm-advanced`
    /// runs only when the device's default model already is that variant.
    private static func prepareAFM(advanced: Bool) -> BenchPreparation {
        let model = SystemLanguageModel.default
        let variant = model.variant
        let label = (advanced ? "afm-advanced:" : "afm:") + variant.displayName
        if advanced && variant != .coreAdvanced3 {
            return .unavailable(label: label, reason: "default variant is \(variant.displayName); "
                                + "SDK has no public selector for SystemLanguageModel.Variant.coreAdvanced3")
        }
        if case .unavailable(let reason) = model.availability {
            return .unavailable(label: label, reason: "\(reason)")
        }
        return .ready(label: label) { instructions, prompt, offered in
            try await DevelopmentFoundationModelsDeciding.generate(model: model, instructions: instructions,
                                                                   prompt: prompt, offered: offered)
        }
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }

    nonisolated private static func describe(_ draft: ModelDecider.Draft) -> String {
        let steps = draft.steps.map { "\($0.tool)(\($0.text)\($0.when.map { " @\($0)" } ?? ""))" }
        return "kind=\(draft.kind) reply=\(draft.reply) steps=[\(steps.joined(separator: ", "))]"
    }
}

/// `task_vm_info` phys_footprint (what jetsam counts) and its lifetime peak.
enum MemoryFootprint {
    struct Sample {
        let currentMB: Int
        let peakMB: Int
    }

    static func sample() -> Sample {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return Sample(currentMB: -1, peakMB: -1) }
        return Sample(currentMB: Int(info.phys_footprint / 1_048_576),
                      peakMB: Int(info.ledger_phys_footprint_peak / 1_048_576))
    }

    static func currentMB() -> Int { sample().currentMB }
}
