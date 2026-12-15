import Foundation
import SQLite3
import XCTest

final class PhoneTests: XCTestCase {
    // MARK: - Participant filter

    func testNoParticipantFetchesEveryCall() throws {
        XCTAssertEqual(try fetch(nil), [1, 2, 3, 4, 5, 6])
    }

    func testParticipantMatchesPartOfANameOrAddress() throws {
        XCTAssertEqual(try fetch("Alice"), [1])
        XCTAssertEqual(try fetch("aLICE"), [1])
        XCTAssertEqual(try fetch("e Exam"), [1])
        XCTAssertEqual(try fetch("0101"), [1])
        XCTAssertEqual(try fetch("+1202"), [1, 2])
        XCTAssertEqual(try fetch("@example.com"), [4, 5])
        XCTAssertEqual(try fetch("Nobody"), [])
    }

    func testPhoneNumberMatchesByItsDigits() throws {
        for number in ["(202) 555-0101", "202.555.0101", "+1 202-555-0101", "202 555 0101", "555-0101"] {
            XCTAssertEqual(try fetch(number), [1], number)
        }
        // The stored number can be the formatted one.
        XCTAssertEqual(try fetch("3035550103"), [3])
    }

    func testWildcardsAreLiteral() throws {
        XCTAssertEqual(try fetch("%"), [6])
        XCTAssertEqual(try fetch("_"), [4])
        XCTAssertEqual(try fetch("a_b@example.com"), [4])
        XCTAssertEqual(try fetch("A%e"), [])
        XCTAssertEqual(try fetch("\\"), [6])
        XCTAssertEqual(try fetch("100% \\ Pizza"), [6])
        // A combining character makes one Swift character of itself and the wildcard.
        XCTAssertEqual(try fetch("%\u{301}"), [])
        XCTAssertEqual(try fetch("_\u{301}"), [])
    }

    func testNULCharacterIsLiteral() throws {
        for participant in ["\0", "\0Alice", "Alice\0", "Example\0zzz", "0101\0zzz", "202\0"] {
            XCTAssertEqual(try fetch(participant), [], participant.debugDescription)
        }
    }

    func testParticipantCombinesWithTheOtherFilters() throws {
        var request = CallRecord.FetchRequest(limit: 30)
        request.participant = "(202) 555"
        request.callType = .missed
        XCTAssertEqual(try fetch(request), [2])
        request.callType = nil
        request.endDate = Date(timeIntervalSinceReferenceDate: 2000)
        XCTAssertEqual(try fetch(request), [1])
        request.endDate = nil
        request.limit = 1
        XCTAssertEqual(try fetch(request), [2])
    }

    // MARK: - Arguments

    func testBlankParticipantIsRejected() {
        for blank in ["", "   ", "\t\n", "\u{A0}"] {
            XCTAssertThrowsError(try PhoneService.participant(from: blank), blank.debugDescription) { error in
                XCTAssertEqual(error.localizedDescription, "Invalid argument: participant must not be blank")
            }
        }
        XCTAssertNil(try PhoneService.participant(from: nil))
        XCTAssertEqual(try PhoneService.participant(from: "Alice Example"), "Alice Example")
    }

    // MARK: - Helpers

    private func fetch(_ participant: String?) throws -> [Int] {
        var request = CallRecord.FetchRequest(limit: 30)
        request.participant = participant
        return try fetch(request)
    }

    /// The sorted identifiers of the calls that match, in a temporary database of invented calls.
    private func fetch(_ request: CallRecord.FetchRequest) throws -> [Int] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).storedata")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeDatabase(at: url)
        return try CallHistoryDatabase(path: url.path, immutable: false).fetch(request).map(\.id).sorted()
    }

    private func makeDatabase(at url: URL) throws {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        let sql = """
            CREATE TABLE ZCALLRECORD (
                Z_PK INTEGER PRIMARY KEY, ZADDRESS VARCHAR, ZNAME VARCHAR, ZDATE TIMESTAMP, ZDURATION FLOAT,
                ZORIGINATED INTEGER, ZANSWERED INTEGER, ZSERVICE_PROVIDER VARCHAR
            );
            INSERT INTO ZCALLRECORD VALUES
                (1, '+12025550101', 'Alice Example', 1000, 60, 1, 0, 'com.apple.Telephony'),
                (2, '+12025550102', NULL, 2000, 0, 0, 0, 'com.apple.Telephony'),
                (3, '(303) 555-0103', 'Bob', 3000, 60, 0, 1, 'com.apple.Telephony'),
                (4, 'a_b@example.com', NULL, 4000, 60, 0, 1, 'com.apple.FaceTime'),
                (5, 'axb@example.com', NULL, 5000, 60, 0, 1, 'com.apple.FaceTime'),
                (6, NULL, '100% \\ Pizza', 6000, 60, 0, 1, 'com.apple.Telephony');
            """
        guard sqlite3_open(url.path, &connection) == SQLITE_OK,
            sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK
        else {
            throw CocoaError(
                .fileWriteUnknown,
                userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(connection))]
            )
        }
    }
}
