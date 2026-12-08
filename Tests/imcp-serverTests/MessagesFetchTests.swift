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
            XCTAssertEqual(try fetch(value), ["alice-1", "bob-1", "to-alice", "to-bob"])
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

    /// The sorted identifiers of the messages that match, read as `messages_fetch` reads them.
    private func fetch(_ value: Value?, in chatID: Chat.ID? = nil) throws -> [String] {
        let database = try makeDatabase()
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

    /// An in-memory database with one conversation each for Alice and Bob.
    private func makeDatabase() throws -> Database {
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
            INSERT INTO handle VALUES (1, '\(alice)', NULL, 'iMessage'), (2, '\(bob)', NULL, 'iMessage');
            INSERT INTO chat_handle_join VALUES (1, 1), (2, 2);
            INSERT INTO message VALUES
                (1, 'alice-1', 'Hello from Alice', NULL, 1, 1000, 0, 0, 'iMessage'),
                (2, 'to-alice', 'Hello, Alice', NULL, NULL, 2000, 1, 0, 'iMessage'),
                (3, 'bob-1', 'Hello from Bob', NULL, 2, 3000, 0, 0, 'iMessage'),
                (4, 'to-bob', 'Hello, Bob', NULL, NULL, 4000, 1, 0, 'iMessage');
            INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (2, 3), (2, 4);
            """
        guard sqlite3_exec(database.db, sql, nil, nil, nil) == SQLITE_OK else {
            throw Database.Error.queryError(String(cString: sqlite3_errmsg(database.db)))
        }
        return database
    }
}
