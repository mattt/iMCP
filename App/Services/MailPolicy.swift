import os
import CryptoKit
import Foundation
import Security

enum AutomaticMailError: LocalizedError, CustomStringConvertible, Equatable {
    case authenticationFailed, transportConfiguration, smtpRejected, connectionFailed, duplicateSender
    case missingAccount, remoteDenied, remoteExpired
    case invalid, duplicate, limit, quote, unknown
    var description: String {
        switch self {
        case .authenticationFailed:
            return
                "SMTP authentication failed or was unavailable. No message was uploaded. Prepare a new preview after correcting the issue."
        case .transportConfiguration:
            return
                "Could not configure secure SMTP delivery. No message was uploaded. Prepare a new preview after correcting the issue."
        case .smtpRejected: return "The SMTP server rejected this transaction."
        case .connectionFailed: return "SMTP connection failed before uploading the message."
        case .duplicateSender: return "Sender already configured. Remove that address before changing its SMTP login."
        case .missingAccount: return "Configure an SMTP profile for this sender in Remote Mail."
        case .remoteDenied: return "Enable Remote Mail for this trusted client in Mail settings."
        case .remoteExpired: return "Preview expired, discarded or already used. Check the provider before retrying."
        case .invalid:
            return "Check the SMTP profile and use one plain address, a subject and a nonempty plain-text body."
        case .duplicate:
            return "This request or message has already been attempted. Check with the recipient before retrying."
        case .limit:
            return "Delivery limit reached. Check the per-minute and rolling daily limits in mail_session_info."
        case .quote: return "Could not safely reconstruct this conversation. Open it in Mail for manual review."
        case .unknown: return "SMTP did not confirm acceptance. Do not retry automatically. Check with the provider."
        }
    }
    var errorDescription: String? { description }
}

