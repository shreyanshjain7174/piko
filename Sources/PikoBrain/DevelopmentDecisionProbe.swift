#if DEBUG
import Foundation
import PikoKit

public enum DevelopmentDecisionProbeError: Error, Equatable, Sendable {
    case unregisteredOverride(String)
    case duplicateOverride(String)
}

actor DevelopmentDecisionProbeLedger {
    private(set) var calls: [ToolCall] = []

    func record(_ call: ToolCall) {
        calls.append(call)
    }
}

/// Harmless by default, with an explicit isolated implementation allowed for one registered name.
struct DryRunTool: PikoTool {
    let descriptor: ToolDescriptor
    private let override: (any PikoTool)?
    private let ledger: DevelopmentDecisionProbeLedger

    init(descriptor: ToolDescriptor, override: (any PikoTool)?,
         ledger: DevelopmentDecisionProbeLedger) {
        self.descriptor = descriptor
        self.override = override
        self.ledger = ledger
    }

    func run(_ call: ToolCall) async throws -> String {
        await ledger.record(call)
        if let override {
            return try await override.run(call)
        }
        return "Dry run: \(call.text)"
    }
}

/// Development-only decision/action path. Model output stays a draft; ToolHarness is the
/// only component that executes the validated calls.
public struct DevelopmentDecisionProbe: Sendable {
    public struct Result: Sendable, Equatable {
        public let decision: DecisionResult
        public let descriptors: [ToolDescriptor]
        public let deniedOutcomes: [ToolOutcome]
        public let approvedOutcomes: [ToolOutcome]
        public let deniedExecutedCalls: [ToolCall]
        public let approvedExecutedCalls: [ToolCall]

        public var result: DecisionResult { decision }
        public var decisionResult: DecisionResult { decision }
        public var executedCalls: [ToolCall] { deniedExecutedCalls + approvedExecutedCalls }
    }

    private let descriptors: [ToolDescriptor]
    private let overrides: [any PikoTool]
    private let fastPath: Bool

    public init(descriptors: [ToolDescriptor], overrides: [any PikoTool] = [], fastPath: Bool = false) {
        self.descriptors = descriptors
        self.overrides = overrides
        self.fastPath = fastPath
    }

    public static func run(
        _ request: String,
        descriptors: [ToolDescriptor],
        overrides: [any PikoTool] = [],
        now: Date = .now,
        fastPath: Bool = false,
        talk: ModelDecider.Converse? = nil,
        generate: @escaping ModelDecider.Generate
    ) async throws -> Result {
        try await Self(descriptors: descriptors, overrides: overrides, fastPath: fastPath)
            .run(request, now: now, talk: talk, generate: generate)
    }

    public func run(
        _ request: String,
        now: Date = .now,
        talk: ModelDecider.Converse? = nil,
        generate: @escaping ModelDecider.Generate
    ) async throws -> Result {
        let registeredNames = Set(descriptors.map(\.name))
        var replacements: [String: any PikoTool] = [:]
        for override in overrides {
            let name = override.descriptor.name
            guard registeredNames.contains(name) else {
                throw DevelopmentDecisionProbeError.unregisteredOverride(name)
            }
            guard replacements[name] == nil else {
                throw DevelopmentDecisionProbeError.duplicateOverride(name)
            }
            replacements[name] = override
        }

        let ledger = DevelopmentDecisionProbeLedger()
        let mirrors = descriptors.map {
            DryRunTool(descriptor: $0, override: replacements[$0.name], ledger: ledger)
        }
        let mirroredDescriptors = mirrors.map(\.descriptor)
        let harness = ToolHarness(tools: mirrors.map { $0 })
        let result = try await ModelDecider(generate: generate, talk: talk, fastPath: fastPath).decide(
            request,
            context: DecisionContext(),
            tools: mirroredDescriptors,
            now: now
        )

        guard case .act(let plan) = result.decision else {
            return .init(
                decision: result,
                descriptors: mirroredDescriptors,
                deniedOutcomes: [],
                approvedOutcomes: [],
                deniedExecutedCalls: [],
                approvedExecutedCalls: []
            )
        }

        let deniedOutcomes = await harness.run(plan) { _ in false }
        let deniedExecutedCalls = await ledger.calls
        let approvedOutcomes = await harness.run(plan) { plan.contains($0) }
        let allExecutedCalls = await ledger.calls
        return .init(
            decision: result,
            descriptors: mirroredDescriptors,
            deniedOutcomes: deniedOutcomes,
            approvedOutcomes: approvedOutcomes,
            deniedExecutedCalls: deniedExecutedCalls,
            approvedExecutedCalls: Array(allExecutedCalls.dropFirst(deniedExecutedCalls.count))
        )
    }
}
#endif
