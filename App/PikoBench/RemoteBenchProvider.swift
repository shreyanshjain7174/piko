import Foundation
import PikoBrain
import PikoKit

/// OpenAI-compatible remote provider (Sarvam by default), mirroring the `openai` path of
/// Tests/PikoBrainTests/RemoteDecisionBenchmarkTests.swift; the JSON rules and the
/// `message.content`-only decoding are shared via `DecisionBenchmark`.
///
/// Environment (devicectl `--environment-variables`):
/// - `PIKO_REMOTE_URL` (default Sarvam chat completions), `PIKO_REMOTE_MODEL` (default `sarvam-105b`).
/// - `SARVAM_API_KEY` (or `PIKO_REMOTE_API_KEY`); never printed.
/// - `PIKO_REMOTE_KEY_HEADER` (default `api-subscription-key`; `Authorization` sends a Bearer token).
/// - `PIKO_REMOTE_MAX_TOKENS` (default 4096, reasoning included).
/// - `PIKO_REMOTE_REASONING`: optional `reasoning_effort`, omitted when unset.
enum RemoteBenchProvider {
    private struct RemoteFailure: Error, CustomStringConvertible {
        let description: String
    }

    static func prepare(environment env: [String: String], emit: (String) -> Void) -> BenchPreparation {
        let model = nonEmpty(env["PIKO_REMOTE_MODEL"]) ?? "sarvam-105b"
        let urlString = nonEmpty(env["PIKO_REMOTE_URL"]) ?? "https://api.sarvam.ai/v1/chat/completions"
        let label = "remote:\(model)"
        guard let endpoint = URL(string: urlString) else {
            return .unavailable(label: label, reason: "PIKO_REMOTE_URL is not a URL")
        }
        guard let apiKey = nonEmpty(env["SARVAM_API_KEY"]) ?? nonEmpty(env["PIKO_REMOTE_API_KEY"]) else {
            return .unavailable(label: label, reason: "set SARVAM_API_KEY via devicectl --environment-variables")
        }
        let keyHeader = nonEmpty(env["PIKO_REMOTE_KEY_HEADER"]) ?? "api-subscription-key"
        let keyValue = keyHeader.lowercased() == "authorization" ? "Bearer \(apiKey)" : apiKey
        let maxTokens = env["PIKO_REMOTE_MAX_TOKENS"].flatMap(Int.init) ?? 4096
        let reasoning = nonEmpty(env["PIKO_REMOTE_REASONING"])
        emit("PIKO_BENCH_REMOTE endpoint=\(endpoint.absoluteString) model=\(model) max_tokens=\(maxTokens) "
             + "reasoning_effort=\(reasoning ?? "unset") key=set")

        return .ready(label: label) { instructions, userPrompt, _ in
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(keyValue, forHTTPHeaderField: keyHeader)
            request.timeoutInterval = 60
            var body: [String: Any] = [
                "model": model,
                "temperature": 0,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": instructions + DecisionBenchmark.chatCompletionJSONRules],
                    ["role": "user", "content": userPrompt],
                ],
            ]
            if let reasoning { body["reasoning_effort"] = reasoning }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let snippet = String(decoding: data.prefix(200), as: UTF8.self)
                throw RemoteFailure(description: "HTTP \(status): \(snippet)")
            }
            return try DecisionBenchmark.draft(fromChatCompletion: data)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
