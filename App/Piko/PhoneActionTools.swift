import AlarmKit
import Contacts
import Foundation
import MediaPlayer
import MessageUI
import PikoBrain
import PikoKit
import SwiftUI
import UIKit

/// Empty metadata for AlarmKit countdown timers created by Piko.
private struct PikoTimerMetadata: AlarmMetadata {}

/// On-device Contacts lookup helper. Runs off the main thread and only resolves unambiguous matches
/// when auto-filling message/mail compose sheets.
struct ContactResolver: Sendable {
    struct Match: Sendable, Equatable {
        let name: String
        let phones: [String]
        let emails: [String]
    }

    static func lookup(query: String, requireAccess: Bool) async throws -> [Match] {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized, .limited:
            break
        case .notDetermined:
            let granted = try await CNContactStore().requestAccess(for: .contacts)
            if !granted {
                if requireAccess {
                    throw ToolActionError.accessDenied(
                        "Piko needs Contacts access to look up people. You can allow it in Settings."
                    )
                }
                return []
            }
        case .denied, .restricted:
            if requireAccess {
                throw ToolActionError.accessDenied(
                    "Piko needs Contacts access to look up people. You can allow it in Settings."
                )
            }
            return []
        @unknown default:
            return []
        }

        return try await Task.detached(priority: .userInitiated) {
            let store = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor,
                CNContactEmailAddressesKey as CNKeyDescriptor,
            ]
            let predicate = CNContact.predicateForContacts(matchingName: query)
            let contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keys)
            return contacts.map { contact in
                let fullName = [contact.givenName, contact.familyName]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let displayName = fullName.isEmpty ? contact.organizationName : fullName
                let phones = contact.phoneNumbers.map { $0.value.stringValue }
                let emails = contact.emailAddresses.map { String($0.value) }
                return Match(name: displayName.isEmpty ? query : displayName, phones: phones, emails: emails)
            }
        }.value
    }

    static func uniquePhone(for query: String) async -> String? {
        guard let matches = try? await lookup(query: query, requireAccess: false),
              matches.count == 1,
              let phone = matches[0].phones.first, !phone.isEmpty else {
            return nil
        }
        return phone
    }

    static func uniqueEmail(for query: String) async -> String? {
        guard let matches = try? await lookup(query: query, requireAccess: false),
              matches.count == 1,
              let email = matches[0].emails.first, !email.isEmpty else {
            return nil
        }
        return email
    }
}

