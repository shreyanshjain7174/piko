import Foundation
import Testing
import PikoKit
@testable import PikoBrain

private actor ProbeInputLog {
    struct Entry: Sendable {
        let instructions: String
        let prompt: String
        let offered: [ToolDescriptor]
    }

    private(set) var entries: [Entry] = []

    func record(_ instructions: String, _ prompt: String, _ offered: [ToolDescriptor]) {
        entries.append(.init(instructions: instructions, prompt: prompt, offered: offered))
    }
}

private actor IsolatedOverrideLedger {
    private(set) var calls: [ToolCall] = []

    func record(_ call: ToolCall) {
        calls.append(call)
    }
}

private struct IsolatedOverrideTool: PikoTool {
    let descriptor: ToolDescriptor
    let ledger: IsolatedOverrideLedger

    func run(_ call: ToolCall) async throws -> String {
        await ledger.record(call)
        return "Isolated: \(call.text)"
    }
}

private struct ProbeGenerationFailure: Error {}

@Suite("Development decision probe")
struct DevelopmentDecisionProbeTests {
    private let now = Date(timeIntervalSince1970: 1_792_587_600)
    private let actions = [
        ToolDescriptor(name: ToolName.reminder, summary: "Add a to-do to Apple Reminders",
                       risk: .external),
        ToolDescriptor(name: ToolName.calendar, summary: "Add an event at a time to the calendar",
                       risk: .external),
        ToolDescriptor(name: ToolName.note, summary: "Save an idea or fact as a private note",
                       risk: .local),
        ToolDescriptor(name: ToolName.journal,
                       summary: "Save a feeling or reflection to the private journal", risk: .local),
        ToolDescriptor(name: ToolName.checkIn,
                       summary: "Schedule a gentle nudge from Piko at a time", risk: .local),
        ToolDescriptor(name: ToolName.shortcut,
                       summary: "Run one of the user's Shortcuts by its name", risk: .external),
    ]

    @Test func mirrorsProductionRisksAndRunsExternalActionsOnlyAfterExactApproval() async throws {
        let note = try #require(actions.first { $0.name == ToolName.note })
        let ledger = IsolatedOverrideLedger()
        let override = IsolatedOverrideTool(
            descriptor: .init(name: note.name, summary: "Isolated test replacement", risk: .external),
            ledger: ledger
        )
        let input = ProbeInputLog()

        let report = try await DevelopmentDecisionProbe.run(
            "run my gym shortcut and save a note gym",
            descriptors: actions,
            overrides: [override],
            now: now
        ) { _, prompt, offered in
            await input.record("", prompt, offered)
            return .init(kind: "act", reply: "", steps: [
                .init(tool: ToolName.note, text: "Gym", when: nil),
                .init(tool: ToolName.shortcut, text: "My gym shortcut", when: nil),
            ])
        }

        #expect(report.descriptors == actions)
        let entries = await input.entries
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.offered == actions)
        guard case .act(let plan) = report.decision.decision else {
            Issue.record("Expected a validated action plan")
            return
        }
        #expect(plan.map(\.tool) == [ToolName.note, ToolName.shortcut])
        let local = try #require(plan.first { $0.tool == ToolName.note })
        let external = try #require(plan.first { $0.tool == ToolName.shortcut })

