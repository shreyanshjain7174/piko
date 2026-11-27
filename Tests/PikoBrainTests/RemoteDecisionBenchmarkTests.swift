import Foundation
import Testing
import PikoKit
@testable import PikoBrain

#if DEBUG
/// Opt-in developer benchmark running a remote model (local Ollama or an OpenAI-compatible
/// endpoint such as Sarvam) through Piko's exact `DecisionBenchmark` -> `DevelopmentDecisionProbe`
/// -> `ModelDecider` + `ToolHarness` path. Skips immediately unless `PIKO_REMOTE_SPIKE=1`, so
/// `make test` remains 100% offline.
///
/// Environment:
/// - `PIKO_REMOTE_PROVIDER`: `ollama` (default) or `openai`.
/// - `PIKO_REMOTE_MODEL`, `PIKO_REMOTE_URL`: override the provider defaults
///   (`qwen2.5:3b` at `http://127.0.0.1:11434/api/chat`; `sarvam-105b` at Sarvam's chat endpoint).
/// - `PIKO_REMOTE_API_KEY` (falls back to `SARVAM_API_KEY`) and `PIKO_REMOTE_KEY_HEADER`
///   (default `api-subscription-key`; `Authorization` sends a Bearer token). The key is never printed.
/// - `PIKO_REMOTE_MAX_TOKENS`: openai provider completion budget (default 4096, reasoning included).
/// - `PIKO_BENCH_OUT`: optional path for the JSON summary.
@Suite("Remote decision benchmark")
struct RemoteDecisionBenchmarkTests {
    private enum Provider: String {
        case ollama, openai
    }

    private struct RemoteFailure: Error, CustomStringConvertible {
        let description: String
    }

    private struct OllamaResponse: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message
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

    private actor RawCapture {
        private(set) var latest = ""
        func set(_ value: String) { latest = value }
    }

