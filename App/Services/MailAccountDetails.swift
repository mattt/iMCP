import AppKit
import Foundation
import OSLog
import SQLite3

private let log = Logger.service("mail")

/// A Mail account as Settings lists it.
struct MailAccountSummary: Identifiable, Equatable, Sendable {
    /// The account's identifier in the form that ``MailAccountSelection/key(for:)`` returns.
    let id: String
    /// What the person called the account, when iMCP is allowed to read it and found one.
    let description: String?
    /// The address that `mail_mailboxes_list` reports in `account.email`:
    /// the one from `~/Library/Accounts` while account info is allowed and has one, otherwise Mail's.
    let email: String?
}

/// What `Accounts4.sqlite` says about an account.
struct MailAccountInfo: Equatable, Sendable {
    let description: String?
    let email: String?
}

/// What iMCP knows about account details, which are descriptions and email addresses.
enum MailAccountDetails: Equatable, Sendable {
    /// The person hasn't allowed account details, or hasn't granted ~/Library/Accounts.
    case notAllowed
    /// Account details are allowed, but the accounts database can't be read.
    case unreadable
    /// The details, by `MailAccountSelection.key(for:)` of the identifier.
    case loaded([String: MailAccountInfo])

    /// The details, or none.
    var byAccount: [String: MailAccountInfo] {
        if case .loaded(let details) = self { return details }
        return [:]
    }
}

/// The accounts in the Mail index, and whether their details could be read.
struct MailAccountList: Equatable, Sendable {
    let accounts: [MailAccountSummary]
    let details: MailAccountDetails
}

/// An account whose `account.email` would change when account info is turned on.
struct MailAccountEmailChange: Equatable, Sendable {
    /// The account's identifier in the form that ``MailAccountSelection/key(for:)`` returns.
    let accountID: String
    /// The account's description, or its identifier when it has none.
    let name: String
    /// The address that clients see now.
    let current: String
    /// The address that clients would see.
    let new: String
}

