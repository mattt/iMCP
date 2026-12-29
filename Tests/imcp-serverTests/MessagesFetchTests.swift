import Foundation
import SQLite3
import XCTest

@testable import iMessage

final class MessagesFetchTests: XCTestCase {
    private let alice = "+12025550101"
    private let bob = "+12025550102"
    private let stranger = "+12025550199"
    private let aliceChat = Chat.ID(rawValue: "iMessage;-;+12025550101")

    // MARK: - Filter

    func testNoParticipantsFetchesEveryConversation() throws {
        for value: Value? in [nil, .null, .array([])] {
            XCTAssertEqual(
                try fetch(value),
                ["alice-1", "bob-1", "carol-1", "to-alice", "to-bob", "xcarol-1"]
            )
        }
    }

    func testNoParticipantsKeepsTheChatFilter() throws {
        XCTAssertEqual(try fetch([], in: aliceChat), ["alice-1", "to-alice"])
    }

    func testMatchedParticipantFetchesOnlyTheirMessages() throws {
        XCTAssertEqual(try fetch([.string(alice)]), ["alice-1", "to-alice"])
        XCTAssertEqual(try fetch(["(202) 555-0101"]), ["alice-1", "to-alice"])
    }

    func testUnmatchedParticipantFetchesNoMessages() throws {
        XCTAssertEqual(try fetch([.string(stranger)]), [])
    }

    func testUnmatchedParticipantIsIgnoredBesideAMatchedOne() throws {
        XCTAssertEqual(try fetch([.string(alice), .string(stranger)]), ["alice-1", "to-alice"])
    }

    func testUnmatchedParticipantInAChatFetchesNoMessages() throws {
        XCTAssertEqual(try fetch([.string(stranger)], in: aliceChat), [])
    }

    func testEmailAddressMatchesTheWholeAddress() throws {
        XCTAssertEqual(try fetch(["carol@example.com"]), ["carol-1"])
        XCTAssertEqual(try fetch([" Carol@Example.com "]), ["carol-1"])
        XCTAssertEqual(try fetch(["xcarol@example.com"]), ["xcarol-1"])
        XCTAssertEqual(try fetch(["@example.com"]), [])
    }

    func testWildcardsAreLiteral() throws {
        for participant in ["%", "_", "%0101", "+1202555010_", "%@example.com", "\u{0}"] {
            XCTAssertEqual(try fetch([.string(participant)]), [], participant.debugDescription)
        }
    }

    func testShortNumberMatchesOnlyTheWholeHandle() throws {
        for participant in ["1", "01", "0101", "550101"] {
            XCTAssertEqual(try fetch([.string(participant)]), [], participant)
        }
        let shortCode = """
            INSERT INTO chat VALUES (5, 'SMS;-;550101', NULL, 'SMS');
            INSERT INTO handle VALUES (5, '550101', NULL, 'SMS');
            INSERT INTO chat_handle_join VALUES (5, 5);
            INSERT INTO message VALUES (7, 'code-1', 'Your code', NULL, 5, 7000, 0, 0, 'SMS');
            INSERT INTO chat_message_join VALUES (5, 7);
            """
        XCTAssertEqual(try fetch(["550101"], adding: shortCode), ["code-1"])
        XCTAssertEqual(try fetch(["5550101"], adding: shortCode), ["alice-1", "to-alice"])
    }

    func testFormattedNumberMatches() throws {
        for participant in ["(202) 555-0101", "+1 (202) 555-0101", "1-202-555-0101", "555-0101"] {
            XCTAssertEqual(try fetch([.string(participant)]), ["alice-1", "to-alice"], participant)
        }
    }

    // MARK: - messages_chats