/// Presents native MessageUI compose sheets over the active foreground scene and awaits dismissal.
/// The user always taps Send or Cancel in Apple's own system sheet.
@MainActor
private final class SystemSheetPresenter: NSObject,
    MFMessageComposeViewControllerDelegate,
    MFMailComposeViewControllerDelegate
{
    private var messageContinuation: CheckedContinuation<MessageComposeResult, Error>?
    private var mailContinuation: CheckedContinuation<MFMailComposeResult, Error>?
    private var retainSelf: SystemSheetPresenter?

    func presentMessage(recipients: [String], body: String) async throws -> MessageComposeResult {
        guard MFMessageComposeViewController.canSendText() else {
            throw ToolActionError.unavailable("Messages isn't available on this iPhone.")
        }
        guard let host = Self.topViewController() else {
            throw ToolActionError.unavailable("Open Piko to finish this message draft.")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let controller = MFMessageComposeViewController()
            controller.messageComposeDelegate = self
            if !recipients.isEmpty { controller.recipients = recipients }
            controller.body = body
            self.messageContinuation = continuation
            self.retainSelf = self
            host.present(controller, animated: true)
        }
    }

    func presentMail(recipients: [String], subject: String, body: String) async throws -> MFMailComposeResult {
        guard MFMailComposeViewController.canSendMail() else {
            throw ToolActionError.unavailable("Apple Mail isn't configured on this iPhone.")
        }
        guard let host = Self.topViewController() else {
            throw ToolActionError.unavailable("Open Piko to finish this email draft.")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let controller = MFMailComposeViewController()
            controller.mailComposeDelegate = self
            if !recipients.isEmpty { controller.setToRecipients(recipients) }
            if !subject.isEmpty { controller.setSubject(subject) }
            if !body.isEmpty { controller.setMessageBody(body, isHTML: false) }
            self.mailContinuation = continuation
            self.retainSelf = self
            host.present(controller, animated: true)
        }
    }

    nonisolated func messageComposeViewController(
        _ controller: MFMessageComposeViewController,
        didFinishWith result: MessageComposeResult
    ) {
        Task { @MainActor in
            controller.dismiss(animated: true) {
                let continuation = self.messageContinuation
                self.messageContinuation = nil
                self.retainSelf = nil
                continuation?.resume(returning: result)
            }
        }
    }

    nonisolated func mailComposeController(
        _ controller: MFMailComposeViewController,
        didFinishWith result: MFMailComposeResult,
        error: (any Error)?
    ) {
        Task { @MainActor in
            controller.dismiss(animated: true) {
                let continuation = self.mailContinuation
                self.mailContinuation = nil
                self.retainSelf = nil
                if let error {
                    continuation?.resume(throwing: error)
                } else {
                    continuation?.resume(returning: result)
                }
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let activeScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var current = activeScene?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? activeScene?.windows.first?.rootViewController else {
            return nil
        }
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }
}

struct MessageComposeTool: PikoTool {
    let descriptor = ToolDescriptor(
        name: ToolName.message,
        summary: "Open a prefilled text message draft for the user to send",
        risk: .external
    )

    func run(_ call: ToolCall) async throws -> String {
        guard let draft = PhoneActionParser.message(from: call.text) else {
            throw ToolActionError.invalidInput("Tell me what the message should say.")
        }
        var recipients: [String] = []
        if let recipient = draft.recipient {
            if PhoneActionParser.isPhoneNumber(recipient) {
                recipients = [recipient]
            } else if let phone = await ContactResolver.uniquePhone(for: recipient) {
                recipients = [phone]
            }
        }
        let result = try await MainActor.run {
            SystemSheetPresenter()
        }.presentMessage(recipients: recipients, body: draft.body)

        switch result {
        case .sent:
            return draft.recipient.map { "Message sent to \($0)" } ?? "Message sent"
        case .cancelled:
            return "Message draft cancelled"
        case .failed:
            throw ToolActionError.unavailable("The message couldn't be sent.")
        @unknown default:
            return "Message draft closed"
        }
    }
}

struct MailComposeTool: PikoTool {
    let descriptor = ToolDescriptor(
        name: ToolName.mail,
        summary: "Open a prefilled email draft for the user to send",
        risk: .external
    )

    func run(_ call: ToolCall) async throws -> String {
        guard let draft = PhoneActionParser.mail(from: call.text) else {
            throw ToolActionError.invalidInput("Tell me what the email should say.")
        }
        var resolvedEmail: String?
        if let recipient = draft.recipient {
            if PhoneActionParser.isEmailAddress(recipient) {
                resolvedEmail = recipient
            } else {
                resolvedEmail = await ContactResolver.uniqueEmail(for: recipient)
            }
        }

        let canUseSheet = await MainActor.run { MFMailComposeViewController.canSendMail() }
        if canUseSheet {
            let recipients = resolvedEmail.map { [$0] } ?? []
            let result = try await MainActor.run {
                SystemSheetPresenter()
            }.presentMail(recipients: recipients, subject: draft.subject, body: draft.body)
            switch result {
            case .sent:
                return draft.recipient.map { "Email sent to \($0)" } ?? "Email sent"
            case .saved:
                return "Email saved to drafts"
            case .cancelled:
                return "Email draft cancelled"
            case .failed:
                throw ToolActionError.unavailable("The email couldn't be sent.")
            @unknown default:
                return "Email draft closed"
            }
        }

        // Fallback to mailto: so users with Gmail, Outlook, or another default mail app still get a draft.
        guard let url = PhoneActionParser.mailtoURL(from: draft, resolvedEmail: resolvedEmail) else {
            throw ToolActionError.invalidInput("I couldn't build an email draft from that.")
        }
        let opened = await Self.openURL(url)
        guard opened else {
            throw ToolActionError.unavailable("No mail app is available on this iPhone.")
        }
        return draft.recipient.map { "Opened email draft to \($0)" } ?? "Opened email draft"
    }

    @MainActor private static func openURL(_ url: URL) async -> Bool {
        await UIApplication.shared.open(url)
    }
}

struct MapsOpenTool: PikoTool {
    let descriptor = ToolDescriptor(
        name: ToolName.maps,
        summary: "Open Apple Maps for directions or a place search",
        risk: .external
    )

    func run(_ call: ToolCall) async throws -> String {
        guard let request = PhoneActionParser.maps(from: call.text),
              let url = PhoneActionParser.mapsURL(from: call.text) else {
            throw ToolActionError.invalidInput("Tell me which place or address to open in Maps.")
        }
        let opened = await Self.openURL(url)
        guard opened else {
            throw ToolActionError.unavailable("Apple Maps isn't available on this iPhone.")
        }
        return request.isDirections
            ? "Opened directions to \(request.query) in Maps"
            : "Opened \(request.query) in Maps"
    }

    @MainActor private static func openURL(_ url: URL) async -> Bool {
        await UIApplication.shared.open(url)
    }
}

struct TimerTool: PikoTool {
    let descriptor = ToolDescriptor(
        name: ToolName.timer,
        summary: "Start a countdown timer on this iPhone",
        risk: .external
    )

    func run(_ call: ToolCall) async throws -> String {
        guard let request = PhoneActionParser.timer(from: call.text) else {
            throw ToolActionError.invalidInput("Tell me how long the timer should run, like 10 minutes.")
        }
        let manager = AlarmManager.shared
        let authorization: AlarmManager.AuthorizationState
        switch manager.authorizationState {
        case .authorized:
            authorization = .authorized
        case .notDetermined:
            authorization = try await manager.requestAuthorization()
        case .denied:
            authorization = .denied
        @unknown default:
            authorization = .denied
        }
        guard authorization == .authorized else {
            throw ToolActionError.accessDenied(
                "Piko needs Alarms & Timers access to start timers. You can allow it in Settings."
            )
        }

        let formatted = PhoneActionParser.formattedDuration(request.durationSeconds)
        let titleText = request.label.map { "\($0.capitalized) (\(formatted))" } ?? "\(formatted) timer"
        let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: titleText))
        let countdown = AlarmPresentation.Countdown(title: LocalizedStringResource(stringLiteral: titleText))
        let presentation = AlarmPresentation(alert: alert, countdown: countdown)
        let attributes = AlarmAttributes(
            presentation: presentation,
            metadata: PikoTimerMetadata(),
            tintColor: .orange
        )
        let configuration = AlarmManager.AlarmConfiguration.timer(
            duration: request.durationSeconds,
            attributes: attributes
        )
        _ = try await manager.schedule(id: call.id, configuration: configuration)
        return request.label.map { "Timer set: \(formatted) for \($0)" } ?? "Timer set for \(formatted)"
    }
}