/// The confirmation that Settings and Mail setup show before account info changes an address that clients see.
enum MailAccountEmailChangeAlert {
    /// Lists the addresses that would change and asks whether to go on.
    /// - Returns: `true` when the person chooses `Turn On`.
    @MainActor
    static func confirm(_ changes: [MailAccountEmailChange]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Change the email addresses that MCP clients see?"
        alert.informativeText =
            "Using account info from ~/Library/Accounts changes account.email in mail_mailboxes_list for these accounts:\n\n"
            + changes.map { "\($0.name): \($0.current) → \($0.new)" }.joined(separator: "\n")
            + "\n\nClients that rely on the current addresses may behave differently."
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// The descriptions and email addresses that macOS keeps for accounts.
///
/// macOS keeps the accounts that Internet Accounts and Mail set up in `~/Library/Accounts/Accounts4.sqlite`.
/// A Mail account's identifier there matches the UUID in its mailbox URLs.
/// iCloud and Gmail IMAP accounts are child rows without a description or username of their own,
/// so they take their parent's, which is usually the address.
enum MailAccountDetailsReader {
    /// Reads the account details, by ``MailAccountSelection/key(for:)`` of the identifier.
    ///
    /// The database is opened read-only.
    /// - Returns: The details of the accounts that have a description or an email address,
    ///   possibly none, or `nil` when the database can't be opened, doesn't have the expected columns,
    ///   or can't be read to the end.
    static func read(databaseURL: URL) -> [String: MailAccountInfo]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            log.notice("The accounts database can't be opened.")
            return nil
        }
        // Wait briefly for a writer instead of reading nothing. Any other failure ends the read with `nil`.
        sqlite3_busy_timeout(db, 100)
        let sql = """
            SELECT a.ZIDENTIFIER, a.ZACCOUNTDESCRIPTION, p.ZACCOUNTDESCRIPTION, a.ZUSERNAME, p.ZUSERNAME
            FROM ZACCOUNT a LEFT JOIN ZACCOUNT p ON p.Z_PK = a.ZPARENTACCOUNT
            WHERE a.ZIDENTIFIER IS NOT NULL
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            log.notice(
                "The accounts database can't be read: \(sqlite3_errcode(db)) \(String(cString: sqlite3_errmsg(db)), privacy: .public)"
            )
            return nil
        }

        func text(_ column: Int32) -> String? {
            guard let pointer = sqlite3_column_text(statement, column) else { return nil }
            let value = String(cString: pointer).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }

        func address(_ column: Int32) -> String? {
            guard let value = text(column), value.contains("@") else { return nil }
            return value
        }

        var details: [String: MailAccountInfo] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            defer { result = sqlite3_step(statement) }
            guard let identifier = text(0) else { continue }
            let info = MailAccountInfo(description: text(1) ?? text(2), email: address(3) ?? address(4))
            guard info.description != nil || info.email != nil else { continue }
            details[MailAccountSelection.key(for: identifier)] = info
        }
        // Partial details would let the address-change warning miss a change, so a failed read returns nothing.
        guard result == SQLITE_DONE else {
            log.error(
                "Reading the accounts database stopped early: \(sqlite3_errcode(db)) \(String(cString: sqlite3_errmsg(db)), privacy: .public)"
            )
            return nil
        }
        return details
    }

    /// The email address for `account.email`: the one from `~/Library/Accounts` when there is one,
    /// otherwise the one in Mail's account map.
    static func email(map: String?, details: MailAccountInfo?) -> String? {
        details?.email ?? map
    }

    /// The email address in Mail's account map for each account, by ``MailAccountSelection/key(for:)``.
    private static func mapEmails<M: MailAccountOwned>(of mailboxes: [M]) -> [String: String] {
        var emails: [String: String] = [:]
        for mailbox in mailboxes {
            guard let key = mailbox.accountID.map(MailAccountSelection.key(for:)) else { continue }
            // All mailboxes of an account share its email, so the first one that has it will do.
            if emails[key] == nil, let email = mailbox.accountEmail { emails[key] = email }
        }
        return emails
    }

    /// The accounts whose address would change to a different address with the details.
    ///
    /// An account that has no address now, or none in the details, or the same one, isn't listed.
    static func emailChanges<M: MailAccountOwned>(
        of mailboxes: [M],
        details: [String: MailAccountInfo]
    ) -> [MailAccountEmailChange] {
        mapEmails(of: mailboxes).compactMap { key, current in
            guard let new = details[key]?.email, new != current else { return nil }
            return MailAccountEmailChange(
                accountID: key,
                name: details[key]?.description ?? key,
                current: current,
                new: new
            )
        }
        .sorted(byLocalizedName: \.name, tieBreaker: \.accountID)
    }

    /// The accounts that own the mailboxes, with their details,
    /// in Finder order of description, or of identifier for an account without one.
    ///
    /// Mailboxes without an account aren't listed.
    static func summaries<M: MailAccountOwned>(
        of mailboxes: [M],
        details: [String: MailAccountInfo]
    ) -> [MailAccountSummary] {
        let emails = mapEmails(of: mailboxes)
        let keys = Set(mailboxes.compactMap { $0.accountID.map(MailAccountSelection.key(for:)) })
        return keys.map {
            MailAccountSummary(
                id: $0,
                description: details[$0]?.description,
                email: email(map: emails[$0], details: details[$0])
            )
        }
        .sorted(byLocalizedName: { $0.description ?? $0.id }, tieBreaker: \.id)
    }
}

/// The optional, read-only grant of `~/Library/Accounts`, and the switch that lets iMCP read and share
/// account details: the descriptions and email addresses in `Accounts4.sqlite`.
///
/// iMCP runs in App Sandbox, so it can read the folder only after someone chooses it in an open panel.
/// The grant is separate from the Mail folder's, and declining it changes only the account details.
/// While the switch is off, no tool call or Settings reload reads `Accounts4.sqlite`,
/// and no description or address from it reaches Settings or a client.
/// Turning the switch off keeps the grant, so turning it on again doesn't ask again.
final class MailAccountDetailsAccess: NSObject, NSOpenSavePanelDelegate, @unchecked Sendable {
    static let bookmarkKey = "me.mattt.iMCP.accountsDirectoryBookmark"
    /// A `Bool` that is `false` until the person allows account details.
    static let detailsAllowedKey = "me.mattt.iMCP.accountDetailsAllowed"
    /// A `Bool` that is `false` until iMCP has offered account info, by asking for `~/Library/Accounts`
    /// or by the person dismissing the note in Settings.
    static let offeredKey = "me.mattt.iMCP.accountDetailsOffered"

    let accountsDirectoryURL: URL
    private let defaults: UserDefaults

    init(
        accountsDirectoryURL: URL = FileManager.userHomeDirectoryURL.appendingPathComponent("Library/Accounts"),
        defaults: UserDefaults = .standard
    ) {
        self.accountsDirectoryURL = accountsDirectoryURL
        self.defaults = defaults
    }

    var isGranted: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }

    /// Whether iMCP has a grant and the person has allowed account details.
    var areDetailsAllowed: Bool { isGranted && defaults.bool(forKey: Self.detailsAllowedKey) }

    /// Whether the offer has been made, so that Settings no longer points out the switch.
    var wasOffered: Bool { defaults.bool(forKey: Self.offeredKey) }

    /// Counts the offer as made, for good, and tells Settings to stop pointing out the switch.
    func markOffered() {
        defaults.set(true, forKey: Self.offeredKey)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .mailAccountDetailsOfferChanged, object: nil)
        }
    }

    /// Whether to point out the account info switch to someone who set up Mail before it existed.
    static func shouldOffer(isMailOn: Bool, isMailReadable: Bool, isGranted: Bool, wasOffered: Bool) -> Bool {
        isMailOn && isMailReadable && !isGranted && !wasOffered
    }

    /// Whether to point out the account info switch, given what iMCP stored.
    func shouldOffer(isMailOn: Bool, isMailReadable: Bool) -> Bool {
        Self.shouldOffer(
            isMailOn: isMailOn,
            isMailReadable: isMailReadable,
            isGranted: isGranted,
            wasOffered: wasOffered
        )
    }

    /// Turns the switch on or off. The grant stays either way.
    func setDetailsAllowed(_ allowed: Bool) {
        defaults.set(allowed, forKey: Self.detailsAllowedKey)
    }

    /// The account details, whether or not the switch is on, as long as there is a grant.
    ///
    /// This is for comparing the details with what clients see before the person turns the switch on.
    /// Tool calls and Settings use ``storedDetails()``.
    func readDetails() -> MailAccountDetails {
        guard let data = defaults.data(forKey: Self.bookmarkKey) else { return .notAllowed }
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            if isStale {
                log.debug("Renewing the stale accounts folder bookmark")
                // The old bookmark still resolved, so a failed renewal doesn't stop this read.
                do {
                    try storeBookmark(for: url)
                } catch {
                    log.error(
                        "Failed to renew the accounts folder bookmark: \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
            guard
                let details = MailAccountDetailsReader.read(databaseURL: url.appendingPathComponent("Accounts4.sqlite"))
            else {
                return .unreadable
            }
            return .loaded(details)
        } catch {
            log.error("Failed to resolve the accounts folder bookmark: \(error.localizedDescription, privacy: .public)")
            return .unreadable
        }
    }

    /// The account details while the switch is on.
    ///
    /// While it's off, or without a grant, this is ``MailAccountDetails/notAllowed``,
    /// and it touches neither the bookmark nor the database.
    func storedDetails() -> MailAccountDetails {
        guard areDetailsAllowed else { return .notAllowed }
        return readDetails()
    }

    /// Asks for `~/Library/Accounts` when iMCP has no grant for it. Returns whether iMCP has a grant afterwards.
    ///
    /// This doesn't change the switch.
    /// Showing the panel counts the offer as made, whatever the outcome.
    @MainActor
    func requestGrantIfNeeded() -> Bool {
        if isGranted { return true }
        markOffered()
        return requestAccess()
    }

    /// Asks for `~/Library/Accounts`. Returns whether a grant was stored.
    @MainActor
    private func requestAccess() -> Bool {
        let panel = NSOpenPanel()
        panel.delegate = self
        panel.message = "Select ~/Library/Accounts for additional account information."
        panel.prompt = "Allow"
        panel.directoryURL = accountsDirectoryURL.deletingLastPathComponent()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url, isAccountsDirectory(url) else { return false }
        do {
            try storeBookmark(for: url)
            return true
        } catch {
            log.error("Failed to store the accounts folder bookmark: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        isAccountsDirectory(url)
    }

    private func isAccountsDirectory(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path == accountsDirectoryURL.resolvingSymlinksInPath().path
    }

    private func storeBookmark(for url: URL) throws {
        let data = try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        defaults.set(data, forKey: Self.bookmarkKey)
    }
}
