import Foundation

/// The tools the user lets Piko run without a "Shall I go ahead?". The confirm is Piko's own rule,
/// not Apple's; message and mail still stop at the system compose sheet, whose Send tap is the yes.
/// Personal memory writes are never grantable.
public struct ToolGrants: Codable, Equatable, Sendable {
    /// Every tool the user may grant, in Settings order.
    public static let grantable: [String] = [
        ToolName.timer, ToolName.music, ToolName.reminder, ToolName.calendar, ToolName.contact,
        ToolName.maps, ToolName.message, ToolName.mail, ToolName.shortcut,
    ]

    /// New installs and upgrades. `shortcut.run` is left out: it runs arbitrary automation.
    public static let defaultGranted: Set<String> = [
        ToolName.timer, ToolName.music, ToolName.maps, ToolName.contact,
        ToolName.reminder, ToolName.calendar, ToolName.message, ToolName.mail,
    ]

    /// Always confirmed, whatever is stored.
    public static let neverGrantable: Set<String> = [ToolName.remember, ToolName.forget]

    /// Tools that open another app or present a sheet, so they cannot run while Piko is off screen.
    public static let needsForeground: Set<String> = [
        ToolName.maps, ToolName.message, ToolName.mail, ToolName.shortcut,
    ]

    /// Nothing granted: every external action confirms. The default for callers that pass no grants.
    public static let none = ToolGrants(granted: [])

    public private(set) var granted: Set<String>

    public init(granted: Set<String> = Self.defaultGranted) {
        self.granted = granted.intersection(Self.grantable).subtracting(Self.neverGrantable)
    }

    public func allows(_ tool: String) -> Bool {
        granted.contains(tool) && !Self.neverGrantable.contains(tool)
    }

    public mutating func set(_ tool: String, allowed: Bool) {
        guard Self.grantable.contains(tool), !Self.neverGrantable.contains(tool) else { return }
        if allowed { granted.insert(tool) } else { granted.remove(tool) }
    }

    /// Plain Settings label for a grantable tool.
    public static func label(for tool: String) -> String {
        switch tool {
        case ToolName.timer: "Set timers"
        case ToolName.music: "Play and control music"
        case ToolName.reminder: "Add reminders"
        case ToolName.calendar: "Add calendar events"
        case ToolName.contact: "Look up contacts"
        case ToolName.maps: "Open Maps"
        case ToolName.message: "Start message drafts"
        case ToolName.mail: "Start email drafts"
        case ToolName.shortcut: "Run shortcuts"
        default: tool
        }
    }

    /// Where a plan that needs no confirm goes when Piko is off screen (Siri, background Talk, or a
    /// Home turn that finishes after the user left).
    public enum BackgroundRoute: Equatable, Sendable {
        /// Every step can run without the screen.
        case runNow
        /// A step opens another app or a sheet, or needs a first-time permission prompt: nothing
        /// runs, the request waits for Home.
        case queueForHome
    }

    /// The system permission a tool asks for the first time it runs. Music asks for the media
    /// library; Piko treats every music step that way, so a first pause waits for Home too.
    public static func permission(for tool: String) -> ToolPermission? {
        switch tool {
        case ToolName.timer: .alarms
        case ToolName.music: .mediaLibrary
        case ToolName.contact: .contacts
        case ToolName.reminder: .reminders
        case ToolName.calendar: .calendar
        default: nil
        }
    }

    /// `authorization` is the current state of each permission. A permission it leaves out counts
    /// as not determined, so a caller that forgets one queues for Home rather than prompting off screen.
    public static func backgroundRoute(for plan: [ToolCall],
                                       authorization: [ToolPermission: ToolAuthorization]) -> BackgroundRoute {
        let needsHome = plan.contains { call in
            if needsForeground.contains(call.tool) { return true }
            guard let permission = permission(for: call.tool) else { return false }
            return (authorization[permission] ?? .notDetermined) == .notDetermined
        }
        return needsHome ? .queueForHome : .runNow
    }

    private enum CodingKeys: String, CodingKey { case granted }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(granted: Set(try container.decode([String].self, forKey: .granted)))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(granted.sorted(), forKey: .granted)
    }
}

/// A system permission a granted tool may need. Prompts need the screen.
public enum ToolPermission: String, CaseIterable, Sendable {
    case alarms, mediaLibrary, contacts, reminders, calendar
}

/// A permission's state, reduced from the framework's own status. Denied runs and reports the
/// tool's own "allow it in Settings" failure; only not determined needs Home.
public enum ToolAuthorization: Equatable, Sendable {
    case notDetermined, authorized, denied
}

/// Grants live in app-only UserDefaults, never the App Group: the keyboard has no say in them.
/// A missing, damaged or unknown-version blob reads as the defaults.
public struct ToolGrantsStore: Sendable {
    public static let key = "PikoToolGrants"
    public static let version = 1

    private struct Snapshot: Codable {
        let version: Int
        let grants: ToolGrants
    }

    private struct Version: Decodable { let version: Int }

    public init() {}

    public static func decode(_ stored: Any?) -> ToolGrants {
        guard let data = stored as? Data,
              let version = try? JSONDecoder().decode(Version.self, from: data).version,
              version == Self.version,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            return ToolGrants()
        }
        return snapshot.grants
    }

    public static func encode(_ grants: ToolGrants) throws -> Data {
        try JSONEncoder().encode(Snapshot(version: version, grants: grants))
    }

    public func load(from defaults: UserDefaults = .standard) -> ToolGrants {
        Self.decode(defaults.object(forKey: Self.key))
    }

    public func save(_ grants: ToolGrants, to defaults: UserDefaults = .standard) throws {
        defaults.set(try Self.encode(grants), forKey: Self.key)
    }
}