    /// A named group of Alice and Bob, with the latest message.
    private let group = """
        INSERT INTO chat VALUES (5, 'iMessage;+;chat1', 'Book Club', 'iMessage');
        INSERT INTO chat_handle_join VALUES (5, 1), (5, 2);
        INSERT INTO message VALUES (7, 'group-1', 'Hello, all', NULL, 1, 86400000000000, 0, 0, 'iMessage');
        INSERT INTO chat_message_join VALUES (5, 7);
        """
    private let groupChat = "iMessage;+;chat1"
    private let bobChat = "iMessage;-;+12025550102"
    private let carolChat = "iMessage;-;carol@example.com"
    private let xcarolChat = "iMessage;-;xcarol@example.com"

    func testConversationsAreNewestFirst() throws {
        let newestFirst = [groupChat, xcarolChat, carolChat, bobChat, aliceChat.rawValue]
        XCTAssertEqual(try chats([:], adding: group), newestFirst)
        XCTAssertEqual(try chats(["limit": 2], adding: group), Array(newestFirst.prefix(2)))
        XCTAssertEqual(try chats(["query": "+1202", "limit": 2], adding: group), [groupChat, bobChat])
        for blank: Value in ["", " \n", .null] {
            XCTAssertEqual(try chats(["query": blank], adding: group), newestFirst)
        }
    }

    func testConversationDetails() throws {
        XCTAssertEqual(
            try conversations(["limit": 1], adding: group),
            [
                "@context": "https://schema.org",
                "@graph": [
                    [
                        "@id": .string(groupChat), "name": "Book Club",
                        "participant": [["@id": .string(alice)], ["@id": .string(bob)]],
                        "lastMessageDate": "2001-01-02T00:00:00Z",
                    ]
                ],
            ]
        )

        let empty = "INSERT INTO chat VALUES (5, 'iMessage;+;empty', '', 'iMessage');"
        XCTAssertEqual(
            try conversations([:], adding: empty)["@graph"]?.arrayValue?.last,
            ["@id": "iMessage;+;empty", "participant": []]
        )
    }

    func testConversationsMatchTheQuery() throws {
        XCTAssertEqual(try chats(["query": " book club "], adding: group), [groupChat])
        XCTAssertEqual(try chats(["query": "CAROL@"], adding: group), [xcarolChat, carolChat])
        XCTAssertEqual(try chats(["query": "5550102"], adding: group), [groupChat, bobChat])
        XCTAssertEqual(try chats(["query": "nobody"], adding: group), [])
    }

    func testConversationQueryMatchesEveryMemberOfALargeGroup() throws {
        let largeGroup = """
            INSERT INTO chat VALUES (5, 'iMessage;+;large', 'Neighborhood', 'iMessage');
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 101)
            INSERT INTO handle SELECT 100 + i, printf('member%03d@example.org', i), NULL, 'iMessage' FROM n;
            INSERT INTO chat_handle_join SELECT 5, ROWID FROM handle WHERE ROWID > 100 ORDER BY ROWID;
            """
        // Madrid leaves the last member out of the conversation that it loads.
        let id = Chat.ID(rawValue: "iMessage;+;large")
        let chat = try XCTUnwrap(
            makeDatabase(adding: largeGroup).fetch(FetchRequest<Chat>(predicate: .id(id))).first
        )
        XCTAssertEqual(chat.participants.count, 100)
        XCTAssertFalse(chat.participants.contains("member101@example.org"))

        for query: Value in ["member001", "member100", "MEMBER101", "neighborhood"] {
            XCTAssertEqual(try chats(["query": query], adding: largeGroup), [id.rawValue], "\(query)")
        }
        XCTAssertEqual(try chats(["query": "member102"], adding: largeGroup), [])
        XCTAssertEqual(try chats(["participants": ["member101@example.org"]], adding: largeGroup), [id.rawValue])
    }

