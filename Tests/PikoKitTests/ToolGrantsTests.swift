import Foundation
import Testing
import PikoKit

@Suite("Tool grants")
struct ToolGrantsTests {
    private let allAuthorized = Dictionary(uniqueKeysWithValues: ToolPermission.allCases.map { ($0, ToolAuthorization.authorized) })

    private let expectedDefaults: Set<String> = [
        "timer.set", "music.play", "maps.open", "contact.lookup",
        "reminder.create", "calendar.create", "message.compose", "mail.compose",
    ]

    @Test("New installs grant the low-risk tools and not shortcuts")
    func defaults() {
        let grants = ToolGrants()
        #expect(grants.granted == expectedDefaults)
        #expect(ToolGrants.defaultGranted == expectedDefaults)
        #expect(!grants.allows(ToolName.shortcut))
        #expect(ToolGrants.grantable.contains(ToolName.shortcut))
        #expect(ToolGrants.none.granted.isEmpty)
    }

    @Test("A missing, damaged, old or unknown-version blob reads as the defaults")
    func decodesBadBlobsToDefaults() throws {
        #expect(ToolGrantsStore.decode(nil) == ToolGrants())
        #expect(ToolGrantsStore.decode("not data") == ToolGrants())
        #expect(ToolGrantsStore.decode(Data("garbage".utf8)) == ToolGrants())
        #expect(ToolGrantsStore.decode(Data(#"{"granted":["timer.set"]}"#.utf8)) == ToolGrants())
        #expect(ToolGrantsStore.decode(Data(#"{"version":0,"grants":{"granted":[]}}"#.utf8)) == ToolGrants())
        #expect(ToolGrantsStore.decode(Data(#"{"version":2,"grants":{"granted":[]}}"#.utf8)) == ToolGrants())
        #expect(ToolGrantsStore.decode(Data(#"{"version":1}"#.utf8)) == ToolGrants())
    }

    @Test("A saved choice round-trips, including an empty set")
    func roundTrips() throws {
        var grants = ToolGrants()
        grants.set(ToolName.music, allowed: false)
        grants.set(ToolName.shortcut, allowed: true)
        #expect(ToolGrantsStore.decode(try ToolGrantsStore.encode(grants)) == grants)
        #expect(ToolGrantsStore.decode(try ToolGrantsStore.encode(.none)) == .none)

        let suite = "ToolGrantsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ToolGrantsStore()
        #expect(store.load(from: defaults) == ToolGrants())
        try store.save(grants, to: defaults)
        #expect(store.load(from: defaults) == grants)
        #expect(defaults.data(forKey: ToolGrantsStore.key) != nil)
    }

