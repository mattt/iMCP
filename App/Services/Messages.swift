import AppKit
import OSLog
import os
import SQLite3
import iMessage

private let log = Logger.service("messages")
private let messagesDirectoryPath = FileManager.userHomeDirectoryURL.appendingPathComponent("Library/Messages").path
private let messagesDatabasePath = messagesDirectoryPath + "/chat.db"
private let messagesDatabaseBookmarkKey: String = "me.mattt.iMCP.messagesDatabaseBookmark"
private let messagesAttachmentsBookmarkKey: String = "me.mattt.iMCP.messagesAttachmentsBookmark"
private let defaultLimit = 30
private let maxChatLimit = 200

/// Madrid can't filter conversations by name, so a query reads this many of the latest ones.
private let maxScannedChats = 2000

/// Madrid loads at most this many participants with each conversation.
private let maxLoadedParticipants = 100

/// Each participant that `messages_chats` filters by costs a database lookup.
private let maxChatParticipants = 100
private let defaultAttachmentMaxBytes = 25 * 1024 * 1024

/// The most messages that one `messages_fetch` call reads to find those that match `query` or `isRead`.
private let maxScannedMessages = 50_000

/// Files are served base64-encoded, so one read allocates several times the
/// file's size; the ceiling keeps a single call from taking the process down.
private let maxAttachmentMaxBytes = 100 * 1024 * 1024

final class MessageService: NSObject, Service, NSOpenSavePanelDelegate {
    static let shared = MessageService()

    /// Whether the once-per-launch warning about a grant on `chat.db` alone has been logged.
    /// Tool calls run concurrently, so the check-and-set is guarded.
    private let fileGrantWarningLogged = OSAllocatedUnfairLock(initialState: false)

    /// Set while the Attachments folder picker is on screen, so the shared
    /// panel delegate enables that folder for that panel alone.
    private var activePanelAcceptsAttachments = false

    /// Makes sure the database is reachable, asking for the Messages folder when nothing is
    /// granted yet. A grant on `chat.db` alone, as earlier versions requested, cannot reach
    /// the write-ahead log next to it, where Messages keeps everything since its last checkpoint,
    /// so the newest messages stay invisible for hours. This offers the folder in its place.
    ///
    /// Only the switch in the menu or in Settings calls this. Tool calls use `checkDatabaseAccess`.
    func activate() async throws {
        log.debug("Starting message service activation")

        if canAccessDatabaseAtDefaultPath {
            log.debug("Successfully activated using default database path")
            return
        }

        let grant = try? resolveBookmarkedGrant()
        var upgrading = false
        if canAccessDatabaseUsingBookmark {
            switch grant {
            case .directory:
                log.debug("Successfully activated using stored bookmark")
                // Existing installs already hold the Messages folder grant;
                // offer the Attachments grant they are missing. Dismissing
                // keeps the service on; only attachment reads stay limited.
                if UserDefaults.standard.data(forKey: messagesAttachmentsBookmarkKey) == nil {
                    await offerAttachmentsGrant()
                }
                return
            case .file:
                upgrading = true
            case nil:
                break
            }
        }

        log.debug("Opening folder picker for manual database selection")
        guard try await showDatabaseAccessAlert(upgrading: upgrading) else {
            // Keeping the old grant is a valid answer; the service stays on.
            if upgrading { return }
            throw DatabaseAccessError.userDeclinedAccess
        }

        guard let selectedURL = try await showFolderPicker() else {
            // Dismissing the picker is the same answer as Cancel on the alert.
            if upgrading { return }
            throw DatabaseAccessError.userDeclinedAccess
        }

        guard FileManager.default.isReadableFile(atPath: databaseURL(in: selectedURL).path) else {
            throw DatabaseAccessError.fileNotReadable
        }

        storeBookmark(for: selectedURL)

        // The Attachments subfolder needs a grant of its own (see
        // withAttachmentsGrantScope). Declining leaves only
        // messages_attachment_read unable to read files.
        if UserDefaults.standard.data(forKey: messagesAttachmentsBookmarkKey) == nil {
            await offerAttachmentsGrant()
        }

        log.debug("Successfully activated message service")
    }

    /// Throws unless the database is readable, without asking for access.
    ///
    /// A tool call can arrive when nobody is at the Mac,
    /// so it must not park the server behind an alert or a folder picker,
    /// and concurrent calls must not stack them.
    /// A grant on `chat.db` alone still works here, with a warning in the log.
    private func checkDatabaseAccess() throws {
        if canAccessDatabaseAtDefaultPath {
            return
        }
        guard UserDefaults.standard.data(forKey: messagesDatabaseBookmarkKey) != nil else {
            throw DatabaseAccessError.accessNotGranted
        }
        guard canAccessDatabaseUsingBookmark, let grant = try? resolveBookmarkedGrant() else {
            throw DatabaseAccessError.grantUnusable
        }
        guard case .file = grant else { return }
        let isFirstWarning = fileGrantWarningLogged.withLock { logged in
            defer { logged = true }
            return !logged
        }
        if isFirstWarning {
            log.warning(
                "The Messages grant covers chat.db alone, so messages since its last checkpoint are not visible. Switch Messages off and on in the iMCP menu to grant the Messages folder."
            )
        }
    }

    var isActivated: Bool {
        get async {
            // A grant on chat.db alone still serves tool calls, but the service is only fully set
            // up once the Messages folder is granted; until then the toggle offers the upgrade.
            var isActivated = canAccessDatabaseAtDefaultPath
            if case .directory = try? resolveBookmarkedGrant() {
                isActivated = isActivated || canAccessDatabaseUsingBookmark
            }
            // The Attachments grant is optional, but while it is missing
            // the toggle must keep calling activate(), whose directory
            // branch offers it — otherwise the remediation the read errors
            // and the README point at ("switch off and on") never runs.
            if !canAccessDatabaseAtDefaultPath, isActivated,
                UserDefaults.standard.data(forKey: messagesAttachmentsBookmarkKey) == nil
            {
                isActivated = false
            }
            log.debug("Message service activation status: \(isActivated)")
            return isActivated
        }
    }