    @Test func runRemoteModelThroughDecisionBenchmarkWhenOptedIn() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PIKO_REMOTE_SPIKE"] == "1" else { return }
        let provider = try #require(Provider(rawValue: env["PIKO_REMOTE_PROVIDER"] ?? "ollama"),
                                    "PIKO_REMOTE_PROVIDER must be ollama or openai")
        let model: String
        let urlString: String
        switch provider {
        case .ollama:
            model = env["PIKO_REMOTE_MODEL"] ?? "qwen2.5:3b"
            urlString = env["PIKO_REMOTE_URL"] ?? "http://127.0.0.1:11434/api/chat"
        case .openai:
            model = env["PIKO_REMOTE_MODEL"] ?? "sarvam-105b"
            urlString = env["PIKO_REMOTE_URL"] ?? "https://api.sarvam.ai/v1/chat/completions"
        }
        let endpoint = try #require(URL(string: urlString), "PIKO_REMOTE_URL is not a URL")
        let keyHeader = env["PIKO_REMOTE_KEY_HEADER"] ?? "api-subscription-key"
        let apiKey = (env["PIKO_REMOTE_API_KEY"] ?? env["SARVAM_API_KEY"]).flatMap { $0.isEmpty ? nil : $0 }
        if provider == .openai {
            try #require(apiKey != nil, "Set SARVAM_API_KEY or PIKO_REMOTE_API_KEY for the openai provider")
        }

        // Reasoning models (sarvam-105b) spend completion tokens on reasoning_content first;
        // the provider default can end with finish_reason=length and empty content.
        let maxTokens = env["PIKO_REMOTE_MAX_TOKENS"].flatMap(Int.init) ?? 4096
        let toolNames = DecisionBenchmark.descriptors.map(\.name)
        let label = "\(provider.rawValue):\(model)"
        print("PIKO_REMOTE_START provider=\(provider.rawValue) model=\(model) endpoint=\(endpoint.absoluteString) "
              + "tools=\(toolNames.count) key=\(provider == .ollama ? "unused" : apiKey == nil ? "missing" : "set")")

        var records: [DecisionBenchmark.Record] = []
        for prompt in DecisionBenchmark.prompts {
            let capture = RawCapture()
            let record = try await DecisionBenchmark.evaluate(prompt) { instructions, userPrompt, _ in
                let system = instructions + Self.adapterNote(provider)
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.timeoutInterval = 60
                let body: [String: Any]
                switch provider {
                case .ollama:
                    body = [
                        "model": model,
                        "stream": false,
                        "format": Self.draftSchema(toolNames: toolNames),
                        "options": ["temperature": 0],
                        "messages": [
                            ["role": "system", "content": system],
                            ["role": "user", "content": userPrompt],
                        ],
                    ]
                case .openai:
                    if let apiKey {
                        let value = keyHeader.lowercased() == "authorization" ? "Bearer \(apiKey)" : apiKey
                        request.setValue(value, forHTTPHeaderField: keyHeader)
                    }
                    body = [
                        "model": model,
                        "temperature": 0,
                        "max_tokens": maxTokens,
                        "messages": [
                            ["role": "system", "content": system],
                            ["role": "user", "content": userPrompt],
                        ],
                    ]
                }
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                do {
                    let (data, response) = try await URLSession.shared.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        let snippet = String(decoding: data.prefix(200), as: UTF8.self)
                        throw RemoteFailure(description: "HTTP \(status): \(snippet)")
                    }
                    let content: String
                    switch provider {
                    case .ollama:
                        content = try JSONDecoder().decode(OllamaResponse.self, from: data).message.content
                    case .openai:
                        let choice = try JSONDecoder().decode(ChatCompletionResponse.self, from: data).choices.first
                        content = choice?.message.content ?? ""
                        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            throw RemoteFailure(description: "empty content, finish_reason="
                                                + (choice?.finishReason ?? "nil"))
                        }
                    }
                    await capture.set(content)
                    return try DecisionBenchmark.draft(fromModelText: content)
                } catch {
                    let raw = await capture.latest
                    await capture.set("\(raw) [error: \(error)]")
                    throw error
                }
            }
            records.append(record)
            let raw = await capture.latest.replacingOccurrences(of: "\n", with: " ")
            print("PIKO_REMOTE_RAW prompt=\(String(reflecting: prompt.text)) raw=\(String(raw.prefix(400)))")
        }

        let summary = DecisionBenchmark.summary(label: label, records: records)
        summary.lines.forEach { print($0) }
        if let out = env["PIKO_BENCH_OUT"], !out.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(summary).write(to: URL(fileURLWithPath: out))
        }
        #expect(records.count == DecisionBenchmark.prompts.count)
    }

    private static func adapterNote(_ provider: Provider) -> String {
        let rules = """
            \nJSON rules (strict):
            - Output one JSON object: {"kind":"answer|ask|act|unknown","reply":"...","steps":[{"tool":"...","text":"...","when":""}]}.
            - If the user asks to perform an action (remind, calendar, note, text, email, maps, timer, music, contact, shortcut), return {"kind":"act","reply":"","steps":[{"tool":"...","text":"...","when":""}]}.
            - When kind is "act", "reply" MUST be "" and "steps" MUST have at least 1 step.
            - Only set "when" for reminder.create, calendar.create, or checkin.schedule; for all other tools "when" MUST be "".
            - For general knowledge questions, return {"kind":"answer","reply":"...","steps":[]} with a plain factual sentence.
            """
        switch provider {
        case .ollama:
            return rules
        case .openai:
            return rules + "\n- Reply with only the JSON object: no code fences, no prose."
        }
    }

    private static func draftSchema(toolNames: [String]) -> [String: Any] {
        [
            "type": "object",
            "properties": [
                "kind": [
                    "type": "string",
                    "enum": ["answer", "ask", "act", "unknown"],
                    "description": "Use 'act' for any explicit action command, 'answer' for facts/questions, 'ask' for one clarifying question ending in ?, 'unknown' if unsupported.",
                ],
                "reply": [
                    "type": "string",
                    "description": "MUST be empty string \"\" when kind is 'act'. Otherwise a concise plain text reply (<=300 chars).",
                ],
                "steps": [
                    "type": "array",
                    "description": "Required non-empty list of tool calls when kind is 'act'. MUST be empty array [] when kind is not 'act'.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "tool": ["type": "string", "enum": toolNames],
                            "text": ["type": "string", "description": "Action text using the user's exact words."],
                            "when": ["type": "string", "description": "ONLY for reminder.create, calendar.create, checkin.schedule: exact spoken date/time words, else empty string \"\"."],
                        ],
                        "required": ["tool", "text", "when"],
                    ],
                ],
            ],
            "required": ["kind", "reply", "steps"],
        ]
    }
}
#endif