    @Test("memory.remember and memory.forget are never grantable, even from a stored blob")
    func memoryNeverGrantable() {
        var grants = ToolGrants(granted: [ToolName.remember, ToolName.forget, ToolName.timer])
        #expect(grants.granted == [ToolName.timer])
        grants.set(ToolName.remember, allowed: true)
        grants.set(ToolName.forget, allowed: true)
        #expect(!grants.allows(ToolName.remember))
        #expect(!grants.allows(ToolName.forget))
        #expect(!ToolGrants.grantable.contains(ToolName.remember))
        #expect(!ToolGrants.grantable.contains(ToolName.forget))

        let blob = Data(#"{"version":1,"grants":{"granted":["memory.remember","memory.forget","bogus.tool","maps.open"]}}"#.utf8)
        let decoded = ToolGrantsStore.decode(blob)
        #expect(decoded.granted == [ToolName.maps])
    }

    @Test("Off screen, background-capable tools run now; ones needing the screen wait for Home",
          arguments: [
              (ToolName.timer, ToolGrants.BackgroundRoute.runNow),
              (ToolName.music, .runNow),
              (ToolName.reminder, .runNow),
              (ToolName.calendar, .runNow),
              (ToolName.contact, .runNow),
              (ToolName.note, .runNow),
              (ToolName.journal, .runNow),
              (ToolName.checkIn, .runNow),
              (ToolName.maps, .queueForHome),
              (ToolName.message, .queueForHome),
              (ToolName.mail, .queueForHome),
              (ToolName.shortcut, .queueForHome),
          ])
    func backgroundSplit(tool: String, route: ToolGrants.BackgroundRoute) {
        #expect(ToolGrants.backgroundRoute(for: [ToolCall(tool: tool, text: "x")], authorization: allAuthorized) == route)
    }

    @Test("One step that needs the screen holds the whole plan for Home")
    func mixedPlanWaitsForHome() {
        let plan = [ToolCall(tool: ToolName.timer, text: "10 minutes"), ToolCall(tool: ToolName.maps, text: "cafe")]
        #expect(ToolGrants.backgroundRoute(for: plan, authorization: allAuthorized) == .queueForHome)
    }

    @Test("Each background-capable tool asks for its own system permission",
          arguments: [
              (ToolName.timer, ToolPermission.alarms),
              (ToolName.music, .mediaLibrary),
              (ToolName.contact, .contacts),
              (ToolName.reminder, .reminders),
              (ToolName.calendar, .calendar),
          ])
    func permissions(tool: String, permission: ToolPermission) {
        #expect(ToolGrants.permission(for: tool) == permission)
    }

    @Test("Tools without a permission prompt need none")
    func noPermission() {
        for tool in [ToolName.note, ToolName.journal, ToolName.checkIn, ToolName.maps, ToolName.message,
                     ToolName.mail, ToolName.shortcut, ToolName.remember, ToolName.forget] {
            #expect(ToolGrants.permission(for: tool) == nil)
        }
    }

    @Test("Off screen, a first-time permission waits for Home; authorized and denied run",
          arguments: [ToolName.timer, ToolName.music, ToolName.contact, ToolName.reminder, ToolName.calendar])
    func permissionSplit(tool: String) throws {
        let permission = try #require(ToolGrants.permission(for: tool))
        let plan = [ToolCall(tool: tool, text: "x")]
        var state = allAuthorized
        #expect(ToolGrants.backgroundRoute(for: plan, authorization: state) == .runNow)
        state[permission] = .denied
        #expect(ToolGrants.backgroundRoute(for: plan, authorization: state) == .runNow)
        state[permission] = .notDetermined
        #expect(ToolGrants.backgroundRoute(for: plan, authorization: state) == .queueForHome)
        // Only this tool's own permission matters.
        var others = Dictionary(uniqueKeysWithValues: ToolPermission.allCases.map { ($0, ToolAuthorization.notDetermined) })
        others[permission] = .authorized
        #expect(ToolGrants.backgroundRoute(for: plan, authorization: others) == .runNow)
    }

    @Test("A permission the caller does not report counts as not determined")
    func missingAuthorizationQueues() {
        #expect(ToolGrants.backgroundRoute(for: [ToolCall(tool: ToolName.timer, text: "5 minutes")],
                                           authorization: [:]) == .queueForHome)
        #expect(ToolGrants.backgroundRoute(for: [ToolCall(tool: ToolName.note, text: "milk")],
                                           authorization: [:]) == .runNow)
    }

    @Test("One undetermined step holds the whole plan for Home")
    func mixedPermissionPlan() {
        var state = allAuthorized
        state[.contacts] = .notDetermined
        let plan = [ToolCall(tool: ToolName.timer, text: "5 minutes"), ToolCall(tool: ToolName.contact, text: "Riya")]
        #expect(ToolGrants.backgroundRoute(for: plan, authorization: state) == .queueForHome)
    }

    @Test("Every grantable tool has a plain label")
    func labels() {
        for tool in ToolGrants.grantable {
            let label = ToolGrants.label(for: tool)
            #expect(label != tool)
            #expect(!label.contains("."))
        }
    }
}
