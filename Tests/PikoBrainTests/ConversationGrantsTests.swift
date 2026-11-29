import Foundation
import Testing
import PikoKit
@testable import PikoBrain

private actor GrantLedger {
    var ran: [String] = []
    func add(_ tool: String) { ran.append(tool) }
}

private struct GrantSpyTool: PikoTool {
    let descriptor: ToolDescriptor
    let ledger: GrantLedger
    func run(_ call: ToolCall) async throws -> String {
        await ledger.add(call.tool)
        return "Did \(call.tool)"
    }
}

@Suite struct ConversationGrantsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let external = ToolName.all.filter { $0 != ToolName.search }.map { name in
        ToolDescriptor(name: name, summary: "", risk: [ToolName.note, ToolName.journal, ToolName.checkIn].contains(name)
                       ? .local : .external)
    }

    @Test("A granted tool needs no confirm, with or without descriptors")
    func grantedToolRunsWithoutConfirm() async {
        let timer = ToolCall(tool: ToolName.timer, text: "set a timer for 10 minutes")
        for descriptors in [nil, external] {
            var talk = Conversation()
            let reply = await talk.begin([timer], context: nil, now: now, descriptors: descriptors,
                                         grants: ToolGrants())
            #expect(reply == .run("On it."))
            #expect(!talk.requiresConfirmation(timer))
            #expect(talk.isApproved(timer))
            #expect(!talk.isApproved(ToolCall(tool: ToolName.timer, text: "set a timer for 10 minutes")))
        }
    }

    @Test("Without grants every external tool still confirms")
    func noGrantsStillConfirms() async {
        for tool in ToolGrants.grantable {
            let call = ToolCall(tool: tool, text: "x", when: now.addingTimeInterval(3_600), timeKnown: true)
            var talk = Conversation()
            guard case .confirm = await talk.begin([call], context: nil, now: now, descriptors: external) else {
                Issue.record("\(tool) ran without a grant"); continue
            }
            #expect(talk.requiresConfirmation(call))
            #expect(!talk.isApproved(call))
        }
    }

    @Test("Default grants leave shortcuts confirming")
    func shortcutConfirmsByDefault() async {
        let call = ToolCall(tool: ToolName.shortcut, text: "run my Morning shortcut")
        var talk = Conversation()
        guard case .confirm = await talk.begin([call], context: nil, now: now, descriptors: external,
                                                grants: ToolGrants()) else {
            Issue.record("shortcut ran without asking"); return
        }
        #expect(!talk.isApproved(call))
        #expect(await talk.hear("yes", context: nil, now: now) == .run("On it."))
        #expect(talk.isApproved(call))
    }

    @Test("Memory writes always confirm whatever the grants say")
    func memoryAlwaysConfirms() async {
        var everything = ToolGrants(granted: Set(ToolGrants.grantable))
        everything.set(ToolName.remember, allowed: true)
        everything.set(ToolName.forget, allowed: true)
        for tool in [ToolName.remember, ToolName.forget] {
            let call = ToolCall(tool: tool, text: "Remember my sister is Riya", sourceCaptureID: UUID())
            var talk = Conversation()
            let local = [ToolDescriptor(name: tool, summary: "", risk: .local)]
            guard case .confirm = await talk.begin([call], context: nil, now: now, descriptors: local,
                                                    grants: everything) else {
                Issue.record("\(tool) ran without a read-back"); continue
            }
            #expect(talk.requiresConfirmation(call))
            #expect(!talk.isApproved(call))
        }
    }

    @Test("An explicit-confirmation turn ignores grants")
    func explicitConfirmationWins() async {
        let timer = ToolCall(tool: ToolName.timer, text: "set a timer for 5 minutes")
        var talk = Conversation()
        guard case .confirm = await talk.begin([timer], context: nil, now: now, descriptors: external,
                                                requiresExplicitConfirmation: true, grants: ToolGrants()) else {
            Issue.record("explicit confirmation skipped"); return
        }
        #expect(!talk.isApproved(timer))
    }

    @Test("A plan with one ungranted step reads the plan back; local-only plans still say Saved")
    func mixedPlanConfirms() async {
        let timer = ToolCall(tool: ToolName.timer, text: "set a timer for 5 minutes")
        let shortcut = ToolCall(tool: ToolName.shortcut, text: "run my Focus shortcut")
        var talk = Conversation()
        guard case .confirm = await talk.begin([timer, shortcut], context: nil, now: now, descriptors: external,
                                                grants: ToolGrants()) else {
            Issue.record("ungranted step ran without asking"); return
        }
        #expect(talk.isApproved(timer))
        #expect(!talk.isApproved(shortcut))

        var local = Conversation()
        let note = ToolCall(tool: ToolName.note, text: "Buy milk")
        #expect(await local.begin([note], context: nil, now: now, descriptors: external, grants: ToolGrants())
                == .run("Saved."))
    }

    @Test("The harness runs exactly the granted calls of the plan")
    func harnessRunsGrantedCalls() async {
        let ledger = GrantLedger()
        let harness = ToolHarness(tools: external.map { GrantSpyTool(descriptor: $0, ledger: ledger) })
        var grants = ToolGrants.none
        grants.set(ToolName.timer, allowed: true)
        grants.set(ToolName.music, allowed: true)
        let plan = [ToolCall(tool: ToolName.timer, text: "5 minutes"), ToolCall(tool: ToolName.music, text: "pause")]
        var talk = Conversation()
        #expect(await talk.begin(plan, context: nil, now: now, descriptors: harness.descriptors, grants: grants)
                == .run("On it."))
        let decided = talk
        let stray = ToolCall(tool: ToolName.message, text: "Riya: hi")
        let outcomes = await harness.run(plan + [stray], approve: { decided.isApproved($0) })
        #expect(await ledger.ran == [ToolName.timer, ToolName.music])
        #expect(outcomes.last?.status == .skipped("Not approved"))
    }

    @Test("A step reviewed as local that turns external before it runs is not approved unasked")
    func staleLocalReviewIsNotApproval() async {
        let call = ToolCall(tool: "fixture.skip", text: "second")
        let grantedCall = ToolCall(tool: ToolName.timer, text: "5 minutes")
        for grants in [ToolGrants.none, ToolGrants(), ToolGrants(granted: Set(ToolGrants.grantable))] {
            var talk = Conversation()
            let reviewed = [ToolDescriptor(name: "fixture.skip", summary: "", risk: .local),
                            ToolDescriptor(name: ToolName.timer, summary: "", risk: .local)]
            #expect(await talk.begin([call, grantedCall], context: nil, now: now, descriptors: reviewed,
                                     grants: grants) == .run("Saved."))
            // The harness asks only for a step whose live risk is external: the review said local.
            #expect(!talk.isApproved(call))
            #expect(talk.isApproved(grantedCall) == grants.allows(ToolName.timer))
        }
        // A step the user heard in the read-back and accepted stays approved.
        var confirmed = Conversation()
        let shortcut = ToolCall(tool: ToolName.shortcut, text: "run my Focus shortcut")
        let reviewed = [ToolDescriptor(name: "fixture.skip", summary: "", risk: .local),
                        ToolDescriptor(name: ToolName.shortcut, summary: "", risk: .external)]
        guard case .confirm = await confirmed.begin([call, shortcut], context: nil, now: now,
                                                     descriptors: reviewed, grants: ToolGrants()) else {
            Issue.record("ungranted shortcut did not confirm"); return
        }
        #expect(await confirmed.hear("yes", context: nil, now: now) == .run("On it."))
        #expect(confirmed.isApproved(call) && confirmed.isApproved(shortcut))
    }
}