enum MailPolicy {
    static func address(_ value: String) throws -> String {
        let pieces = value.split(separator: "@", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.+_-'%")
        guard pieces.count == 2, !pieces[0].isEmpty, pieces[0].utf8.count <= 64,
            value.utf8.count <= 254, pieces[0].unicodeScalars.allSatisfy(allowed.contains),
            !pieces[0].hasPrefix("."), !pieces[0].hasSuffix("."), !pieces[0].contains(".."),
            hostname(String(pieces[1]))
        else { throw AutomaticMailError.invalid }
        return value
    }

    // Accept a single address or one display name followed by an angle address.
    // In restricted mode, reject syntax we cannot unambiguously interpret.
    static func matchesMailbox(_ field: String?, address: String) -> Bool {
        guard let field, !field.contains("\r"), !field.contains("\n") else { return false }
        let value = field.trimmingCharacters(in: .whitespaces)
        if value == address { return true }
        let suffix = "<" + address + ">"
        guard value.hasSuffix(suffix) else { return false }
        var name = value.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
        if name.count >= 2, name.first == "\"", name.last == "\"" {
            name = String(name.dropFirst().dropLast())
        } else if name.contains(",") {
            return false
        }
        return !name.contains(where: { "@<>:;()[]\\\"".contains($0) })
    }

    static func hostname(_ value: String) -> Bool {
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && value.utf8.count <= 253
            && labels.allSatisfy { label in
                (1 ... 63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }
    }

}
actor MailAttempts {
    static let shared = MailAttempts()
    static let minuteLimit = 2
    static let dayLimit = 10
    private let defaults: UserDefaults
    private let key = "mailSubmissionAttempts"
    init(suite: String? = nil) {
        defaults = suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    private struct Entry: Codable {
        let id: UUID
        let date: Date
        var digest: Data?
    }

    // Retain the single-use token and rate charge. Only a proven pre-upload
    // failure permits the same content with a new, separately approved ID.
    func recordFailure(_ error: AutomaticMailError, id: UUID) {
        switch error {
        case .authenticationFailed, .transportConfiguration, .connectionFailed: break
        default: return
        }
        guard let data = defaults.data(forKey: key),
            var entries = try? JSONDecoder().decode([Entry].self, from: data),
            let index = entries.firstIndex(where: { $0.id == id })
        else { return }
        entries[index].digest = nil
        if let updated = try? JSONEncoder().encode(entries) { defaults.set(updated, forKey: key) }
    }

    func reserve(_ id: UUID, fingerprint: Data, dailyLimit: Int = MailAttempts.dayLimit, now: Date = Date()) throws {
        let saved = defaults.data(forKey: key) ?? Data("[]".utf8)
        var entries = try JSONDecoder().decode([Entry].self, from: saved).filter {
            now.timeIntervalSince($0.date) < 86400
        }
        let digest = Data(SHA256.hash(data: fingerprint))
        guard !entries.contains(where: { $0.id == id || $0.digest == digest }) else {
            throw AutomaticMailError.duplicate
        }
        guard entries.count < min(dailyLimit, Self.dayLimit),
            entries.filter({ now.timeIntervalSince($0.date) < 60 }).count < Self.minuteLimit
        else {
            throw AutomaticMailError.limit
        }
        entries.append(Entry(id: id, date: now, digest: digest))
        defaults.set(try JSONEncoder().encode(entries), forKey: key)
    }
}

/// An opt-in grant for an authenticated client, independent of the current MCP
/// connection. Neither a reported name nor a preview ID authenticates a caller.
final class RemoteMail: Sendable {
    static let shared = RemoteMail()
    struct Draft: Sendable {
        let id = UUID()
        let sender: String
        let recipient: String
        let subject: String
        let body: String
        let original: [NSAppleScript.Subroutine.Parameter]?
        let messageID: String?
        let author: String?
        let expires = ContinuousClock.now.advanced(by: .seconds(600))
        let outgoingUUID = UUID()
        var displayName: String?
        var nameUnavailable = false
        var recipientName: String?
        enum Plan: String {
            case disabled, verifyOnly, attemptAfterAcceptance, deniedByACL, alreadyPresent, skippedAfterFailedCheck
        }
        var sentCopyPlan = Plan.disabled
        var answeredPlan = Plan.disabled
        var fileSent: Bool { sentCopyPlan == .attemptAfterAcceptance }
        var checkSent: Bool {
            switch sentCopyPlan {
            case .disabled, .skippedAfterFailedCheck: false
            case .attemptAfterAcceptance, .verifyOnly, .alreadyPresent, .deniedByACL: true
            }
        }
        var markAnswered: Bool { answeredPlan == .attemptAfterAcceptance }
        var sentSkipReason: String?
        var answeredSkipReason: String?
        var wireMessage: Data?
        var sourceID: String?
        var replyText: String?
        var sourceDigest: Data?

        func validateReply(_ current: Draft) throws {
            guard let sourceID, sourceID == current.sourceID, let sourceDigest,
                sourceDigest == current.sourceDigest, messageID == current.messageID,
                sender == current.sender, recipient == current.recipient, author == current.author,
                subject == current.subject, displayName == current.displayName, body == current.body
            else { throw MailActionError.stale }
        }
    }
    enum ProfileError: LocalizedError, Equatable {
        case username, password, folder
        var errorDescription: String? {
            switch self {
            case .username:
                return
                    "Check the IMAP username (or SMTP username if blank). This build requires printable ASCII without line breaks."
            case .password:
                return
                    "Check App password. IMAP requires 1–1024 printable ASCII characters. Retype any dashes with the minus key and check for hidden characters or line breaks."
            case .folder:
                return
                    "Check Sent folder for control characters or excessive length. Leave it empty for automatic detection."
            }
        }
    }

    struct SMTPAccount: Sendable, Codable {
        let sender: String
        let host: String
        let port: Int
        let username: String
        let password: String
        var useAccountName = false
        var customName = ""
        var imap: MailIMAP.Settings?
        var neutralGreeting = false
        var profileID = UUID()

        func validate() throws {
            _ = try MailPolicy.address(sender)
            guard
                customName.isEmpty
                    || (!customName.contains("@") && customName.count <= 150
                        && !customName.contains(where: { "<>".contains($0) })
                        && !customName.unicodeScalars.contains(where: {
                            $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0)
                        }))
            else { throw AutomaticMailError.invalid }
            if let imap {
                guard MailPolicy.hostname(imap.host), imap.checkSent || imap.markAnswered else {
                    throw AutomaticMailError.invalid
                }
                do { _ = try MailIMAP.quoted(imap.username.isEmpty ? username : imap.username) } catch {
                    throw ProfileError.username
                }
                do { _ = try MailIMAP.quoted(password) } catch { throw ProfileError.password }
                if !imap.sentFolder.isEmpty {
                    do { _ = try MailIMAP.quoted(MailIMAP.mailboxName(imap.sentFolder)) } catch {
                        throw ProfileError.folder
                    }
                }
            }
            guard MailPolicy.hostname(host), [465, 587].contains(port),
                !username.isEmpty, username.utf8.count <= 320, !password.isEmpty,
                !username.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                !password.contains("\0")
            else { throw AutomaticMailError.invalid }
        }
        var endpoint: String { (port == 465 ? "smtps://" : "smtp://") + host + ":\(port)" }
    }

    /// The account and credential are supplied only in local settings, never by MCP.
    /// Rotate the grant on every edit so outstanding previews cannot switch routes.
    func configure(_ account: SMTPAccount, aliases: [String] = [], for client: String) throws {
        try account.validate()
        var primary = account
        primary.profileID = UUID()
        var profiles = [primary.sender.lowercased(): primary]
        for alias in aliases {
            _ = try MailPolicy.address(alias)
            let key = alias.lowercased()
            guard profiles[key] == nil else { throw AutomaticMailError.duplicateSender }
            profiles[key] = SMTPAccount(
                sender: alias,
                host: account.host,
                port: account.port,
                username: account.username,
                password: account.password,
                useAccountName: account.useAccountName,
                customName: account.customName,
                imap: account.imap,
                neutralGreeting: account.neutralGreeting,
                profileID: primary.profileID
            )
        }
        try state.withLock { [profiles] state in
            guard state.grant?.client == client else { throw AutomaticMailError.remoteDenied }
            guard state.accounts.keys.allSatisfy({ profiles[$0] == nil }) else {
                throw AutomaticMailError.duplicateSender
            }
            state.accounts.merge(profiles) { current, _ in current }
            state.grant = Grant(
                client: client,
                mode: state.grant?.mode ?? .confirm,
                dailyLimit: state.grant?.dailyLimit ?? 1
            )
            state.drafts.removeAll()
        }
    }

    var senders: [String] { state.withLock { $0.accounts.keys.sorted() } }
    func removeAccount(_ sender: String) {
        state.withLock { state in
            guard let grant = state.grant else { return }
            guard state.accounts.removeValue(forKey: sender.lowercased()) != nil else { return }
            state.auth.removeValue(forKey: sender.lowercased())
            state.imapAuth.removeValue(forKey: sender.lowercased())
            if state.accounts.isEmpty {
                state = State()
                return
            }
            state.grant = Grant(client: grant.client, mode: grant.mode, dailyLimit: grant.dailyLimit)
            state.drafts.removeAll()
        }
    }

    func smtpAccount(_ sender: String, grant: Grant) throws -> SMTPAccount {
        try state.withLock { state in
            guard state.grant == grant else { throw AutomaticMailError.remoteDenied }

            guard let account = state.accounts[sender.lowercased()] else { throw AutomaticMailError.missingAccount }
            return account
        }
    }

    enum DeliveryMode: String, Sendable {
        case confirm, repliesOnly, unrestricted

        func validate(author: String?, recipient: String) throws {
            if self == .repliesOnly && author != recipient {
                throw MailError.invalidArgument("This client may only reply to the original author.")
            }
        }
    }

    struct Grant: Equatable, Sendable {
        let client: String
        let mode: DeliveryMode
        var unattended: Bool { mode != .confirm }
        let dailyLimit: Int
        let generation = UUID()
    }
    private struct State: Sendable {
        var accounts: [String: SMTPAccount] = [:]
        var auth: [String: String] = [:]
        var imapAuth: [String: String] = [:]
        var grant: Grant?
        var drafts: [UUID: (Draft, ContinuousClock.Instant)] = [:]
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    let attempts: MailAttempts
    let smtp: @Sendable (SMTPAccount, Draft, Data) throws -> Void

    init(
        attempts: MailAttempts = .shared,
        smtp: @escaping @Sendable (SMTPAccount, Draft, Data) throws -> Void = { account, draft, bytes in
            try MailAutomation.checkAccess(for: "submitRemote")
            let endpoint = account.endpoint + (account.neutralGreeting ? "/client.invalid" : "")
            try MailSubmission.sendSMTP(
                endpoint: endpoint,
                username: account.username,
                password: account.password,
                sender: draft.sender,
                recipient: draft.recipient,
                data: bytes
            )
        }
    ) {
        self.smtp = smtp
        self.attempts = attempts
    }
    var clientID: String? { state.withLock { $0.grant?.client } }
    var dailyLimit: Int { state.withLock { $0.grant?.dailyLimit ?? MailAttempts.dayLimit } }
    var mode: DeliveryMode { state.withLock { $0.grant?.mode ?? .confirm } }
    var enabled: Bool { clientID != nil }
    func authorize(_ record: ClientRecord, mode: DeliveryMode = .confirm, dailyLimit: Int = MailAttempts.dayLimit) {
        guard record.isTrusted, !record.id.isEmpty else { return }
        state.withLock {
            $0 = State(
                grant: Grant(
                    client: record.id,
                    mode: mode,
                    dailyLimit: min(MailAttempts.dayLimit, max(1, dailyLimit))
                )
            )
        }
    }
    func revoke(_ id: String) {
        state.withLock { if $0.grant?.client == id { $0 = State() } }
    }
    func disable() { state.withLock { $0 = State() } }

    func routes() -> [String: String]? {
        let client = ToolCallContext.trustedRecordID
        return state.withLock { state in
            guard let client, state.grant?.client == client else { return nil }
            return Dictionary(uniqueKeysWithValues: state.accounts.keys.map { ($0, state.auth[$0] ?? "untested") })
        }
    }

    func imapStatus(_ sender: String) -> String? {
        let client = ToolCallContext.trustedRecordID
        return state.withLock { state in
            let key = sender.lowercased()
            guard let client, state.grant?.client == client, state.accounts[key]?.imap != nil else { return nil }
            return state.imapAuth[key] ?? "untested"
        }
    }

    func recordAuthentication(_ result: String, sender: String, grant: Grant, imap: Bool = false) {
        state.withLock { state in
            guard state.grant == grant else { return }
            guard let profile = state.accounts[sender.lowercased()] else { return }
            for (key, address) in state.accounts where address.profileID == profile.profileID {
                if imap { state.imapAuth[key] = result } else { state.auth[key] = result }
            }
        }
    }

    func access() throws -> Grant {
        guard let id = ToolCallContext.trustedRecordID, let grant = state.withLock({ $0.grant }),
            id == grant.client
        else { throw AutomaticMailError.remoteDenied }
        return grant
    }
    func check(_ grant: Grant) throws {
        guard state.withLock({ $0.grant == grant }) else { throw AutomaticMailError.remoteDenied }
    }
    func insert(_ draft: Draft, grant: Grant, now: ContinuousClock.Instant = .now) throws {
        try state.withLock { store in
            guard store.grant == grant else { throw AutomaticMailError.remoteDenied }
            store.drafts = store.drafts.filter { $0.value.1 > now }
            guard store.drafts.count < 16 else { throw AutomaticMailError.limit }
            store.drafts[draft.id] = (draft, now.advanced(by: .seconds(600)))
        }
    }
    func take(_ id: UUID, grant: Grant, now: ContinuousClock.Instant = .now) throws -> Draft {
        try state.withLock { store in
            guard store.grant == grant, let (draft, expires) = store.drafts.removeValue(forKey: id),
                expires > now
            else { throw AutomaticMailError.remoteExpired }
            return draft
        }
    }
}

/// A single, explicitly saved snapshot. The protected item contains the complete
/// route and its secret together, so editing defaults cannot redirect a login.
/// Loading requires an already authorized client. A snapshot never grants access.
enum MailAccountVault {
    enum Failure: LocalizedError, Equatable {
        case missingEntitlement, noSavedAccounts, unavailable

        var errorDescription: String? {
            switch self {
            case .missingEntitlement:
                return "This build lacks the required Keychain entitlement. Use a properly signed build of iMCP."
            case .noSavedAccounts:
                return "No SMTP accounts are saved in Keychain on this Mac."
            case .unavailable:
                return "Could not access the protected Keychain. Try again when your Mac is unlocked."
            }
        }
    }

    static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecMissingEntitlement: throw Failure.missingEntitlement
        default: throw Failure.unavailable
        }
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? LocalSocket.appBundleIdentifier) + ".smtp",
            kSecAttrAccount as String: "remote-mail",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func save(_ bytes: Data) throws {
        var item = query
        item[kSecValueData as String] = bytes
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(query as CFDictionary, [kSecValueData as String: bytes] as CFDictionary))
        } else {
            try check(status)
        }
    }

    static func read() throws -> Data {
        var item = query
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { throw Failure.noSavedAccounts }
        try check(status)
        guard let data = result as? Data else { throw Failure.unavailable }
        return data
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}

