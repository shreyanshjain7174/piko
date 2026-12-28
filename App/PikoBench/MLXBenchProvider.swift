import Foundation
import FoundationModels
import HuggingFace
import MLXFoundationModels
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import PikoBrain
import Tokenizers

/// On-device open SLM via MLX, adapted to `FoundationModels.LanguageModel` so it shares the
/// `FoundationModelsDeciding` form with AFM. Weights download from Hugging Face on first run.
enum MLXBenchProvider {
    static let defaultName = "qwen3-1.7b"

    /// Short aliases for registry entries; a full Hugging Face id (`org/repo`) is also accepted.
    static func configuration(named name: String) -> ModelConfiguration? {
        switch name {
        case "qwen3-0.6b": LLMRegistry.qwen3_0_6b_4bit
        case "qwen3-1.7b": LLMRegistry.qwen3_1_7b_4bit
        case "gemma3-1b": LLMRegistry.gemma3_1B_qat_4bit
        default: name.contains("/") ? LLMRegistry.shared.configuration(id: name) : nil
        }
    }

    @MainActor
    static func prepare(name: String, emit: (String) -> Void) async -> BenchPreparation {
        let label = "mlx:\(name)"
        guard let configuration = configuration(named: name) else {
            return .unavailable(label: label, reason: "unknown MLX model; use qwen3-0.6b, qwen3-1.7b, gemma3-1b or org/repo")
        }
        let model = #huggingFaceLanguageModel(configuration: configuration, capabilities: [.guidedGeneration])
        emit("PIKO_BENCH_MLX_LOADING label=\(String(reflecting: label)) id=\(String(reflecting: model.modelID))")
        do {
            // Download (first run) plus weight load. The caller's warm-up generation then pays the
            // Metal shader JIT, and both count as load_ms.
            try await model.preload()
        } catch {
            return .unavailable(label: label, reason: "preload failed: \(error)")
        }
        return .ready(label: label) { instructions, prompt, offered in
            try await DevelopmentFoundationModelsDeciding.generate(model: model, instructions: instructions,
                                                                   prompt: prompt, offered: offered)
        }
    }
}