        #expect(report.deniedExecutedCalls == [local])
        #expect(report.approvedExecutedCalls == [local, external])
        #expect(report.executedCalls == [local, local, external])
        #expect(await ledger.calls == [local, local])
        #expect(report.deniedOutcomes.first?.call == local)
        #expect(report.deniedOutcomes.last?.call == external)
        #expect(report.deniedOutcomes.last?.status == .skipped("Not approved"))
        #expect(report.approvedOutcomes.map(\.call) == [local, external])
        var changed = external
        changed.id = UUID()
        #expect(!report.approvedExecutedCalls.contains(changed))
    }

    @Test func invalidDraftsNeverReachAnyTool() async throws {
        let longStep = String(repeating: "Milk ", count: 50)
        let cases: [(String, ModelDecider.Draft)] = [
            (
                "save a note about milk",
                .init(kind: "act", reply: "", steps: [
                    .init(tool: "unknown.action", text: "Milk", when: nil),
                ])
            ),
            (
                "save a note about milk",
                .init(kind: "act", reply: "", steps: [
                    .init(tool: ToolName.remember, text: "Milk", when: nil),
                ])
            ),
            (
                "save a note about milk",
                .init(kind: "act", reply: "", steps: [
                    .init(tool: ToolName.note, text: "Buy bitcoin", when: nil),
                ])
            ),
            (
                "save a note about milk",
                .init(kind: "act", reply: "", steps: (0..<6).map {
                    .init(tool: ToolName.note, text: "Milk \($0)", when: nil)
                })
            ),
            (
                "remind me to buy milk",
                .init(kind: "act", reply: "", steps: [
                    .init(tool: ToolName.reminder, text: "Buy milk", when: "tomorrow at 9"),
                ])
            ),
            (
                "what is milk?",
                .init(kind: "answer", reply: String(repeating: "x", count: 301), steps: [])
            ),
            (
                "save a note about \(longStep)",
                .init(kind: "act", reply: "", steps: [
                    .init(tool: ToolName.note, text: longStep, when: nil),
                ])
            ),
            (
                "save a note about milk",
                .init(kind: "answer", reply: "Done", steps: [
                    .init(tool: ToolName.note, text: "Milk", when: nil),
                ])
            ),
            (
                "save a note about milk",
                .init(kind: "unexpected", reply: "Done", steps: [])
            ),
            (
                "save a note about milk",
                .init(kind: "unknown", reply: "", steps: [])
            ),
        ]

        for (request, draft) in cases {
            let report = try await DevelopmentDecisionProbe.run(
                request,
                descriptors: actions,
                now: now
            ) { _, _, _ in draft }

            // An explicit filing command may still be filed by the rules from the user's own
            // words; nothing from the invalid draft (tool, text or date) may reach a tool.
            if case .act(let plan) = report.decision.decision {
                #expect(report.decision.source == .rules(reason: "Rules filed explicit command (Invalid model decision)"),
                        "\(request)")
                let allowed: Set<String> = [ToolName.note, ToolName.reminder]
                for call in plan + report.executedCalls {
                    #expect(allowed.contains(call.tool), "\(request) reached \(call.tool)")
                    #expect(!call.text.localizedCaseInsensitiveContains("bitcoin"), "\(request)")
                    #expect(call.when == nil, "\(request) borrowed a date the user never said")
                }
                #expect(!request.hasPrefix("what"), "a question was filed: \(request)")
                continue
            }
            guard case .unknown = report.decision.decision else {
                Issue.record("Unsafe draft produced a reply for \(request)")
                continue
            }
            #expect(report.decision.source == .rules(reason: "Invalid model decision"))
            #expect(report.deniedOutcomes.isEmpty)
            #expect(report.approvedOutcomes.isEmpty)
            #expect(report.executedCalls.isEmpty)
        }
    }

    @Test func thrownGeneratorKeepsHonestProvenanceAndExplicitFilingFallback() async throws {
        let report = try await DevelopmentDecisionProbe.run(
            "remind me to buy oat milk",
            descriptors: actions,
            now: now
        ) { _, _, _ in
            throw ProbeGenerationFailure()
        }

        guard case .act(let plan) = report.decision.decision else {
            Issue.record("Explicit filing fallback was lost")
            return
        }
        #expect(plan.map(\.tool) == [ToolName.reminder])
        guard case .rules(let reason) = report.decision.source else {
            Issue.record("Generation failure was labelled as model success")
            return
        }
        #expect(reason.contains("Model generation failed"))
        #expect(report.deniedOutcomes.map(\.status) == [.skipped("Not approved")])
        #expect(report.deniedExecutedCalls.isEmpty)
        #expect(report.approvedExecutedCalls == plan)

        let question = try await DevelopmentDecisionProbe.run(
            "what is a comet?",
            descriptors: actions,
            now: now
        ) { _, _, _ in
            throw ProbeGenerationFailure()
        }
        guard case .unknown = question.decision.decision else {
            Issue.record("A failed general generation fabricated an action")
            return
        }
        guard case .rules(let questionReason) = question.decision.source else {
            Issue.record("A failed general generation was labelled as model success")
            return
        }
        #expect(questionReason.contains("Model generation failed"))
        #expect(question.executedCalls.isEmpty)
    }

    @Test func unregisteredOverrideFailsInsteadOfSilentlyDryRunning() async throws {
        let ledger = IsolatedOverrideLedger()
        let override = IsolatedOverrideTool(
            descriptor: .init(name: "phone.wipe", summary: "Unsafe override", risk: .external),
            ledger: ledger
        )

        await #expect(throws: DevelopmentDecisionProbeError.unregisteredOverride("phone.wipe")) {
            try await DevelopmentDecisionProbe.run(
                "save a note about milk",
                descriptors: actions,
                overrides: [override],
                now: now
            ) { _, _, _ in
                .init(kind: "act", reply: "", steps: [
                    .init(tool: ToolName.note, text: "Milk", when: nil),
                ])
            }
        }
        #expect(await ledger.calls.isEmpty)
    }

    @Test func generatorPromptIsTheSameAsAnEmptyContextPrompt() async throws {
        let input = ProbeInputLog()
        let request = "what is a comet?"
        let descriptors = actions
        let report = try await DevelopmentDecisionProbe.run(
            request,
            descriptors: descriptors,
            now: now
        ) { instructions, prompt, offered in
            await input.record(instructions, prompt, offered)
            return .init(kind: "answer", reply: "A comet is an icy body.", steps: [])
        }

        #expect(report.decision == .init(
            decision: .answer("A comet is an icy body."),
            source: .model
        ))
        let expected = try #require(DecisionPrompt.make(
            request, context: DecisionContext(), tools: descriptors
        ))
        let entry = try #require(await input.entries.first)
        #expect(entry.instructions == expected.instructions)
        #expect(entry.prompt == expected.prompt)
        #expect(expected.grounding == request)
        #expect(report.executedCalls.isEmpty)
    }
}