struct MusicPlayTool: PikoTool {
    let descriptor = ToolDescriptor(
        name: ToolName.music,
        summary: "Play music from your library or control playback",
        risk: .external
    )

    func run(_ call: ToolCall) async throws -> String {
        guard let command = PhoneActionParser.music(from: call.text) else {
            throw ToolActionError.invalidInput("Tell me what to play, or say pause, resume, or skip.")
        }

        switch command {
        case .pause:
            await MainActor.run { MPMusicPlayerController.systemMusicPlayer.pause() }
            return "Music paused"
        case .resume:
            await MainActor.run { MPMusicPlayerController.systemMusicPlayer.play() }
            return "Music resumed"
        case .next:
            await MainActor.run { MPMusicPlayerController.systemMusicPlayer.skipToNextItem() }
            return "Skipped to next track"
        case .previous:
            await MainActor.run { MPMusicPlayerController.systemMusicPlayer.skipToPreviousItem() }
            return "Went back to previous track"
        case .play(let query):
            let status = await MPMediaLibrary.requestAuthorization()
            guard status == .authorized else {
                throw ToolActionError.accessDenied(
                    "Piko needs Media & Apple Music access to play from your library. You can allow it in Settings."
                )
            }
            let found = await MainActor.run { () -> Bool in
                let player = MPMusicPlayerController.systemMusicPlayer
                if let playlist = Self.matchingPlaylist(named: query) {
                    player.setQueue(with: playlist)
                    player.play()
                    return true
                }
                if let collection = Self.matchingSongs(for: query) {
                    player.setQueue(with: collection)
                    player.play()
                    return true
                }
                return false
            }
            guard found else {
                throw ToolActionError.notFound("I couldn't find \"\(query)\" in your on-device Music library.")
            }
            return "Playing \(query)"
        }
    }

    @MainActor
    private static func matchingPlaylist(named query: String) -> MPMediaItemCollection? {
        let predicate = MPMediaPropertyPredicate(
            value: query,
            forProperty: MPMediaPlaylistPropertyName,
            comparisonType: .contains
        )
        let playlistsQuery = MPMediaQuery.playlists()
        playlistsQuery.addFilterPredicate(predicate)
        return playlistsQuery.collections?.first { !$0.items.isEmpty }
    }

    @MainActor
    private static func matchingSongs(for query: String) -> MPMediaItemCollection? {
        let properties = [
            MPMediaItemPropertyTitle,
            MPMediaItemPropertyArtist,
            MPMediaItemPropertyAlbumTitle,
        ]
        for property in properties {
            let songsQuery = MPMediaQuery.songs()
            songsQuery.addFilterPredicate(
                MPMediaPropertyPredicate(value: query, forProperty: property, comparisonType: .contains)
            )
            if let items = songsQuery.items, !items.isEmpty {
                return MPMediaItemCollection(items: items)
            }
        }
        return nil
    }
}

struct ContactLookupTool: PikoTool {
    let descriptor = ToolDescriptor(
        name: ToolName.contact,
        summary: "Look up a contact's phone number or email on this iPhone",
        risk: .external
    )

    func run(_ call: ToolCall) async throws -> String {
        guard let query = PhoneActionParser.contact(from: call.text) else {
            throw ToolActionError.invalidInput("Tell me whose contact details to look up.")
        }
        let matches = try await ContactResolver.lookup(query: query, requireAccess: true)
        guard !matches.isEmpty else {
            throw ToolActionError.notFound("No contact matched \"\(query)\".")
        }
        let lines = matches.prefix(3).map { match -> String in
            var details: [String] = []
            if let phone = match.phones.first { details.append(phone) }
            if let email = match.emails.first { details.append(email) }
            return details.isEmpty ? "\(match.name) (no phone or email saved)" : "\(match.name): \(details.joined(separator: ", "))"
        }
        return lines.joined(separator: " • ")
    }
}
