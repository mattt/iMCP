import AppKit
import Foundation
import Envelope
import OSLog

private let log = Logger.service("mail")

extension Notification.Name {
    /// Posted after someone grants iMCP access to the Mail folder.
    static let mailFolderAccessGranted = Notification.Name("me.mattt.iMCP.mailFolderAccessGranted")
    /// Posted after the offer of account info from `~/Library/Accounts` is made, so Settings can stop pointing it out.
    static let mailAccountDetailsOfferChanged = Notification.Name("me.mattt.iMCP.mailAccountDetailsOfferChanged")
}

private let defaultMailDirectoryURL = FileManager.userHomeDirectoryURL.appendingPathComponent("Library/Mail")
private let mailDirectoryBookmarkKey = "me.mattt.iMCP.mailDirectoryBookmark"
private let defaultLimit = 30
private let maximumLimit = 100

final class MailService: NSObject, Service, NSOpenSavePanelDelegate, Sendable {
    static let shared = MailService()

    /// The Mail folder to read when no folder is bookmarked.
    private let mailDirectoryURL: URL

    /// The store for the most recently resolved Mail folder URL.
    /// A store runs one operation at a time, so concurrent reads wait their turn.
    private let currentStore = OSAllocatedUnfairLock<Envelope.Store?>(initialState: nil)

    /// Which Mail accounts clients can read.
    let accountSelectionStore: MailAccountSelectionStore

    /// The optional grant, and the switch, that let iMCP show and share the descriptions and email addresses in `~/Library/Accounts`.
    let accountDetailsAccess: MailAccountDetailsAccess

    /// Creates a service for a Mail folder.
    /// - Parameters:
    ///   - mailDirectoryURL: The Mail folder to read when no folder is bookmarked.
    ///     The default is `~/Library/Mail`.
    ///   - defaults: Where the account selection and the account info setting are kept.
    init(mailDirectoryURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.mailDirectoryURL = mailDirectoryURL ?? defaultMailDirectoryURL
        self.accountSelectionStore = MailAccountSelectionStore(defaults: defaults)
        self.accountDetailsAccess = MailAccountDetailsAccess(defaults: defaults)
    }

    var isActivated: Bool {
        get async {
            let isActivated = canAccessDatabase
            log.debug("Mail service activation status: \(isActivated)")
            return isActivated
        }
    }

    /// Asks for the Mail folder when the index is not readable yet.
    ///
    /// After a successful Mail grant, it also asks for `~/Library/Accounts`
    /// when there is no grant for it, and granting it turns on account info from it,
    /// after a warning when that would change an address that clients see.
    /// Skipping that request changes nothing else.
    ///
    /// Activation reports failures in an alert and never throws.
    /// `mail_compose` needs no folder access,
    /// so a canceled or denied grant must leave the service on.
    func activate() async throws {
        guard !Task.isCancelled else { return }
        if canAccessDatabase {
            log.debug("Using the Mail index with the current grant")
            return
        }

        log.debug("Opening folder picker for the Mail folder")
        guard let selectedURL = await showFolderPicker() else { return }
        guard !Task.isCancelled else { return }

        do {
            try await withSecurityScopedAccess(selectedURL) { url in
                try await store(for: url).checkAccess()
                try Task.checkCancellation()
                try storeBookmark(for: url)
            }
            log.debug("Granted access to the Mail folder")
            if !accountDetailsAccess.isGranted,
                await MainActor.run(body: { accountDetailsAccess.requestGrantIfNeeded() })
            {
                await allowAccountDetails(confirming: MailAccountEmailChangeAlert.confirm)
            }
            await MainActor.run { NotificationCenter.default.post(name: .mailFolderAccessGranted, object: nil) }
        } catch is CancellationError {
            return
        } catch {
            log.error("Mail folder access failed: \(error.localizedDescription)")
            await showAlert(
                title: "Mail reading is unavailable",
                message: MailToolError(underlying: error).localizedDescription + " Composition is still available."
            )
        }
    }