    var tools: [Tool] {
        Tool(
            name: "messages_chats",
            description:
                "List conversations from the Messages app, newest activity first. Each has its @id (the chatId for messages_fetch), its name if it has one, its participants, and the date of its last message (lastMessageDate) if it has messages.",
            inputSchema: .object(
                properties: [
                    "query": .string(
                        description:
                            "Text in the conversation's name or in a participant's phone number or email. Searches the \(maxScannedChats) conversations with the latest activity; truncated is true if there are more and the limit wasn't reached"
                    ),
                    "participants": .array(
                        description:
                            "Participant handles (phone or email), up to \(maxChatParticipants). Lists only conversations that include every one of them. Phone numbers should use E.164 format",
                        items: .string(),
                        maxItems: maxChatParticipants
                    ),
                    "limit": .integer(
                        description: "Maximum conversations to return",
                        default: .int(defaultLimit),
                        minimum: 1,
                        maximum: maxChatLimit
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "List Conversations",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            try self.checkDatabaseAccess()

            // The grant must stay open until the last read: SQLite opens the write-ahead log lazily.
            let access = try self.openDatabase()
            defer { access.stop() }
            return try Self.conversations(from: arguments, in: access.database)
        }

        Tool(
            name: "messages_fetch",
            description:
                "Fetch messages from the Messages app. Each message names the conversation it belongs to (isPartOf). The first message from each conversation includes its name and participants; later messages give only its @id.",
            inputSchema: .object(
                properties: [
                    "participants": .array(
                        description:
                            "Participant handles (phone or email). Phone numbers should use E.164 format",
                        items: .string()
                    ),
                    "chatId": .string(
                        description:
                            "Conversation @id, from messages_chats or a message's isPartOf. Fetches only messages in that conversation"
                    ),
                    "start": .string(
                        description:
                            "Start of the date range (inclusive). If timezone is omitted, local time is assumed. Date-only uses local midnight.",
                        format: .dateTime
                    ),
                    "end": .string(
                        description:
                            "End of the date range (exclusive). If timezone is omitted, local time is assumed. A date-only value includes that whole day.",
                        format: .dateTime
                    ),
                    "query": .string(
                        description:
                            "Search term to filter messages by content. Searches the newest \(maxScannedMessages) messages that match the other arguments; truncated is true if there are more and the limit wasn't reached. To search the older ones, pass searchedBackTo from the result as end"
                    ),
                    "isRead": .boolean(
                        description:
                            "If true, fetch read messages; if false, unread incoming; if omitted, fetch all. Reads as many messages as query does"
                    ),
                    "limit": .integer(
                        description: "Maximum messages to return",
                        default: .int(defaultLimit)
                    ),
                    "attachments": .boolean(
                        description:
                            "List each message's attachments (attachment: name, encodingFormat, contentSize, @id for messages_attachment_read) and include messages that carry attachments but no text",
                        default: false
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Fetch Messages",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            log.debug("Starting message fetch with arguments: \(arguments)")
            try self.checkDatabaseAccess()

            let participants = try Self.participants(from: arguments["participants"])

            var requestedChatID: Chat.ID?
            if let value = arguments["chatId"], !value.isNull {
                guard let string = value.stringValue else {
                    throw ArgumentError.invalid("chatId has the wrong type")
                }
                requestedChatID = Chat.ID(rawValue: string)
            }

            // Either bound may be given alone; the other stays open.
            // chat.db stores dates as Int64 nanoseconds since 2001, so the open ends
            // use dates that fit, rather than Date.distantPast and Date.distantFuture.
            let calendar = Calendar.current
            func parsedDate(_ name: String) throws -> (date: Date, isDateOnly: Bool)? {
                guard let value = arguments[name], !value.isNull else { return nil }
                guard let string = value.stringValue else {
                    throw ArgumentError.invalid("\(name) has the wrong type")
                }
                guard let parsed = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: string)
                else {
                    throw ArgumentError.invalid("\(name) must be an ISO 8601 date")
                }
                return parsed
            }
            let start = try parsedDate("start")
                .map { calendar.normalizedStartDate(from: $0.date, isDateOnly: $0.isDateOnly) }
            let end = try parsedDate("end")
                .map { calendar.normalizedEndDate(from: $0.date, isDateOnly: $0.isDateOnly) }
            var dateRange: Range<Date>?
            if start != nil || end != nil {
                let lowerBound = start ?? Date(timeIntervalSinceReferenceDate: -9_000_000_000)
                let upperBound = end ?? Date(timeIntervalSinceReferenceDate: 9_000_000_000)
                // An end before the start matches nothing.
                dateRange = lowerBound ..< max(lowerBound, upperBound)
            }

            let (searchTerm, isReadFilter, limit, includeAttachments) = try Self.filters(from: arguments)

            // The grant must stay open until the last read: SQLite opens the write-ahead log lazily.
            let access = try self.openDatabase()
            defer { access.stop() }
            let db = access.database

            log.debug("Fetching handles for participants: \(participants)")
            let handles = try db.fetchParticipant(matching: participants)

            log.debug(
                "Fetching messages with date range: \(String(describing: dateRange)), limit: \(limit ?? -1)"
            )
            var predicates: [MessagePredicate] = []
            if let predicate = Self.participantPredicate(for: participants, matching: handles) {
                predicates.append(predicate)
            }
            if let requestedChatID {
                predicates.append(.chatID(requestedChatID))
            }
            if let dateRange {
                predicates.append(.dateRange(dateRange))
            }
            return try Self.messages(
                matching: .and(predicates),
                query: searchTerm,
                isRead: isReadFilter,
                limit: limit ?? defaultLimit,
                in: db,
                attachments: { includeAttachments ? try self.attachments(ofMessages: $0, in: access) : [:] }
            )
        }

        Tool(
            name: "messages_attachment_read",
            description:
                "Read one attachment of a message, by the @id messages_fetch lists with attachments=true: the file, base64-encoded, with its name, type and size",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The attachment @id"),
                    "maxBytes": .integer(
                        description: "Refuse files larger than this",
                        default: .int(defaultAttachmentMaxBytes),
                        minimum: 1,
                        maximum: maxAttachmentMaxBytes
                    ),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Read Message Attachment",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            try self.checkDatabaseAccess()
            guard let id = arguments["id"]?.stringValue, !id.isEmpty else {
                throw AttachmentError.missingID
            }
            // inputSchema is advertised, not enforced: a present maxBytes
            // of the wrong shape is an error, not a silent default.
            let maxBytes: Int
            switch arguments["maxBytes"] {
            case nil:
                maxBytes = defaultAttachmentMaxBytes
            case .int(let value):
                maxBytes = value
            case .double(let value):
                // JSON Schema counts 30.0 as a valid integer.
                guard let asInt = Int(exactly: value), value.rounded() == value else {
                    throw AttachmentError.maxBytesNotAnInteger
                }
                maxBytes = asInt
            default:
                throw AttachmentError.maxBytesNotAnInteger
            }
            guard maxBytes >= 1, maxBytes <= maxAttachmentMaxBytes else {
                throw AttachmentError.invalidMaxBytes(maxBytes, maxAttachmentMaxBytes)
            }
            return try self.readAttachment(id: id, maxBytes: maxBytes)
        }
    }

    /// The answer of `messages_fetch`: the newest messages that match the predicate and the filters.
    ///
    /// The database can't filter by text or read state, so this reads messages, newest first,
    /// until enough of them pass, or until it has read `maxScanned`.
    ///
    /// - Parameter attachments: Lists the attachments of the messages with these identifiers, by message.
    static func messages(
        matching predicate: MessagePredicate,
        query: String?,
        isRead: Bool?,
        limit: Int,
        maxScanned: Int = maxScannedMessages,
        in db: iMessage.Database,
        attachments: ([String]) throws -> [String: [[String: Value]]]
    ) throws -> [String: Value] {
        var messages: [[String: Value]] = []
        // Each chat is looked up once. The first message in a chat includes
        // the chat's details, and later messages refer to the chat by its @id.
        var conversations: Set<Chat.ID> = []

        // A message can arrive between two pages and move the ones after it into the next page.
        var scanned: Set<Message.ID> = []
        var oldestDate: Date?
        var offset = 0
        var hasMore = true
        let maxScanned = max(maxScanned, min(limit, Int(Int32.max) - 1))
        while hasMore, messages.count < limit, offset < maxScanned {
            try Task.checkCancellation()
            // Every page sorts the messages again, so pages grow to keep their number small.
            let count = min(max(limit, 1024, offset), maxScanned - offset)
            // The extra message at the end tells whether any are left.
            // The one at the start is the last one of the page before.
            let overlap = min(offset, 1)
            let fetched = try db.fetch(
                FetchRequest<Message>(predicate: predicate, limit: overlap + count + 1, offset: offset - overlap)
            )
            // Messages deleted since the page before move unread ones ahead of this page.
            // Stop there, so that the result says where to go on.
            if overlap == 1 {
                guard let first = fetched.first, scanned.contains(first.id) else { break }
            }
            hasMore = fetched.count > overlap + count
            offset += count
            let page = fetched.dropFirst(overlap).prefix(count).filter { !scanned.contains($0.id) }
            scanned.formUnion(page.map(\.id))
            oldestDate = page.last?.date ?? oldestDate
            let attachmentsByMessage = try attachments(page.map(\.id.rawValue))

            for message in page {
                guard messages.count < limit else { break }
                let attachments = attachmentsByMessage[message.id.rawValue] ?? []
                guard let text = text(message.text, hasAttachments: !attachments.isEmpty) else { continue }

                if let isRead {
                    guard message.isRead == isRead, isRead || !message.isFromMe else { continue }
                }
                if let query {
                    guard text.localizedCaseInsensitiveContains(query) else { continue }
                }

                let sender = message.isFromMe ? "me" : message.sender?.rawValue ?? "unknown"
                var object: [String: Value] = [
                    "@id": .string(message.id.description),
                    "sender": [
                        "@id": .string(sender)
                    ],
                    "text": .string(text),
                    "createdAt": .string(message.date.formatted(.iso8601)),
                    "isRead": .bool(message.isRead),
                ]
                if let readAt = message.readAt {
                    object["dateRead"] = .string(readAt.formatted(.iso8601))
                }
                if !attachments.isEmpty {
                    object["attachment"] = .array(attachments.map { .object($0) })
                }

                if let chatID = message.chatID {
                    if conversations.insert(chatID).inserted {
                        object["isPartOf"] = .object(try conversation(for: chatID, in: db))
                    } else {
                        object["isPartOf"] = ["@id": .string(chatID.rawValue)]
                    }
                }

                messages.append(object)
            }
        }

        log.debug("Fetched \(messages.count) messages from \(scanned.count)")
        var result: [String: Value] = [
            "@context": "https://schema.org",
            "@type": "Conversation",
            "hasPart": .array(messages.map { .object($0) }),
        ]
        if hasMore, messages.count < limit {
            result["truncated"] = true
            if let oldestDate {
                // `end` is exclusive and this has no fractions of a second,
                // so the next second keeps every message that isn't read yet.
                let end = Date(
                    timeIntervalSinceReferenceDate: oldestDate.timeIntervalSinceReferenceDate.rounded(.down) + 1
                )
                result["searchedBackTo"] = .string(end.formatted(.iso8601))
            }
        }
        return result
    }

    /// The answer of `messages_chats`.
    static func conversations(
        from arguments: [String: Value],
        in db: iMessage.Database
    ) throws -> [String: Value] {
        let query = try arguments.string("query")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let participants = try participants(from: arguments["participants"], maximum: maxChatParticipants)
        let limit = try arguments.integer("limit") ?? defaultLimit
        guard (1 ... maxChatLimit).contains(limit) else {
            throw ArgumentError.invalid("limit must be from 1 to \(maxChatLimit)")
        }

        // One person can have several handles, so each person is a filter of their own.
        // A person without a handle is an empty filter, which matches no conversation.
        let predicate = ChatPredicate.and(
            try Set(participants).map { participant in
                try Task.checkCancellation()
                return .participantHandles(Set(try db.fetchParticipant(matching: [participant])), match: .any)
            }
        )

        try Task.checkCancellation()
        var chats: [Chat]
        var truncated = false
        if query.isEmpty {
            chats = try db.fetch(FetchRequest<Chat>(predicate: predicate, limit: limit))
        } else {
            // The extra conversation tells whether any are left out.
            let scanned = try db.fetch(FetchRequest<Chat>(predicate: predicate, limit: maxScannedChats + 1))
            chats = try scanned.prefix(maxScannedChats).filter { try matches($0, query: query, in: db) }
            truncated = scanned.count > maxScannedChats && chats.count < limit
            chats = Array(chats.prefix(limit))
        }

        log.debug("Listed \(chats.count) conversations")
        var result: [String: Value] = [
            "@context": "https://schema.org",
            "@graph": .array(
                chats.map { chat in
                    var conversation: [String: Value] = [
                        "@id": .string(chat.id.rawValue),
                        "participant": .array(chat.participants.map { ["@id": .string($0.rawValue)] }),
                    ]
                    if let name = chat.displayName, !name.isEmpty {
                        conversation["name"] = .string(name)
                    }
                    if let date = chat.lastMessageDate {
                        conversation["lastMessageDate"] = .string(date.formatted(.iso8601))
                    }
                    return .object(conversation)
                }
            ),
        ]
        if truncated {
            result["truncated"] = true
        }
        return result
    }

    /// Whether the text is in the conversation's name or in the handle of any of its participants.
    private static func matches(_ chat: Chat, query: String, in db: iMessage.Database) throws -> Bool {
        if ([chat.displayName ?? ""] + chat.participants.map(\.rawValue))
            .contains(where: { $0.localizedCaseInsensitiveContains(query) })
        {
            return true
        }
        // A conversation with this many participants can have more that weren't loaded.
        guard chat.participants.count >= maxLoadedParticipants else { return false }
        return try db.fetchParticipants(for: chat.id, limit: Int(Int32.max))
            .contains { $0.rawValue.localizedCaseInsensitiveContains(query) }
    }

    /// The attachments of the given messages (by guid), keyed by message guid, in chat.db
    /// order. Hidden attachments (Messages' own plug-in payloads) are left out.
    private func attachments(
        ofMessages guids: [String],
        in access: DatabaseAccess
    ) throws -> [String: [[String: Value]]] {
        var result: [String: [[String: Value]]] = [:]
        guard !guids.isEmpty else { return result }
        let raw = try RawDatabase(access)
        defer { raw.close() }
        let chunks = stride(from: 0, to: guids.count, by: 500)
            .map { Array(guids[$0 ..< min($0 + 500, guids.count)]) }
        for chunk in chunks {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = """
                SELECT m.guid, a.guid, a.filename, a.transfer_name, a.mime_type, a.total_bytes, a.is_sticker
                FROM message m
                JOIN message_attachment_join j ON j.message_id = m.ROWID
                JOIN attachment a ON a.ROWID = j.attachment_id
                WHERE m.guid IN (\(placeholders)) AND a.hide_attachment = 0
                ORDER BY m.ROWID, a.ROWID
                """
            try raw.query(sql, bindings: chunk) { stmt in
                guard let messageGuid = RawDatabase.text(stmt, 0), let id = RawDatabase.text(stmt, 1)
                else { return }
                var part: [String: Value] = ["@id": .string(id)]
                let filename = RawDatabase.text(stmt, 2)
                if let name = RawDatabase.text(stmt, 3) ?? filename.map({ ($0 as NSString).lastPathComponent }),
                    !name.isEmpty
                {
                    part["name"] = .string(name)
                }
                if let mime = RawDatabase.text(stmt, 4), !mime.isEmpty {
                    part["encodingFormat"] = .string(mime)
                }
                part["contentSize"] = .int(Int(sqlite3_column_int64(stmt, 5)))
                if sqlite3_column_int(stmt, 6) != 0 {
                    part["sticker"] = .bool(true)
                }
                result[messageGuid, default: []].append(part)
            }
        }
        return result
    }

    /// Reads one attachment file and returns it base64-encoded. The file sits under
    /// `~/Library/Messages/Attachments`, which the sandbox hides from the Messages folder
    /// grant, so the read goes through the Attachments grant's own scope.
    private func readAttachment(id: String, maxBytes: Int) throws -> [String: Value] {
        let access = try openDatabase()
        defer { access.stop() }
        let raw = try RawDatabase(access)
        defer { raw.close() }
        var found: (filename: String?, name: String?, mime: String?)?
        try raw.query(
            "SELECT filename, transfer_name, mime_type FROM attachment WHERE guid = ? LIMIT 1",
            bindings: [id]
        ) { stmt in
            found = (RawDatabase.text(stmt, 0), RawDatabase.text(stmt, 1), RawDatabase.text(stmt, 2))
        }
        guard let found else { throw AttachmentError.notFound(id) }
        guard var path = found.filename, !path.isEmpty else { throw AttachmentError.noFile(id) }
        if path.hasPrefix("~/") {
            path = FileManager.userHomeDirectoryURL.appendingPathComponent(String(path.dropFirst(2))).path
        }
        // Only what sits in the Messages folder is served: that is what the grant covers, and
        // an arbitrary path in chat.db must not turn this tool into a file reader. Symlinks
        // are resolved and checked inside the Attachments scope: before it starts, the
        // sandbox hides that subtree, so resolution cannot see through a planted link and
        // one could pass by its /Messages/Attachments/... spelling alone, with FileHandle
        // following it anywhere readable once the scopes are active.
        let data: Data
        let resolvedName: String
        (data, resolvedName) = try withAttachmentsGrantScope {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard url.path.hasPrefix(messagesDirectoryPath + "/") else {
                throw AttachmentError.outsideMessagesFolder(id)
            }
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw AttachmentError.fileMissing(id)
            }
            // A file whose size cannot be read is not readable either; reporting it
            // as zero bytes would slip past the limit instead of failing honestly.
            guard
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                let size = attributes[.size] as? Int
            else {
                throw AttachmentError.fileMissing(id)
            }
            guard size <= maxBytes else { throw AttachmentError.tooLarge(id, size, maxBytes) }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // The checks above name a path,
            // and the open follows whatever that path is by now:
            // a link swapped in after them would lead out of the Messages folder.
            // Check the file that was actually opened.
            guard let openedPath = Self.openedPath(of: handle) else {
                throw AttachmentError.fileMissing(id)
            }
            guard openedPath.hasPrefix(messagesDirectoryPath + "/") else {
                throw AttachmentError.outsideMessagesFolder(id)
            }
            // Read to EOF or one byte past the limit: read(upToCount:) can
            // return short before EOF, so serving a single chunk could
            // silently truncate, and stopping at the limit alone would let
            // a file that grew past it during the read pass as complete.
            var data = Data()
            while data.count <= maxBytes {
                guard let chunk = try handle.read(upToCount: maxBytes + 1 - data.count) else {
                    break
                }
                if chunk.isEmpty { break }
                data.append(chunk)
            }
            guard data.count <= maxBytes else {
                // The file grew past the limit mid-read; the pre-read size
                // is stale and data.count is capped at the limit, so report
                // the size as of now for a number the caller can act on.
                let grownSize =
                    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
                    ?? data.count
                throw AttachmentError.tooLarge(id, grownSize, maxBytes)
            }
            return (data, url.lastPathComponent)
        }
        var part: [String: Value] = [
            "@type": "MediaObject",
            "@id": .string(id),
            "contentSize": .int(data.count),
            "encoding": "base64",
            "content": .string(data.base64EncodedString()),
        ]
        if let name = found.name ?? Optional(resolvedName), !name.isEmpty {
            part["name"] = .string(name)
        }
        if let mime = found.mime, !mime.isEmpty {
            part["encodingFormat"] = .string(mime)
        }
        return part
    }

    /// The path of the file that an open handle refers to,
    /// as the kernel reports it after following any symbolic links.
    private static func openedPath(of handle: FileHandle) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(handle.fileDescriptor, F_GETPATH, &buffer) != -1 else { return nil }
        return buffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } }
    }

    /// `~/Library/Messages/Attachments` is walled off from a grant on the Messages folder:
    /// with that folder's security scope active, everything else is readable (chat.db and its
    /// log, sibling folders like StickerCache) but the Attachments subtree is denied outright,
    /// listing included. A grant on the Attachments folder itself lifts the wall, so
    /// attachment files are read through their own scope.
    private func withAttachmentsGrantScope<T>(_ operation: () throws -> T) throws -> T {
        // Without the sandbox in the way (development builds on the default path),
        // no grant is needed. The Attachments folder itself is the probe: it stays
        // unreadable under the Messages folder grant even while that grant's scope
        // is active (tool calls open one around chat.db), so only a process the
        // sandbox does not confine passes here. A stored grant takes precedence
        // over the probe — another call's scope could make the probe pass, and
        // starting a scope of our own is always safe.
        let storedBookmark = UserDefaults.standard.data(forKey: messagesAttachmentsBookmarkKey)
        if storedBookmark == nil {
            let attachmentsPath = messagesDirectoryPath + "/Attachments"
            if FileManager.default.isReadableFile(atPath: attachmentsPath) {
                return try operation()
            }
            // Under a grant on chat.db alone the Messages folder itself is
            // unreachable: the Attachments folder is walled off, not
            // deleted, and the remediation that fixes it is the folder
            // upgrade the grantMissing error points at.
            guard FileManager.default.isReadableFile(atPath: messagesDirectoryPath) else {
                throw AttachmentError.grantMissing
            }
            // The Messages folder is readable, so the sandbox is either out
            // of the way or held to the folder grant whose wall leaves the
            // Attachments directory entry stat-able while denying the
            // subtree: a folder that does not exist is deleted — let the
            // per-file checks speak — while one that exists is walled.
            if !FileManager.default.fileExists(atPath: attachmentsPath) {
                return try operation()
            }
        }

        guard let bookmarkData = storedBookmark else {
            throw AttachmentError.grantMissing
        }
        // A grant that cannot be used is dropped rather than kept: the
        // re-grant path the errors point at (switch Messages off and on)
        // only offers the picker when no bookmark is stored.
        let url: URL
        do {
            var isStale = false
            url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            // A stale bookmark can still resolve and start its scope while
            // pointing nowhere useful; re-store it from the resolved URL
            // while it works.
            if isStale {
                storeAttachmentsBookmark(for: url)
            }
        } catch {
            UserDefaults.standard.removeObject(forKey: messagesAttachmentsBookmarkKey)
            throw AttachmentError.grantScopeFailed
        }
        guard url.startAccessingSecurityScopedResource() else {
            UserDefaults.standard.removeObject(forKey: messagesAttachmentsBookmarkKey)
            throw AttachmentError.grantScopeFailed
        }
        // Starting the scope does not prove the bookmark still covers the
        // Attachments folder: a stale bookmark can resolve and start a
        // scope while pointing elsewhere, and the read would then fail
        // against the fixed current path while the unusable grant stays
        // stored, hiding the re-grant the errors point at. Drop the grant
        // unless the folder is readable through it.
        if !FileManager.default.isReadableFile(atPath: messagesDirectoryPath + "/Attachments") {
            url.stopAccessingSecurityScopedResource()
            UserDefaults.standard.removeObject(forKey: messagesAttachmentsBookmarkKey)
            throw AttachmentError.grantScopeFailed
        }
        defer { url.stopAccessingSecurityScopedResource() }
        return try operation()
    }

    private enum AttachmentError: ClientReadableError {
        case missingID
        case notFound(String)
        case noFile(String)
        case outsideMessagesFolder(String)
        case fileMissing(String)
        case tooLarge(String, Int, Int)
        case invalidMaxBytes(Int, Int)
        case maxBytesNotAnInteger
        case grantMissing
        case grantScopeFailed
        case wrongFolderSelected

        var errorDescription: String? {
            switch self {
            case .missingID: return "attachment id is required"
            case .notFound(let id): return "no attachment \(id) in the Messages database"
            case .noFile(let id): return "attachment \(id) has no file (not downloaded on this Mac)"
            case .outsideMessagesFolder(let id): return "attachment \(id) is not stored in the Messages folder"
            case .fileMissing(let id): return "the file of attachment \(id) is missing or unreadable"
            case .tooLarge(let id, let size, let max):
                return "attachment \(id) is \(size) bytes, more than the \(max) allowed"
            case .invalidMaxBytes(let maxBytes, let ceiling):
                return "maxBytes \(maxBytes) is out of range; pass between 1 and \(ceiling)"
            case .maxBytesNotAnInteger:
                return "maxBytes must be an integer"
            case .grantMissing:
                return
                    "the Attachments folder (~/Library/Messages/Attachments) has not been granted; switch Messages off and on in the iMCP menu and select it when asked"
            case .grantScopeFailed:
                return
                    "could not start reading through the Attachments grant; switch Messages off and on in the iMCP menu to grant the Attachments folder again"
            case .wrongFolderSelected:
                return
                    "the selected folder is not the Attachments folder (~/Library/Messages/Attachments)"
            }
        }
    }

    /// A second, read-only SQLite connection on the same grant, for the tables the iMessage
    /// package does not model (attachments). It uses `immutable=1` whenever the package does:
    /// a `.file` grant, or a default path whose write-ahead log is unreadable.
    private final class RawDatabase {
        private var handle: OpaquePointer?
        private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        init(_ access: DatabaseAccess) throws {
            let options = access.immutable ? "immutable=1" : "mode=ro"
            let uri = "file:\(access.path)?\(options)"
            var h: OpaquePointer?
            let rc = sqlite3_open_v2(uri, &h, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
            guard rc == SQLITE_OK, let h else {
                let message = h.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite error \(rc)"
                if let h { sqlite3_close(h) }
                throw DatabaseAccessError.attachmentsQueryFailed(message)
            }
            sqlite3_busy_timeout(h, 1000)
            handle = h
        }

        func close() {
            if let handle { sqlite3_close(handle) }
            handle = nil
        }

        func query(_ sql: String, bindings: [String], _ row: (OpaquePointer) throws -> Void) throws {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw DatabaseAccessError.attachmentsQueryFailed(String(cString: sqlite3_errmsg(handle)))
            }
            defer { sqlite3_finalize(stmt) }
            for (i, value) in bindings.enumerated() {
                sqlite3_bind_text(stmt, Int32(i + 1), value, -1, RawDatabase.transient)
            }
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    try row(stmt)
                } else if rc == SQLITE_DONE {
                    return
                } else {
                    throw DatabaseAccessError.attachmentsQueryFailed(String(cString: sqlite3_errmsg(handle)))
                }
            }
        }

