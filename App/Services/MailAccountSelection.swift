import Envelope
import Foundation
import OSLog

private let log = Logger.service("mail")

/// A mailbox as the account selection sees it.
protocol MailAccountOwned {
    var mailboxID: Envelope.Mailbox.ID { get }
    /// The identifier of the account that owns the mailbox, if Mail records one.
    var accountID: String? { get }
    /// The account's email address as `mail_mailboxes_list` reports it in `account.email`, if Mail records one.
    var accountEmail: String? { get }
}

extension Envelope.Mailbox: MailAccountOwned {
    var mailboxID: Envelope.Mailbox.ID { id }
    var accountID: String? { account?.id }
    var accountEmail: String? { account?.email }
}

/// Which Mail accounts iMCP shares with clients.
///
/// By default, iMCP shares every account, including accounts added later.
/// Turning off "Show new accounts automatically" in Settings
/// hides accounts that iMCP hasn't seen before until someone selects them.
/// Accounts are tracked by identifier, so renaming an account doesn't change the choices.
/// A mailbox without an account is shared only while new accounts are shown.
struct MailAccountSelection: Codable, Equatable {
    /// Whether an account that isn't in `selected` or `deselected` is shared.
    var showsNewAccounts = true
    private(set) var selected: Set<String> = []
    private(set) var deselected: Set<String> = []

    private enum CodingKeys: String, CodingKey {
        case showsNewAccounts
        case selected
        case deselected
    }

    init(showsNewAccounts: Bool = true, selected: Set<String> = [], deselected: Set<String> = []) {
        self.showsNewAccounts = showsNewAccounts
        self.selected = Set(selected.map(Self.key(for:)))
        self.deselected = Set(deselected.map(Self.key(for:)))
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A stored value with none of the known keys is corrupt, not a first run,
        // so it must not decode to the default, which shares every account.
        var sawKnownKey = false
        if let shows = try container.decodeIfPresent(Bool.self, forKey: .showsNewAccounts) {
            showsNewAccounts = shows
            sawKnownKey = true
        }
        if let selected = try container.decodeIfPresent(Set<String>.self, forKey: .selected) {
            self.selected = Set(selected.map(Self.key(for:)))
            sawKnownKey = true
        }
        if let deselected = try container.decodeIfPresent(Set<String>.self, forKey: .deselected) {
            self.deselected = Set(deselected.map(Self.key(for:)))
            sawKnownKey = true
        }
        guard sawKnownKey else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "no known keys")
            )
        }
    }

    /// The form of an account identifier that the selection compares:
    /// the uppercase form of a UUID string, or the identifier itself.
    ///
    /// Mailbox URLs don't use one case for the account UUID.
    static func key(for accountID: String) -> String {
        UUID(uuidString: accountID)?.uuidString ?? accountID
    }

    func isSelected(_ accountID: String) -> Bool {
        let key = Self.key(for: accountID)
        // This deliberately checks `deselected` first, unlike `CalendarSelection`,
        // so that corrupt or overlapping data fails closed and shares less, not more.
        if deselected.contains(key) { return false }
        if selected.contains(key) { return true }
        return showsNewAccounts
    }

    func isShared<M: MailAccountOwned>(_ mailbox: M) -> Bool {
        guard let accountID = mailbox.accountID else { return showsNewAccounts }
        return isSelected(accountID)
    }

    mutating func setSelected(_ isSelected: Bool, for accountID: String) {
        let key = Self.key(for: accountID)
        if isSelected {
            selected.insert(key)
            deselected.remove(key)
        } else {
            deselected.insert(key)
            selected.remove(key)
        }
    }

    /// Changes whether new accounts are shared,
    /// keeping every account in `accountIDs` as it is now.
    mutating func setShowsNewAccounts(_ shows: Bool, existing accountIDs: [String]) {
        for accountID in accountIDs {
            setSelected(isSelected(accountID), for: accountID)
        }
        showsNewAccounts = shows
    }

    func sharedMailboxes<M: MailAccountOwned>(_ mailboxes: [M]) -> [M] {
        mailboxes.filter(isShared)
    }

    /// The mailboxes that a search can return messages from.
    ///
    /// - Returns: `nil` when every mailbox is shared, so the search isn't filtered,
    ///   or the identifiers of the shared mailboxes.
    /// - Throws: ``MailAccountSelectionError/noAccountsShared``
    ///   when the index has mailboxes and none of them is shared.
    func homeMailboxIDs<M: MailAccountOwned>(for mailboxes: [M]) throws -> Set<Envelope.Mailbox.ID>? {
        let shared = sharedMailboxes(mailboxes)
        if shared.count == mailboxes.count { return nil }
        if shared.isEmpty { throw MailAccountSelectionError.noAccountsShared }
        return Set(shared.map(\.mailboxID))
    }

    /// Throws unless a mailbox that a client named is shared.
    ///
    /// A mailbox that isn't shared throws the error that Envelope throws for a mailbox that doesn't exist,
    /// so a client can't tell a hidden mailbox from a missing one.
    /// A mailbox that isn't in `mailboxes` passes, so that Envelope reports that it doesn't exist.
    func require<M: MailAccountOwned>(mailbox id: Envelope.Mailbox.ID, in mailboxes: [M]) throws {
        guard let mailbox = mailboxes.first(where: { $0.mailboxID == id }), !isShared(mailbox) else { return }
        throw Envelope.MailError.mailboxNotFound
    }

    /// Throws unless the home mailbox of a message is shared.
    ///
    /// A message in a mailbox that isn't shared throws the error that Envelope throws for a message that doesn't exist.
    /// A mailbox that isn't in `mailboxes` passes, so that Envelope reports that the message doesn't exist.
    func require<M: MailAccountOwned>(messageIn id: Envelope.Mailbox.ID, in mailboxes: [M]) throws {
        guard let mailbox = mailboxes.first(where: { $0.mailboxID == id }), !isShared(mailbox) else { return }
        throw Envelope.MailError.messageNotFound
    }
}

enum MailAccountSelectionError: LocalizedError, CustomStringConvertible, Equatable {
    case noAccountsShared

    /// The message, so that an error thrown outside `MailToolError` still reads as text, as `MailError` does.
    var description: String { localizedDescription }

    private static let guidance = "The person using iMCP can choose accounts in Settings, under Mail."

    var errorDescription: String? {
        switch self {
        case .noAccountsShared:
            return "No Mail accounts are shared with iMCP. " + Self.guidance
        }
    }
}

/// Keeps the account selection in `UserDefaults`.
struct MailAccountSelectionStore {
    static let key = "mailAccountSelection"

    var defaults: UserDefaults = .standard

    var selection: MailAccountSelection {
        get {
            // A missing key is a first run: share everything.
            // A value that isn't data, or doesn't decode, is corrupt: share no accounts until it's set again.
            guard let object = defaults.object(forKey: Self.key) else {
                return MailAccountSelection()
            }
            guard let data = object as? Data else {
                log.error(
                    "Mail account selection is not data; sharing no accounts until updated: \(String(describing: type(of: object)), privacy: .public)"
                )
                return MailAccountSelection(showsNewAccounts: false)
            }
            do {
                return try JSONDecoder().decode(MailAccountSelection.self, from: data)
            } catch {
                log.error(
                    "Failed to decode the Mail account selection; sharing no accounts until updated: \(error.localizedDescription, privacy: .public)"
                )
                return MailAccountSelection(showsNewAccounts: false)
            }
        }
        nonmutating set {
            do {
                defaults.set(try JSONEncoder().encode(newValue), forKey: Self.key)
            } catch {
                log.error(
                    "Failed to encode the Mail account selection: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }
}