    var tools: [Tool] {
        Tool(
            name: "mail_mailboxes_list",
            description:
                "List mailboxes in the local Mail index. Use each @id as the mailbox search filter. Account email is included when available; with account info from ~/Library/Accounts allowed in iMCP's Settings, the email can come from there, and the account description is included too. Requires folder access. Only the Mail accounts chosen in iMCP's Settings are included.",
            inputSchema: .object(
                properties: [:],
                additionalProperties: false
            ),
            annotations: .init(
                title: "List Mailboxes",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { _ in
            let mailboxes = try await self.withStore { store in try await store.mailboxes() }
            let selection = self.accountSelectionStore.selection
            _ = try selection.homeMailboxIDs(for: mailboxes)
            let shared = selection.sharedMailboxes(mailboxes)
            let details = self.accountDetailsAccess.storedDetails().byAccount

            log.debug("Successfully listed \(shared.count) of \(mailboxes.count) mailboxes")
            return [
                "@context": "https://schema.org",
                "@type": "ItemList",
                "itemListElement": Value.array(
                    shared.map { mailbox in
                        let info = mailbox.accountID.flatMap { details[MailAccountSelection.key(for: $0)] }
                        return mailbox.value(
                            accountEmail: MailAccountDetailsReader.email(map: mailbox.account?.email, details: info),
                            accountDescription: info?.description
                        )
                    }
                ),
            ]
        }

        Tool(
            name: "mail_messages_search",
            description:
                "Search local sender and subject metadata. Filters combine with AND; newest first. To get the next page, pass nextCursor as cursor with the same filters. Does not search bodies or download messages. Sync status is unknown; empty results do not prove the server mailbox is empty. Only the Mail accounts chosen in iMCP's Settings are included.",
            inputSchema: .object(
                properties: [
                    "sender": .string(
                        description: "Sender address substring"
                    ),
                    "subject": .string(
                        description: "Subject substring"
                    ),
                    "mailbox": .string(
                        description:
                            "The @id string from mail_mailboxes_list, for example \"V10:12\". Do not use the url field."
                    ),
                    "start": .string(
                        description:
                            "Start of the date range (inclusive). If timezone is omitted, local time is assumed. Date-only uses local midnight.",
                        format: .dateTime
                    ),
                    "end": .string(
                        description:
                            "End of the date range (exclusive). If timezone is omitted, local time is assumed. A date-only value includes that whole local day.",
                        format: .dateTime
                    ),
                    "isRead": .boolean(
                        description: "If true, fetch read messages; if false, unread; if omitted, fetch all"
                    ),
                    "limit": .integer(
                        description: "Maximum messages to return",
                        default: .int(defaultLimit),
                        minimum: 1,
                        maximum: maximumLimit
                    ),
                    "cursor": .string(
                        description: "The nextCursor value from a previous search with the same filters"
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Search Mail",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            log.debug("Starting mail search with arguments: \(arguments)")

            var request = Envelope.Message.FetchRequest()
            request.sender = try self.argument("sender", in: arguments, as: \.stringValue)
            request.subject = try self.argument("subject", in: arguments, as: \.stringValue)
            if let mailbox = arguments["mailbox"], !mailbox.isNull {
                request.mailboxID = try self.mailboxID(from: mailbox)
            }
            if let start = try self.argument("start", in: arguments, as: \.stringValue) {
                guard let parsed = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: start) else {
                    throw MailError.invalidArgument("start must be an ISO 8601 date")
                }
                request.startDate = Calendar.current.normalizedStartDate(
                    from: parsed.date,
                    isDateOnly: parsed.isDateOnly
                )
            }
            if let end = try self.argument("end", in: arguments, as: \.stringValue) {
                guard let parsed = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: end) else {
                    throw MailError.invalidArgument("end must be an ISO 8601 date")
                }
                request.endDate = Calendar.current.normalizedEndDate(
                    from: parsed.date,
                    isDateOnly: parsed.isDateOnly
                )
            }
            request.isRead = try self.argument("isRead", in: arguments, as: \.boolValue)
            request.limit = try self.argument("limit", in: arguments, as: \.intValue) ?? defaultLimit
            if let cursor = try self.argument("cursor", in: arguments, as: \.stringValue) {
                guard let parsed = Envelope.Message.FetchRequest.Cursor(cursor) else {
                    throw MailError.invalidArgument("cursor must be a nextCursor value from mail_messages_search")
                }
                request.cursor = parsed
            }

            let fetchRequest = request
            let selection = self.accountSelectionStore.selection
            return try await self.withStore { store in
                // The mailbox list and the search read the same snapshot of the index.
                try await store.withSnapshot { snapshot in
                    let mailboxes = try snapshot.mailboxes()
                    if let mailboxID = fetchRequest.mailboxID {
                        try selection.require(mailbox: mailboxID, in: mailboxes)
                    }
                    var scoped = fetchRequest
                    scoped.homeMailboxIDs = try selection.homeMailboxIDs(for: mailboxes)
                    return try snapshot.search(scoped)
                }
            }.value
        }

        Tool(
            name: "mail_messages_read",
            description:
                "Read local MIME content by a returned message identifier. HTML is returned as labeled data; remote content is never loaded. Attachments are listed without their content; isStoredSeparately marks parts that Mail keeps outside the message file. Only the Mail accounts chosen in iMCP's Settings are included.",
            inputSchema: .object(
                properties: [
                    "id": .string(
                        description: "Message identifier from mail_messages_search"
                    )
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Read Mail",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            guard let id = try self.argument("id", in: arguments, as: \.stringValue),
                let identifier = Envelope.Message.Identifier(id)
            else {
                throw MailError.invalidArgument("id must be an identifier from mail_messages_search")
            }

            // The store closes its database connection before it reads the message file.
            let homeMailboxID = identifier.homeMailboxID
            let selection = self.accountSelectionStore.selection
            let content = try await self.withStore { store in
                let mailboxes = try await store.mailboxes()
                _ = try selection.homeMailboxIDs(for: mailboxes)
                try selection.require(messageIn: homeMailboxID, in: mailboxes)
                return try await store.readMessage(identifier) { file in
                    try Envelope.Content(emlx: file.data, expectedMessageID: file.message.messageID)
                }
            }
            return content.value(for: identifier)
        }

        Tool(
            name: "mail_compose",
            description: "Open a compose URL in the default email app. Does not save or send a message.",
            inputSchema: .object(
                properties: [
                    "to": .string(
                        description: "Comma-separated recipient addresses"
                    ),
                    "cc": .string(
                        description: "Comma-separated CC addresses"
                    ),
                    "bcc": .string(
                        description: "Comma-separated BCC addresses"
                    ),
                    "subject": .string(),
                    "body": .string(
                        description: "Plain-text body"
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Compose Mail",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: true
            )
        ) { arguments in
            let composition = MailComposition(
                to: try self.argument("to", in: arguments, as: \.stringValue),
                cc: try self.argument("cc", in: arguments, as: \.stringValue),
                bcc: try self.argument("bcc", in: arguments, as: \.stringValue),
                subject: try self.argument("subject", in: arguments, as: \.stringValue),
                body: try self.argument("body", in: arguments, as: \.stringValue)
            )

            log.debug("Opening a compose URL in the default email app")
            try composition.open(using: NSWorkspace.shared.open)

            return [
                "@context": "https://schema.org",
                "@type": "CommunicateAction",
                "description": "Opened the compose URL in the default email app. No message was saved or sent by iMCP.",
            ]
        }
    }

    /// Turns on account info after the person has granted `~/Library/Accounts` during Mail setup,
    /// asking first when it would change an address that clients see.
    ///
    /// The switch stays off when the person cancels, or when iMCP can't tell whether addresses would change.
    func allowAccountDetails(confirming confirm: @MainActor ([MailAccountEmailChange]) -> Bool) async {
        do {
            let changes = try await emailChangesFromAccountDetails()
            if !changes.isEmpty, !(await confirm(changes)) { return }
            accountDetailsAccess.setDetailsAllowed(true)
        } catch {
            log.error("Leaving account info off; couldn't check for address changes: \(error.localizedDescription)")
        }
    }

    /// The accounts in the Mail index, with their account info when allowed, for Settings.
    func accountSummaries() async throws -> MailAccountList {
        let mailboxes = try await withStore { store in try await store.mailboxes() }
        let details = accountDetailsAccess.storedDetails()
        return MailAccountList(
            accounts: MailAccountDetailsReader.summaries(of: mailboxes, details: details.byAccount),
            details: details
        )
    }

    /// The accounts whose `account.email` would change if account info from `~/Library/Accounts` were turned on.
    ///
    /// This reads `Accounts4.sqlite` whether or not the switch is on, so call it only when the person is turning
    /// the switch on.
    ///
    /// - Throws: ``MailError/accountDetailsUnreadable`` unless the details loaded,
    ///   so that an unreadable database can't look like no changes.
    func emailChangesFromAccountDetails() async throws -> [MailAccountEmailChange] {
        let mailboxes = try await withStore { store in try await store.mailboxes() }
        guard case .loaded(let details) = accountDetailsAccess.readDetails() else {
            throw MailError.accountDetailsUnreadable
        }
        return MailAccountDetailsReader.emailChanges(of: mailboxes, details: details)
    }

    /// Returns an optional argument, or throws if it is present with the wrong type.
    private func argument<T>(
        _ name: String,
        in arguments: [String: Value],
        as transform: (Value) -> T?
    ) throws -> T? {
        guard let value = arguments[name], !value.isNull else { return nil }
        guard let result = transform(value) else {
            throw MailError.invalidArgument("\(name) has the wrong type")
        }
        return result
    }

    /// Returns the mailbox identifier from a `mail_mailboxes_list` `@id` string.
    func mailboxID(from value: Value) throws -> Envelope.Mailbox.ID {
        guard let string = value.stringValue, let id = Envelope.Mailbox.ID(string) else {
            throw MailError.invalidArgument(
                "mailbox must be an @id string from mail_mailboxes_list, for example \"V10:12\"; do not use the url field."
            )
        }
        return id
    }

    // MARK: - Database Access

    private var canAccessDatabase: Bool {
        // Status checks must not join Mail's SQLite locking protocol.
        // Schema and journal checks belong to explicit read requests.
        do {
            let root = try resolveBookmarkURL() ?? mailDirectoryURL
            return try withSecurityScopedAccess(root) { root in
                let location = try store(for: root).location()
                return FileManager.default.isReadableFile(atPath: location.indexURL.path)
            }
        } catch {
            return false
        }
    }

    /// Returns the store for a Mail folder URL,
    /// and replaces the current store when the URL changes.
    ///
    /// Envelope recommends a store created from the URL resolved from the bookmark.
    private func store(for root: URL) -> Envelope.Store {
        currentStore.withLock { current in
            if let current, current.root == root {
                return current
            }
            let store = Envelope.Store(root: root)
            current = store
            return store
        }
    }

    /// Runs an operation on the store inside the grant for the bookmarked folder,
    /// or at the default path when nothing is bookmarked.
    private func withStore<T>(_ operation: (Envelope.Store) async throws -> T) async throws -> T {
        do {
            let root = try resolveBookmarkURL() ?? mailDirectoryURL

            // Each store call finishes its database and file work before it returns,
            // so the grant must stay open until the operation returns.
            return try await withSecurityScopedAccess(root) { root in
                try await operation(store(for: root))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MailToolError(underlying: error)
        }
    }

    /// Returns the bookmarked Mail folder, or nil when no bookmark is stored.
    private func resolveBookmarkURL() throws -> URL? {
        guard let bookmarkData = UserDefaults.standard.data(forKey: mailDirectoryBookmarkKey) else {
            return nil
        }

        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if isStale {
                log.debug("Renewing the stale Mail folder bookmark")
                try withSecurityScopedAccess(url, storeBookmark)
            }
            return url
        } catch {
            log.error("Failed to resolve the Mail folder bookmark: \(error.localizedDescription)")
            throw MailError.accessExpired
        }
    }

    /// Runs an operation inside the security scope of a URL.
    /// URLs without a scope, such as the default path, run the operation as they are.
    private func withSecurityScopedAccess<T>(_ url: URL, _ operation: (URL) throws -> T) rethrows -> T {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        return try operation(url)
    }

    private func withSecurityScopedAccess<T>(
        _ url: URL,
        _ operation: (URL) async throws -> T
    ) async rethrows -> T {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        return try await operation(url)
    }

    private func storeBookmark(for url: URL) throws {
        let bookmarkData = try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(bookmarkData, forKey: mailDirectoryBookmarkKey)
        log.debug("Successfully created and stored bookmark")
    }

    // MARK: - UI

    /// Returns the selected Mail folder, or nil when the user dismisses the panel.
    @MainActor
    private func showFolderPicker() -> URL? {
        let openPanel = NSOpenPanel()
        openPanel.delegate = self
        openPanel.message =
            "Select ~/Library/Mail to read local mail. If access is canceled or denied, composition stays available."
        openPanel.prompt = "Grant Access"
        openPanel.directoryURL = mailDirectoryURL.deletingLastPathComponent()
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.showsHiddenFiles = true

        guard openPanel.runModal() == .OK, let url = openPanel.url else {
            return nil
        }
        guard isMailDirectory(url) else {
            showAlert(
                title: "Select ~/Library/Mail to enable reading",
                message: "Other folders and exported mail are unsupported. Composition remains available."
            )
            return nil
        }

        return url
    }

    @MainActor
    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    private func isMailDirectory(_ url: URL) -> Bool {
        return url.resolvingSymlinksInPath().path == mailDirectoryURL.resolvingSymlinksInPath().path
    }

    // NSOpenSavePanelDelegate method to constrain the selection to the Mail folder
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        return isMailDirectory(url)
    }
}

enum MailError: LocalizedError, CustomStringConvertible, Equatable {
    case invalidArgument(String)
    case accessExpired
    case folderNotReadable
    case composeFailed
    case accountDetailsUnreadable

    var description: String { localizedDescription }

    var errorDescription: String? {
        switch self {
        case .invalidArgument(let message):
            return "Invalid argument: \(message)"
        case .accessExpired:
            return "Mail folder access has expired. Switch Mail off and on to select the folder again."
        case .folderNotReadable:
            return
                "Mail folder access is unavailable. Switch Mail off and on to select ~/Library/Mail. Composition remains available."
        case .composeFailed:
            return "The default email app could not open the compose URL."
        case .accountDetailsUnreadable:
            return "iMCP can't read the accounts database in ~/Library/Accounts."
        }
    }
}

struct MailToolError: LocalizedError, CustomStringConvertible {
    let underlying: any Swift.Error

    var description: String { localizedDescription }

    var errorDescription: String? {
        switch underlying {
        case Envelope.MailError.mailboxNotFound:
            return
                "Invalid argument: mailbox does not exist in the local index. Use a current @id string from mail_mailboxes_list, for example \"V10:12\"; do not use the url field."
        case Envelope.Message.FetchRequest.ValidationError.limitOutOfRange:
            return "Invalid argument: limit must be 1 through 100"
        case Envelope.Message.FetchRequest.ValidationError.invalidDateRange:
            return "Invalid argument: start must be before end"
        case Envelope.MailError.indexNotFound:
            return
                "Mail access is unavailable: no local Envelope Index was found. Switch Mail off and on to select ~/Library/Mail."
        case Envelope.MailError.indexNotReadable:
            return
                "Mail access is unavailable. The index and its live WAL files must be readable. Switch Mail off and on to retry folder access."
        case Envelope.MailError.unsupportedJournalMode:
            return
                "Mail reading is unavailable because the index is not in WAL mode. iMCP will not change Mail's database settings."
        case Envelope.MailError.databaseBusy:
            return "Mail reading is busy. Try again later; iMCP does not wait for database locks."
        case Envelope.MailError.unsupportedMailbox:
            return "Unsupported mailbox storage mapping. Metadata search and composition remain available."
        default:
            return underlying.localizedDescription
        }
    }
}

// `UserDefaults` is documented as thread-safe, and the store only reads and writes one key.
extension MailAccountSelectionStore: @unchecked Sendable {}

extension Envelope.Account {
    /// The account as a JSON object for tool output.
    /// - Parameters:
    ///   - email: The address to report, which may come from `~/Library/Accounts`.
    ///   - description: What the person called the account.
    ///     The `description` key is left out when this is `nil`.
    func value(email: String?, description: String?) -> Value {
        var object: [String: Value] = [
            "@id": .string(id),
            "email": email.map(Value.string) ?? .null,
        ]
        if let description { object["description"] = .string(description) }
        return .object(object)
    }
}

extension Envelope.Mailbox {
    /// The mailbox as a JSON object for tool output.
    /// - Parameters:
    ///   - accountEmail: The address to show for the mailbox's account.
    ///   - accountDescription: The description to show for the mailbox's account, if allowed.
    func value(accountEmail: String?, accountDescription: String?) -> Value {
        [
            "@id": .string(id.description),
            "name": name.map(Value.string) ?? .null,
            "url": url.map(Value.string) ?? .null,
            "account": account?.value(email: accountEmail, description: accountDescription) ?? .null,
        ]
    }
}

extension Envelope.Message {
    /// The record as a JSON object for tool output.
    var value: Value {
        [
            "@id": .string(id.description),
            // The string form of the home mailbox's `Mailbox.ID`, `store:rowID`.
            "mailbox": .string("\(id.store):\(id.mailboxID)"),
            "subject": subject.map(Value.string) ?? .null,
            "sender": [
                "email": sender.map(Value.string) ?? .null
            ],
            "dateReceived": .string(date.formatted(.iso8601)),
            "isRead": .bool(isRead),
        ]
    }
}

extension Envelope.Content {
    /// The content as a JSON object for tool output.
    func value(for identifier: Envelope.Message.Identifier) -> Value {
        [
            "@context": "https://schema.org",
            "@type": "EmailMessage",
            "@id": .string(identifier.description),
            "headers": .array(headers.map { ["name": .string($0.name), "value": .string($0.value)] }),
            "text": .string(body),
            "encodingFormat": .string(mediaType),
            "attachment": .array(attachments.map(\.value)),
        ]
    }
}

extension Envelope.Content.Attachment {
    /// The attachment as a JSON object for tool output.
    var value: Value {
        [
            "name": filename.map(Value.string) ?? .null,
            "encodingFormat": .string(mediaType),
            "isStoredSeparately": .bool(isStoredSeparately),
        ]
    }
}

extension Envelope.Store.SearchResult {
    var value: Value {
        Self.pageValue(records: records, nextCursor: nextCursor, indexedMessageCount: indexedMessageCount)
    }

    /// Returns the value of one page of search results.
    ///
    /// When `indexedMessageCount` is `nil`,
    /// the scope count is unavailable because it passed the time limit.
    static func pageValue(
        records: [Envelope.Message],
        nextCursor: Envelope.Message.FetchRequest.Cursor?,
        indexedMessageCount: Int?
    ) -> Value {
        let description: String
        switch indexedMessageCount {
        case 0:
            description =
                "No messages are indexed locally in the selected scope. The mailbox may be empty or Mail may not have indexed it yet. Open Mail to check account sync."
        case nil:
            description =
                "The number of indexed messages in the selected scope could not be counted within the time limit, so the count is unavailable. Sync status and server message counts are unavailable."
        default:
            description =
                "The count covers locally indexed messages in the selected scope before search filters and pagination. Sync status and server message counts are unavailable."
        }
        return [
            "@context": "https://schema.org",
            "@type": "ItemList",
            "itemListElement": .array(records.map(\.value)),
            "nextCursor": nextCursor.map { .string($0.description) } ?? .null,
            "localIndex": [
                "indexedMessageCount": indexedMessageCount.map { Value.int($0) } ?? .null,
                "syncStatus": "unknown",
                "description": .string(description),
            ],
        ]
    }
}

/// A draft that the default email app opens from a `mailto` URL.
struct MailComposition {
    /// Comma-separated recipient addresses.
    var to: String?
    var cc: String?
    var bcc: String?
    var subject: String?
    /// Plain-text body. Line breaks of any kind become CRLF in the URL.
    var body: String?

    var url: URL {
        get throws {
            let forbidden = CharacterSet.controlCharacters.union(.newlines)
            for field in [to, cc, bcc, subject].compactMap({ $0 }) {
                guard !field.unicodeScalars.contains(where: forbidden.contains) else {
                    throw MailError.invalidArgument(
                        "recipients and subject must not contain line breaks or control characters"
                    )
                }
            }

            let body = body?
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\n", with: "\r\n")
            let fields = [("cc", cc), ("bcc", bcc), ("subject", subject), ("body", body)]
                .compactMap { name, value in value.map { name + "=" + Self.encode($0) } }
            let recipients = (to ?? "")
                .split(separator: ",", omittingEmptySubsequences: false)
                .map { Self.encode(String($0)) }
                .joined(separator: ",")

            let query = fields.isEmpty ? "" : "?" + fields.joined(separator: "&")
            guard let url = URL(string: "mailto:" + recipients + query) else {
                throw MailError.composeFailed
            }
            return url
        }
    }

    /// Opens the draft. The opener returns whether an app accepted the URL.
    func open(using opener: (URL) -> Bool) throws {
        guard opener(try url) else {
            throw MailError.composeFailed
        }
    }

    /// Encodes everything but RFC 3986 unreserved characters,
    /// so no part of a field can act as a `mailto` delimiter.
    private static func encode(_ text: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
        )
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}
