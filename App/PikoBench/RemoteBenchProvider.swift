import Foundation
import PikoBrain
import PikoKit

/// OpenAI-compatible remote provider (Sarvam by default), mirroring the `openai` path of
/// Tests/PikoBrainTests/RemoteDecisionBenchmarkTests.swift. Reads `message.content` only.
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

    /// OpenAI-shaped; `reasoning_content` is deliberately not decoded or used.
    private struct ChatCompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }
        let choices: [Choice]
    }

    private static let jsonRules = """
        \nJSON rules (strict):
        - Output one JSON object: {"kind":"answer|ask|act|unknown","reply":"...","steps":[{"tool":"...","text":"...","when":""}]}.
        - If the user asks to perform an action (remind, calendar, note, text, email, maps, timer, music, contact, shortcut), return {"kind":"act","reply":"","steps":[{"tool":"...","text":"...","when":""}]}.
        - When kind is "act", "reply" MUST be "" and "steps" MUST have at least 1 step.
        - Only set "when" for reminder.create, calendar.create, or checkin.schedule; for all other tools "when" MUST be "".
        - For general knowledge questions, return {"kind":"answer","reply":"...","steps":[]} with a plain factual sentence.
        - Reply with only the JSON object: no code fences, no prose.
        """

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
                    ["role": "system", "content": instructions + jsonRules],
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
            let choice = try JSONDecoder().decode(ChatCompletionResponse.self, from: data).choices.first
            let content = choice?.message.content ?? ""
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RemoteFailure(description: "empty content, finish_reason=" + (choice?.finishReason ?? "nil"))
            }
            return try DecisionBenchmark.draft(fromModelText: content)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