    func testConversationsIncludeEveryParticipant() throws {
        XCTAssertEqual(try chats(["participants": [.string(alice), .string(bob)]], adding: group), [groupChat])
        XCTAssertEqual(try chats(["participants": [.string(stranger)]], adding: group), [])
        XCTAssertEqual(try chats(["participants": [.string(alice), .string(stranger)]], adding: group), [])

        // "555-0101" matches both of Alice's handles, and no conversation has both.
        let secondHandle = """
            INSERT INTO chat VALUES (6, 'SMS;-;2025550101', NULL, 'SMS');
            INSERT INTO handle VALUES (5, '2025550101', NULL, 'SMS');
            INSERT INTO chat_handle_join VALUES (6, 5);
            """
        XCTAssertEqual(
            try chats(["participants": ["555-0101"]], adding: group + secondHandle),
            [groupChat, aliceChat.rawValue, "SMS;-;2025550101"]
        )
        XCTAssertEqual(
            try chats(["participants": ["555-0101", .string(bob)]], adding: group + secondHandle),
            [groupChat]
        )
    }

    func testConversationParticipantsOverTheMaximumAreRejectedBeforeALookup() throws {
        let tool = try XCTUnwrap(MessageService.shared.tools.first { $0.name == "messages_chats" })
        let schema = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(tool.inputSchema))
        let participants = schema.objectValue?["properties"]?.objectValue?["participants"]?.objectValue
        XCTAssertEqual(participants?["maxItems"], 100)