        static func text(_ stmt: OpaquePointer, _ column: Int32) -> String? {
            sqlite3_column_text(stmt, column).map { String(cString: $0) }
        }
    }

    /// The text of a message without the U+FFFC characters that mark its attachments,
    /// or `nil` when the message has neither text nor attachments to list.
    ///
    /// Attachments between two pieces of text, and the whitespace around them,
    /// become a line break or a space. The rest of the text is unchanged.
    static func text(_ text: String, hasAttachments: Bool) -> String? {
        var result = String.UnicodeScalarView()
        var gap = String.UnicodeScalarView()
        var gapHasAttachment = false

        for scalar in text.unicodeScalars {
            if scalar == "\u{FFFC}" {
                gapHasAttachment = true
            } else if scalar.properties.isWhitespace {
                gap.append(scalar)
            } else {
                if !gapHasAttachment {
                    result.append(contentsOf: gap)
                } else if !result.isEmpty {
                    result.append(gap.contains(where: CharacterSet.newlines.contains) ? "\n" : " ")
                }
                gap.removeAll()
                gapHasAttachment = false
                result.append(scalar)
            }
        }
        if !gapHasAttachment {
            result.append(contentsOf: gap)
        }

        return result.isEmpty && !hasAttachments ? nil : String(result)
    }

    /// The participants to filter by, or an empty array when the caller gave none.
    /// More values than `maximum`, repeats included, are an error.
    static func participants(from value: Value?, maximum: Int? = nil) throws -> [String] {
        guard let value, !value.isNull else { return [] }
        guard let values = value.arrayValue else {
            throw ArgumentError.invalid("participants must be an array of strings")
        }
        if let maximum, values.count > maximum {
            throw ArgumentError.invalid("participants must have at most \(maximum) values")
        }
        return try values.map { value in
            guard let participant = value.stringValue else {
                throw ArgumentError.invalid("participants must be an array of strings")
            }
            // Madrid ignores these characters, so a participant with nothing left can't name anyone.
            let stripped = participant.replacing(#/[\s\(\)\-]/#, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stripped.isEmpty else {
                throw ArgumentError.invalid("participants must not contain a blank value")
            }
            return participant
        }
    }

    /// The other filters and options of `messages_fetch` that don't need parsing.
    /// A blank `query` is no filter, as in `messages_chats`.
    /// Spaces in any other query count, so that `" art "` doesn't match "party".
    static func filters(
        from arguments: [String: Value]
    ) throws -> (query: String?, isRead: Bool?, limit: Int?, attachments: Bool) {
        let query = try arguments.string("query") ?? ""
        return (
            query: query.allSatisfy(\.isWhitespace) ? nil : query,
            isRead: try arguments.bool("isRead"),
            limit: try arguments.integer("limit"),
            attachments: try arguments.bool("attachments") ?? false
        )
    }

    /// The filter for the requested participants, or `nil` when the caller gave none.
    /// If no handle matches a requested participant, the filter matches no messages.
    static func participantPredicate(
        for participants: [String],
        matching handles: [Account.Handle]
    ) -> MessagePredicate? {
        participants.isEmpty ? nil : .participantHandles(Set(handles))
    }

    /// Describes the chat a message belongs to:
    /// its identifier, its display name (group chats) and its participants.
    private static func conversation(
        for chatID: Chat.ID,
        in db: iMessage.Database
    ) throws -> [String: Value] {
        var conversation: [String: Value] = [
            "@id": .string(chatID.rawValue)
        ]

        let request = FetchRequest<Chat>(predicate: .id(chatID), limit: 1)
        if let chat = try db.fetch(request).first {
            if let name = chat.displayName, !name.isEmpty {
                conversation["name"] = .string(name)
            }
            conversation["participant"] = .array(
                chat.participants.map { .object(["@id": .string($0.rawValue)]) }
            )
        }

        return conversation
    }

    private var canAccessDatabaseAtDefaultPath: Bool {
        return FileManager.default.isReadableFile(atPath: messagesDatabasePath)
    }

    private enum DatabaseAccessError: ClientReadableError {
        case accessNotGranted
        case grantUnusable
        case noBookmarkFound
        case securityScopeAccessFailed
        case invalidParticipants
        case userDeclinedAccess
        case invalidFileSelected
        case fileNotReadable
        case attachmentsQueryFailed(String)

        var errorDescription: String? {
            switch self {
            case .accessNotGranted:
                return
                    "The Messages folder (~/Library/Messages) has not been granted; switch Messages off and on in the iMCP menu and select it when asked"
            case .grantUnusable:
                return
                    "Could not read the Messages database through the stored grant; switch Messages off and on in the iMCP menu to grant the Messages folder again"
            case .noBookmarkFound:
                return "No stored bookmark found for database access"
            case .securityScopeAccessFailed:
                return "Failed to access security-scoped resource"
            case .invalidParticipants:
                return "Invalid participants provided"
            case .userDeclinedAccess:
                return "User declined to grant access to the messages database"
            case .invalidFileSelected:
                return "Messages database access denied or the selection is not the Messages folder"
            case .fileNotReadable:
                return "The selected folder has no readable chat.db"
            case .attachmentsQueryFailed(let message):
                return "Reading attachments from the Messages database failed: \(message)"
            }
        }
    }

    private func withSecurityScopedAccess<T>(_ url: URL, _ operation: (URL) throws -> T) throws -> T {
        guard url.startAccessingSecurityScopedResource() else {
            log.error("Failed to start accessing security-scoped resource")
            throw DatabaseAccessError.securityScopeAccessFailed
        }
        defer { url.stopAccessingSecurityScopedResource() }
        return try operation(url)
    }

    private func resolveBookmarkURL() throws -> URL {
        guard let bookmarkData = UserDefaults.standard.data(forKey: messagesDatabaseBookmarkKey)
        else {
            throw DatabaseAccessError.noBookmarkFound
        }

        var isStale = false
        return try URL(
            resolvingBookmarkData: bookmarkData,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    /// What the stored bookmark grants access to.
    private enum BookmarkedGrant {
        /// The Messages folder: `chat.db` together with its write-ahead log.
        case directory(URL)
        /// `chat.db` alone, as stored by earlier versions: the log next to it is unreadable,
        /// so SQLite has to ignore it and messages since the last checkpoint are missing.
        case file(URL)

        var url: URL {
            switch self {
            case .directory(let url), .file(let url):
                return url
            }
        }

        var databaseURL: URL {
            switch self {
            case .directory(let url):
                return url.appendingPathComponent("chat.db")
            case .file(let url):
                return url
            }
        }
    }

    private func databaseURL(in directory: URL) -> URL {
        return directory.appendingPathComponent("chat.db")
    }

    private func resolveBookmarkedGrant() throws -> BookmarkedGrant {
        let url = try resolveBookmarkURL()
        let isDirectory = try withSecurityScopedAccess(url) { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
        }
        return isDirectory ? .directory(url) : .file(url)
    }

    /// An open connection and the security scope it reads through.
    private struct DatabaseAccess {
        let database: iMessage.Database
        /// Where `database` was opened.
        let path: String
        fileprivate let scopedURL: URL?

        /// Whether `database` was opened without its write-ahead log.
        /// Other connections on the same file must open it the same way,
        /// or the sandbox and privacy checks that made Madrid fall back refuse them.
        var immutable: Bool {
            database.accessMode == .immutable
        }

        /// Ends the security scope. Call it after the last read on `database`.
        func stop() {
            scopedURL?.stopAccessingSecurityScopedResource()
        }
    }

    private func openDatabase() throws -> DatabaseAccess {
        if canAccessDatabaseAtDefaultPath {
            return DatabaseAccess(
                database: try iMessage.Database(path: messagesDatabasePath),
                path: messagesDatabasePath,
                scopedURL: nil
            )
        }

        let grant = try resolveBookmarkedGrant()
        guard grant.url.startAccessingSecurityScopedResource() else {
            log.error("Failed to start accessing security-scoped resource")
            throw DatabaseAccessError.securityScopeAccessFailed
        }

        do {
            let database: iMessage.Database
            switch grant {
            case .directory:
                database = try iMessage.Database(path: grant.databaseURL.path, mode: .live)
            case .file:
                // Warned about once, in checkDatabaseAccess().
                database = try iMessage.Database(path: grant.databaseURL.path, mode: .immutable)
            }
            return DatabaseAccess(
                database: database,
                path: grant.databaseURL.path,
                scopedURL: grant.url
            )
        } catch {
            grant.url.stopAccessingSecurityScopedResource()
            throw error
        }
    }

    private var canAccessDatabaseUsingBookmark: Bool {
        do {
            let grant = try resolveBookmarkedGrant()
            return try withSecurityScopedAccess(grant.url) { _ in
                FileManager.default.isReadableFile(atPath: grant.databaseURL.path)
            }
        } catch {
            log.error("Error accessing database with bookmark: \(error.localizedDescription)")
            return false
        }
    }

    @MainActor
    private func showDatabaseAccessAlert(upgrading: Bool) async throws -> Bool {
        let alert = NSAlert()
        alert.messageText = "Messages Database Access Required"
        if upgrading {
            alert.informativeText = """
                iMCP can currently read "chat.db" alone. Messages writes new messages to a log \
                next to it first, so the latest ones stay invisible for hours.

                Next, select the "Messages" folder and click "Grant Access".
                """
        } else {
            alert.informativeText = """
                To read your Messages history, iMCP needs access to your Messages folder: the \
                database and the log Messages writes new messages to.

                Next, select the "Messages" folder and click "Grant Access".
                """
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")

        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Returns the selected folder, or nil when the user dismisses the panel.
    @MainActor
    private func showFolderPicker() async throws -> URL? {
        let openPanel = NSOpenPanel()
        openPanel.delegate = self
        openPanel.message = "Please select your Messages folder (~/Library/Messages)"
        openPanel.prompt = "Grant Access"
        openPanel.directoryURL = URL(fileURLWithPath: messagesDirectoryPath)
            .deletingLastPathComponent()
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.showsHiddenFiles = true

        guard openPanel.runModal() == .OK, let url = openPanel.url else {
            return nil
        }
        guard isMessagesDirectory(url) else {
            throw DatabaseAccessError.invalidFileSelected
        }

        return url
    }

    /// Returns the selected Attachments folder, or nil when the user dismisses
    /// the panel. Selecting any other folder is an error, not a silent no-op.
    @MainActor
    private func showAttachmentsFolderPicker() async throws -> URL? {
        let openPanel = NSOpenPanel()
        openPanel.delegate = self
        openPanel.message =
            "Attachments are stored in a folder the Messages grant cannot reach. Please select the Attachments folder (~/Library/Messages/Attachments) to let iMCP read them"
        openPanel.prompt = "Grant Access"
        openPanel.directoryURL = URL(fileURLWithPath: messagesDirectoryPath)
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.showsHiddenFiles = true
        activePanelAcceptsAttachments = true
        defer { activePanelAcceptsAttachments = false }

        guard openPanel.runModal() == .OK, let url = openPanel.url else {
            return nil
        }
        guard url.standardizedFileURL.path == messagesDirectoryPath + "/Attachments" else {
            throw AttachmentError.wrongFolderSelected
        }

        return url
    }

    /// Asks for the Attachments folder and stores the grant when it is
    /// granted. Dismissing or selecting the wrong folder keeps the service
    /// running — only attachment reads stay limited — but a wrong selection
    /// is logged rather than passed off as granted.
    private func offerAttachmentsGrant() async {
        do {
            if let attachmentsURL = try await showAttachmentsFolderPicker() {
                storeAttachmentsBookmark(for: attachmentsURL)
            } else {
                log.info("Attachments folder not granted; attachment reads stay unavailable")
            }
        } catch {
            log.error(
                "Attachments folder not granted: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func storeAttachmentsBookmark(for url: URL) {
        do {
            let bookmarkData = try url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmarkData, forKey: messagesAttachmentsBookmarkKey)
            log.debug("Successfully created and stored Attachments bookmark")
        } catch {
            log.error("Failed to create Attachments bookmark: \(error.localizedDescription)")
        }
    }

    private func storeBookmark(for url: URL) {
        do {
            let bookmarkData = try url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmarkData, forKey: messagesDatabaseBookmarkKey)
            log.debug("Successfully created and stored bookmark")
        } catch {
            log.error("Failed to create bookmark: \(error.localizedDescription)")
        }
    }

    private func isMessagesDirectory(_ url: URL) -> Bool {
        return url.lastPathComponent == "Messages"
    }

    // NSOpenSavePanelDelegate method constraining the selection to the folder
    // the active panel asks for: the Messages folder, or its Attachments
    // subfolder when that is the one being granted.
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        let shouldEnable =
            (!activePanelAcceptsAttachments && isMessagesDirectory(url))
            || (activePanelAcceptsAttachments && url.lastPathComponent == "Attachments")
        log.debug(
            "File selection panel: \(shouldEnable ? "enabling" : "disabling") URL: \(url.path)"
        )
        return shouldEnable
    }
}