extension RemoteMail {
    private struct Snapshot: Codable {
        let client: String
        let issuedAt: Date
        let accounts: [SMTPAccount]
    }

    func snapshot(for record: ClientRecord) throws -> Data {
        let accounts = try state.withLock { state in
            guard record.isTrusted, state.grant?.client == record.id, !state.accounts.isEmpty
            else { throw AutomaticMailError.remoteDenied }
            return Array(state.accounts.values)
        }
        return try JSONEncoder().encode(Snapshot(client: record.id, issuedAt: record.issuedAt, accounts: accounts))
    }

    func restore(_ bytes: Data, for record: ClientRecord) throws {
        let saved = try JSONDecoder().decode(Snapshot.self, from: bytes)
        guard record.isTrusted, saved.client == record.id, saved.issuedAt == record.issuedAt, !saved.accounts.isEmpty
        else { throw AutomaticMailError.remoteDenied }
        var profiles: [String: SMTPAccount] = [:]
        for account in saved.accounts {
            try account.validate()
            guard profiles.updateValue(account, forKey: account.sender.lowercased()) == nil
            else { throw AutomaticMailError.duplicateSender }
        }
        try state.withLock { [profiles] state in
            guard state.grant?.client == record.id, state.accounts.isEmpty else {
                throw AutomaticMailError.remoteDenied
            }
            state = State(
                accounts: profiles,
                grant: Grant(
                    client: record.id,
                    mode: state.grant?.mode ?? .confirm,
                    dailyLimit: state.grant?.dailyLimit ?? 1
                )
            )
        }
    }
}