        let database = try makeDatabase(adding: group)
        let lookups = HandleLookups(in: database)
        XCTAssertThrowsError(
            try MessageService.conversations(
                from: ["participants": .array(Array(repeating: .string(alice), count: 101))],
                in: database
            )
        ) { error in
            XCTAssertEqual(
                error.localizedDescription,
                "Invalid argument: participants must have at most 100 values"
            )
        }
        XCTAssertEqual(lookups.count, 0)
    }

    func testRepeatedConversationParticipantsAreLookedUpOnce() throws {
        let database = try makeDatabase(adding: group)
        let lookups = HandleLookups(in: database)
        let result = try MessageService.conversations(
            from: ["participants": .array(Array(repeating: [.string(alice), .string(bob)], count: 50).flatMap { $0 })],
            in: database
        )
        let graph = try XCTUnwrap(result["@graph"]?.arrayValue)
        XCTAssertEqual(graph.map { $0.objectValue?["@id"]?.stringValue }, [groupChat])
        XCTAssertEqual(lookups.count, 2)
    }

    func testCancellationStopsConversationParticipantLookups() async throws {
        let task = Task {
            let database = try makeDatabase()
            // The first lookup cancels the task, so the second must not start.
            let lookups = HandleLookups(in: database) { withUnsafeCurrentTask { $0?.cancel() } }
            XCTAssertThrowsError(
                try MessageService.conversations(
                    from: ["participants": [.string(alice), .string(bob), .string(stranger)]],
                    in: database
                )
            ) { error in
                XCTAssertTrue(error is CancellationError, "\(error)")
            }
            XCTAssertEqual(lookups.count, 1)
        }
        try await task.value
    }

    func testConversationQuerySaysWhenItLeftSomeOut() throws {
        // With the four conversations that have messages, one more than a query reads.
        let many = """
            WITH RECURSIVE n(i) AS (SELECT 5 UNION ALL SELECT i + 1 FROM n WHERE i < 2001)
            INSERT INTO chat SELECT i, printf('iMessage;+;%05d', i), 'Old group ' || i, 'iMessage' FROM n;
            """
        XCTAssertEqual(try conversations(["query": "group 2001"], adding: many)["truncated"], true)
        XCTAssertEqual(try chats(["query": "group 2001"], adding: many), [])
        XCTAssertEqual(try chats(["query": "group 2000"], adding: many), ["iMessage;+;02000"])
        XCTAssertNil(try conversations(["query": "group", "limit": 1], adding: many)["truncated"])

        let oneFewer = many + "DELETE FROM chat WHERE ROWID = 5;"
        XCTAssertEqual(try chats(["query": "group 2001"], adding: oneFewer), ["iMessage;+;02001"])
        XCTAssertNil(try conversations(["query": "group 2001"], adding: oneFewer)["truncated"])
    }

    func testMessagesOlderThanTheFirstPageAreFound() throws {
        let sql = readMessages(3000)
        let found = try search("from alice", adding: sql)
        XCTAssertEqual(found.texts, ["Hello from Alice"])
        XCTAssertFalse(found.truncated)

        let unread = try search(nil, isRead: false, adding: sql)
        XCTAssertEqual(
            unread.texts,
            ["Hello from someone else", "Hello from Carol", "Hello from Bob", "Hello from Alice"]
        )
        XCTAssertFalse(unread.truncated)
    }

    func testPagesNeitherRepeatNorSkipMessages() throws {
        let found = try search("News", limit: 5000, adding: readMessages(3000))
        XCTAssertEqual(found.texts, (1 ... 3000).reversed().map { "News \($0)" })
        let everyTenth = try search("0", limit: 5000, adding: readMessages(3000)).texts
        XCTAssertEqual(everyTenth.count, Set(everyTenth).count)
        XCTAssertEqual(everyTenth, (1 ... 3000).reversed().map { "News \($0)" }.filter { $0.contains("0") })
    }

    func testMessageSearchSaysWhenItLeftSomeOut() throws {
        let sql = readMessages(3000)
        let cut = try search("from alice", maxScanned: 2000, adding: sql)
        XCTAssertEqual(cut.texts, [])
        XCTAssertTrue(cut.truncated)

        // A full page isn't cut, and neither is a search that read the last message.
        XCTAssertFalse(try search("News", maxScanned: 2000, adding: sql).truncated)
        XCTAssertFalse(try search("nothing", maxScanned: 3006, adding: sql).truncated)
    }

    func testATruncatedSearchSaysWhereToGoOn() throws {
        // Bob's messages are a second apart, and the others are older.
        let database = try makeDatabase(
            adding: readMessages(3000) + "UPDATE message SET date = date * 1000000000 WHERE ROWID > 100;"
        )
        func search(before end: Date?) throws -> [String: Value] {
            try MessageService.messages(
                matching: end.map { .dateRange(Date(timeIntervalSinceReferenceDate: -1) ..< $0) } ?? .all,
                query: "from alice",
                isRead: nil,
                limit: 30,
                maxScanned: 2000,
                in: database,
                attachments: { _ in [:] }
            )
        }
        let first = try search(before: nil)
        XCTAssertEqual(first["hasPart"], [])
        XCTAssertEqual(first["truncated"], true)
        // The last message read, 1001, is at 11,001 seconds.
        let end = try XCTUnwrap(first["searchedBackTo"]?.stringValue)
        XCTAssertEqual(end, Date(timeIntervalSinceReferenceDate: 11_002).formatted(.iso8601))

        let second = try search(before: try Date(end, strategy: .iso8601))
        XCTAssertEqual(second["hasPart"]?.arrayValue?.count, 1)
        XCTAssertNil(second["truncated"])
        XCTAssertNil(second["searchedBackTo"])
    }

    func testMessagesDeletedDuringASearchDoNotHideOthers() throws {
        let database = try makeDatabase(adding: readMessages(3000))
        var pages = 0
        let result = try MessageService.messages(
            matching: .all,
            query: "News 1900",
            isRead: nil,
            limit: 30,
            in: database,
            attachments: { _ in
                pages += 1
                if pages == 1 {
                    // The first page ends at 1977, so 1900 moves from the second page's place into the first's.
                    sqlite3_exec(database.db, "DELETE FROM message WHERE ROWID > 2900", nil, nil, nil)
                }
                return [:]
            }
        )
        XCTAssertEqual(result["hasPart"], [])
        XCTAssertEqual(result["truncated"], true)
        XCTAssertNotNil(result["searchedBackTo"])
    }

    func testConversationArgumentsThatAreWrongAreRejected() {
        for (arguments, message) in [
            (["query": 5], "query has the wrong type"),
            (["participants": .string(alice)], "participants must be an array of strings"),
            (["participants": [" "]], "participants must not contain a blank value"),
            (["limit": "5"], "limit has the wrong type"),
            (["limit": 0], "limit must be from 1 to 200"),
            (["limit": 201], "limit must be from 1 to 200"),
            (["limit": .int(.max)], "limit must be from 1 to 200"),
        ] as [([String: Value], String)] {
            XCTAssertThrowsError(try conversations(arguments), "\(arguments)") { error in
                XCTAssertEqual(error.localizedDescription, "Invalid argument: \(message)")
            }
        }
    }

    func testConversationIDIsTheChatIDOfAFetch() throws {
        let id = try XCTUnwrap(chats(["query": "Book Club"], adding: group).first)
        XCTAssertEqual(try fetch(nil, in: Chat.ID(rawValue: id), adding: group), ["group-1"])
    }

    // MARK: - Text

    func testTextWithoutAttachmentsIsUnchanged() {
        for text in ["Hello", "👍", " Hello \n\n  world\t\n", "  ", "\r\n", "at_0_\(UUID())"] {
            for hasAttachments in [false, true] {
                XCTAssertEqual(MessageService.text(text, hasAttachments: hasAttachments), text, text.debugDescription)
            }
        }
    }

    func testMessageWithoutTextIsIncludedOnlyForItsAttachments() {
        for text in ["", "\u{FFFC}", "\u{FFFC}\u{FFFC}\u{FFFC}", " \u{FFFC}\n", "\u{FFFC} \n\u{FFFC}"] {
            XCTAssertNil(MessageService.text(text, hasAttachments: false), text.debugDescription)
            XCTAssertEqual(MessageService.text(text, hasAttachments: true), "", text.debugDescription)
        }
    }

    func testTextWithAttachmentsKeepsItsText() {
        for (text, expected) in [
            ("\u{FFFC}Hello", "Hello"),
            ("Hello\u{FFFC}", "Hello"),
            ("\u{FFFC}\nHello\n\u{FFFC}", "Hello"),
            ("\u{FFFC}\u{FFFC} Hello", "Hello"),
            ("Before\u{FFFC}after", "Before after"),
            ("Before \u{FFFC} after", "Before after"),
            ("Before\n\u{FFFC}\u{FFFC}\r\nafter", "Before\nafter"),
            ("One\u{FFFC}two \u{FFFC}\u{FFFC}three", "One two three"),
            // Whitespace away from an attachment stays.
            (" Hello\n\n  world \u{FFFC}", " Hello\n\n  world"),
            ("\u{FFFC} Hello  world \n", "Hello  world \n"),
        ] {
            for hasAttachments in [false, true] {
                XCTAssertEqual(
                    MessageService.text(text, hasAttachments: hasAttachments),
                    expected,
                    text.debugDescription
                )
            }
        }
    }

    /// Madrid reads the string of an archived message, and none of its attributes,
    /// so the text needs no cleanup other than U+FFFC.
    @available(macOS, deprecated: 10.13, message: "Messages uses NSArchiver's format.")
    func testArchivedMessageHasNoAttributeValues() throws {
        let archived = NSMutableAttributedString(string: "\u{FFFC}See example")
        archived.addAttributes(
            [.init("__kIMFileTransferGUIDAttributeName"): "at_0_D3C5E7A2-0000-4000-8000-000000000001"],
            range: NSRange(location: 0, length: 1)
        )
        archived.addAttributes(
            [.init("__kIMLinkAttributeName"): NSURL(string: "https://example.com/")!],
            range: NSRange(location: 5, length: 7)
        )
        let body = NSArchiver.archivedData(withRootObject: archived).map { String(format: "%02x", $0) }.joined()
        let database = try makeDatabase(
            adding: "INSERT INTO message VALUES (7, 'archived', NULL, x'\(body)', 1, 7000, 0, 0, 'iMessage');"
        )
        let message = try XCTUnwrap(
            database.fetch(FetchRequest<Message>(predicate: .and([]))).first { $0.id.rawValue == "archived" }
        )
        XCTAssertEqual(message.text, "\u{FFFC}See example")
        XCTAssertEqual(MessageService.text(message.text, hasAttachments: false), "See example")
    }

    // MARK: - Arguments

    func testParticipantsWithTheWrongTypeAreRejected() {
        let values: [Value] = [
            .string(alice), .int(5), ["id": .string(alice)], [.int(5)], [.string(alice), .null],
        ]
        for value in values {
            assertInvalid(value, "Invalid argument: participants must be an array of strings")
        }
    }

    func testBlankParticipantsAreRejected() {
        for blank in ["", "   ", "\t\n", "\u{A0}", "()", "-", " ( ) - "] {
            let message = "Invalid argument: participants must not contain a blank value"
            assertInvalid([.string(blank)], message)
            assertInvalid([.string(alice), .string(blank)], message)
        }
    }

    // MARK: - Helpers

    private func assertInvalid(_ value: Value, _ message: String, line: UInt = #line) {
        XCTAssertThrowsError(try MessageService.participants(from: value), "\(value)", line: line) { error in
            XCTAssertEqual(error.localizedDescription, message, line: line)
        }
    }

    func testABlankQueryIsNoFilter() throws {
        for query: Value in ["", "  \n", .null] {
            XCTAssertNil(try MessageService.filters(from: ["query": query]).query)
        }
        XCTAssertEqual(try MessageService.filters(from: ["query": " lunch "]).query, "lunch")
        XCTAssertThrowsError(try MessageService.filters(from: ["query": 1]))
    }

    /// The sorted identifiers of the messages that match, read as `messages_fetch` reads them.
    private func fetch(_ value: Value?, in chatID: Chat.ID? = nil, adding sql: String = "") throws -> [String] {
        let database = try makeDatabase(adding: sql)
        let participants = try MessageService.participants(from: value)
        let handles = try database.fetchParticipant(matching: participants)
        var predicates: [MessagePredicate] = []
        if let predicate = MessageService.participantPredicate(for: participants, matching: handles) {
            predicates.append(predicate)
        }
        if let chatID {
            predicates.append(.chatID(chatID))
        }
        return try database.fetch(FetchRequest<Message>(predicate: .and(predicates)))
            .map(\.id.rawValue)
            .sorted()
    }

    private func conversations(_ arguments: [String: Value], adding sql: String = "") throws -> [String: Value] {
        try MessageService.conversations(from: arguments, in: makeDatabase(adding: sql))
    }

    /// The identifiers of the conversations that `messages_chats` lists, in order.
    private func chats(_ arguments: [String: Value], adding sql: String = "") throws -> [String] {
        let graph = try XCTUnwrap(conversations(arguments, adding: sql)["@graph"]?.arrayValue)
        return graph.compactMap { $0.objectValue?["@id"]?.stringValue }
    }

    /// The texts of the messages that `messages_fetch` returns, and whether it says that it left some out.
    private func search(
        _ query: String?,
        isRead: Bool? = nil,
        limit: Int = 30,
        maxScanned: Int = 50_000,
        adding sql: String
    ) throws -> (texts: [String], truncated: Bool) {
        let result = try MessageService.messages(
            matching: .all,
            query: query,
            isRead: isRead,
            limit: limit,
            maxScanned: maxScanned,
            in: makeDatabase(adding: sql),
            attachments: { _ in [:] }
        )
        let messages = try XCTUnwrap(result["hasPart"]?.arrayValue)
        return (messages.compactMap { $0.objectValue?["text"]?.stringValue }, result["truncated"] == true)
    }

    /// Adds read messages from Bob, newer than the others.
    private func readMessages(_ count: Int) -> String {
        """
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(count))
        INSERT INTO message SELECT 100 + i, 'new-' || i, 'News ' || i, NULL, 2, 10000 + i, 0, 20000, 'iMessage' FROM n;
        INSERT INTO chat_message_join SELECT 2, ROWID FROM message WHERE ROWID > 100;
        """
    }

    /// Counts the queries that look up the handles of a requested participant.
    private final class HandleLookups {
        private(set) var count = 0
        private let database: Database
        private let onLookup: () -> Void

        init(in database: Database, onLookup: @escaping () -> Void = {}) {
            self.database = database
            self.onLookup = onLookup
            sqlite3_trace_v2(
                database.db,
                UInt32(SQLITE_TRACE_STMT),
                { _, context, _, sql in
                    guard let context, let sql else { return 0 }
                    let query = String(cString: sql.assumingMemoryBound(to: CChar.self))
                    if query.contains("SELECT DISTINCT h.id") {
                        let lookups = Unmanaged<HandleLookups>.fromOpaque(context).takeUnretainedValue()
                        lookups.count += 1
                        lookups.onLookup()
                    }
                    return 0
                },
                Unmanaged.passUnretained(self).toOpaque()
            )
        }

        deinit {
            sqlite3_trace_v2(database.db, 0, nil, nil)
        }
    }

    /// An in-memory database with one conversation each for Alice and Bob,
    /// and for two email addresses, one of which ends with the other.
    private func makeDatabase(adding extraSQL: String = "") throws -> Database {
        let database = try Database.inMemory()
        let sql = """
            CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, display_name TEXT, service_name TEXT);
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT, uncanonicalized_id TEXT, service TEXT);
            CREATE TABLE message (
                ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, handle_id INTEGER,
                date INTEGER, is_from_me INTEGER, date_read INTEGER, service TEXT
            );
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);

            INSERT INTO chat VALUES (1, '\(aliceChat.rawValue)', NULL, 'iMessage');
            INSERT INTO chat VALUES (2, 'iMessage;-;\(bob)', NULL, 'iMessage');
            INSERT INTO chat VALUES (3, 'iMessage;-;carol@example.com', NULL, 'iMessage');
            INSERT INTO chat VALUES (4, 'iMessage;-;xcarol@example.com', NULL, 'iMessage');
            INSERT INTO handle VALUES (1, '\(alice)', NULL, 'iMessage'), (2, '\(bob)', NULL, 'iMessage');
            INSERT INTO handle VALUES (3, 'carol@example.com', NULL, 'iMessage');
            INSERT INTO handle VALUES (4, 'xcarol@example.com', NULL, 'iMessage');
            INSERT INTO chat_handle_join VALUES (1, 1), (2, 2), (3, 3), (4, 4);
            INSERT INTO message VALUES
                (1, 'alice-1', 'Hello from Alice', NULL, 1, 1000, 0, 0, 'iMessage'),
                (2, 'to-alice', 'Hello, Alice', NULL, NULL, 2000, 1, 0, 'iMessage'),
                (3, 'bob-1', 'Hello from Bob', NULL, 2, 3000, 0, 0, 'iMessage'),
                (4, 'to-bob', 'Hello, Bob', NULL, NULL, 4000, 1, 0, 'iMessage'),
                (5, 'carol-1', 'Hello from Carol', NULL, 3, 5000, 0, 0, 'iMessage'),
                (6, 'xcarol-1', 'Hello from someone else', NULL, 4, 6000, 0, 0, 'iMessage');
            INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (2, 3), (2, 4), (3, 5), (4, 6);
            """
        guard sqlite3_exec(database.db, sql + extraSQL, nil, nil, nil) == SQLITE_OK else {
            throw Database.Error.queryError(String(cString: sqlite3_errmsg(database.db)))
        }
        return database
    }
}
