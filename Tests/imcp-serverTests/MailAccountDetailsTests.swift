import Envelope
import Foundation
import SQLite3
import XCTest

final class MailAccountDetailsTests: XCTestCase {
    private struct Fake: MailAccountOwned {
        var mailboxID: Envelope.Mailbox.ID
        var accountID: String?
        var accountEmail: String?
    }

    private static let iCloud = "3C4D5E6F-0000-4000-8000-000000000003"
    private static let work = "1A2B3C4D-0000-4000-8000-000000000001"
    private static let local = "4D5E6F70-0000-4000-8000-000000000004"
    private static let unnamed = "2B3C4D5E-0000-4000-8000-000000000002"

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes an `Accounts4.sqlite` with the columns that iMCP reads.
    private func writeAccountsDatabase(_ sql: String) throws -> URL {
        let url = directory.appendingPathComponent("Accounts4.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let schema = """
            CREATE TABLE ZACCOUNT (Z_PK INTEGER PRIMARY KEY, ZIDENTIFIER VARCHAR, ZACCOUNTDESCRIPTION VARCHAR, ZPARENTACCOUNT INTEGER, ZUSERNAME VARCHAR);
            """
        XCTAssertEqual(sqlite3_exec(db, schema + sql, nil, nil, nil), SQLITE_OK)
        return url
    }

    private static let insert =
        "INSERT INTO ZACCOUNT (Z_PK, ZIDENTIFIER, ZACCOUNTDESCRIPTION, ZPARENTACCOUNT, ZUSERNAME) VALUES"

    private func mailbox(
        _ rowID: Int64,
        account: String?,
        scheme: String = "imap",
        email: String? = nil
    ) -> Fake {
        Fake(
            mailboxID: Envelope.Mailbox.ID("V10:\(rowID)")!,
            accountID: account,
            accountEmail: email
        )
    }

    func testReadUsesTheDescriptionOrTheParentsDescription() throws {
        let url = try writeAccountsDatabase(
            """
            \(Self.insert) (1, 'PARENT-ICLOUD', 'icloud@example.com', NULL, NULL);
            \(Self.insert) (2, '\(Self.iCloud.lowercased())', NULL, 1, NULL);
            \(Self.insert) (3, '\(Self.work)', 'Work Mail', NULL, NULL);
            \(Self.insert) (4, '\(Self.unnamed)', '  ', NULL, NULL);
            \(Self.insert) (5, NULL, 'No identifier', NULL, NULL);
            """
        )
        let details = try XCTUnwrap(MailAccountDetailsReader.read(databaseURL: url))
        XCTAssertEqual(details[Self.iCloud]?.description, "icloud@example.com")
        XCTAssertEqual(details[Self.work]?.description, "Work Mail")
        XCTAssertNil(details[Self.unnamed], "A blank description and no email is no entry.")
        XCTAssertEqual(details["PARENT-ICLOUD"]?.description, "icloud@example.com")
        XCTAssertEqual(details.count, 3)
    }

    func testReadUsesTheOwnUsernameAsTheEmail() throws {
        let url = try writeAccountsDatabase(
            """
            \(Self.insert) (1, 'PARENT', 'Parent', NULL, 'parent@example.com');
            \(Self.insert) (2, '\(Self.work)', 'Work', 1, ' worker@example.com ');
            """
        )
        let details = try XCTUnwrap(MailAccountDetailsReader.read(databaseURL: url))
        XCTAssertEqual(details[Self.work], MailAccountInfo(description: "Work", email: "worker@example.com"))
    }

    func testReadFallsBackToTheParentsUsernameForTheEmail() throws {
        let url = try writeAccountsDatabase(
            """
            \(Self.insert) (1, 'PARENT', 'parent', NULL, 'icloud@example.com');
            \(Self.insert) (2, '\(Self.iCloud)', NULL, 1, NULL);
            \(Self.insert) (3, '\(Self.unnamed)', NULL, 1, 'not an address');
            """
        )
        let details = try XCTUnwrap(MailAccountDetailsReader.read(databaseURL: url))
        XCTAssertEqual(details[Self.iCloud], MailAccountInfo(description: "parent", email: "icloud@example.com"))
        XCTAssertEqual(
            details[Self.unnamed],
            MailAccountInfo(description: "parent", email: "icloud@example.com"),
            "An own username without @ is skipped in favor of the parent's."
        )
    }

    func testReadGivesNoEmailForAUsernameWithoutAnAtSign() throws {
        let url = try writeAccountsDatabase(
            """
            \(Self.insert) (1, '\(Self.work)', 'Work', NULL, 'michael');
            """
        )
        let details = try XCTUnwrap(MailAccountDetailsReader.read(databaseURL: url))
        XCTAssertEqual(details[Self.work], MailAccountInfo(description: "Work", email: nil))
    }

    func testReadIncludesAnEntryWithOnlyAnEmailAndOmitsOneWithNeither() throws {
        let url = try writeAccountsDatabase(
            """
            \(Self.insert) (1, '\(Self.work)', NULL, NULL, 'work@example.com');
            \(Self.insert) (2, '\(Self.local)', NULL, NULL, NULL);
            """
        )
        let details = try XCTUnwrap(MailAccountDetailsReader.read(databaseURL: url))
        XCTAssertEqual(details[Self.work], MailAccountInfo(description: nil, email: "work@example.com"))
        XCTAssertNil(details[Self.local])
        XCTAssertEqual(details.count, 1)
    }

    func testReadReturnsNilForAMissingOrUnexpectedDatabase() throws {
        XCTAssertNil(MailAccountDetailsReader.read(databaseURL: directory.appendingPathComponent("missing.sqlite")))

        let url = directory.appendingPathComponent("Accounts4.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE OTHER (X INTEGER);", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertNil(MailAccountDetailsReader.read(databaseURL: url))
    }

    func testReadReturnsNilForAFileThatIsNotADatabase() throws {
        let url = directory.appendingPathComponent("Accounts4.sqlite")
        try Data("This is not a SQLite database, just some text that is long enough to fill a header.".utf8)
            .write(to: url)
        XCTAssertNil(MailAccountDetailsReader.read(databaseURL: url))
    }

    func testReadDoesNotCreateADatabase() {
        let url = directory.appendingPathComponent("Accounts4.sqlite")
        _ = MailAccountDetailsReader.read(databaseURL: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testSummariesListEachAccountOnceInFinderOrder() {
        let mailboxes = [
            mailbox(1, account: Self.work),
            mailbox(2, account: Self.work, email: "work@example.com"),
            mailbox(3, account: Self.local, scheme: "local"),
            mailbox(4, account: Self.iCloud),
            mailbox(5, account: nil),
        ]
        let summaries = MailAccountDetailsReader.summaries(
            of: mailboxes,
            details: [
                Self.work: MailAccountInfo(description: "Work Mail", email: nil),
                Self.iCloud: MailAccountInfo(description: "icloud@example.com", email: nil),
            ]
        )
        // "4D5E6F70-..." has no description, so it sorts by its identifier among the descriptions.
        XCTAssertEqual(
            summaries,
            [
                MailAccountSummary(id: Self.local, description: nil, email: nil),
                MailAccountSummary(id: Self.iCloud, description: "icloud@example.com", email: nil),
                MailAccountSummary(id: Self.work, description: "Work Mail", email: "work@example.com"),
            ]
        )
    }

    func testSummariesResolveTheEmailFromDetailsOverTheMap() {
        let mailboxes = [
            mailbox(1, account: Self.work, email: "map@example.com"),
            mailbox(2, account: Self.iCloud, email: "icloud@example.com"),
        ]
        let summaries = MailAccountDetailsReader.summaries(
            of: mailboxes,
            details: [Self.work: MailAccountInfo(description: "Work", email: "details@example.com")]
        )
        XCTAssertEqual(
            summaries,
            [
                MailAccountSummary(id: Self.iCloud, description: nil, email: "icloud@example.com"),
                MailAccountSummary(id: Self.work, description: "Work", email: "details@example.com"),
            ]
        )
    }

    func testEmailPrefersTheDetailsAndFallsBackToTheMap() {
        XCTAssertEqual(
            MailAccountDetailsReader.email(
                map: "map@x.com",
                details: MailAccountInfo(description: nil, email: "d@x.com")
            ),
            "d@x.com"
        )
        XCTAssertEqual(
            MailAccountDetailsReader.email(map: "map@x.com", details: MailAccountInfo(description: "D", email: nil)),
            "map@x.com"
        )
        XCTAssertEqual(MailAccountDetailsReader.email(map: "map@x.com", details: nil), "map@x.com")
        XCTAssertNil(MailAccountDetailsReader.email(map: nil, details: nil))
        XCTAssertEqual(
            MailAccountDetailsReader.email(map: nil, details: MailAccountInfo(description: nil, email: "d@x.com")),
            "d@x.com"
        )
    }

    func testEmailChangesListsAChangedAddress() {
        let mailboxes = [
            mailbox(1, account: Self.work),
            mailbox(2, account: Self.work, email: "old@example.com"),
            mailbox(3, account: Self.iCloud, email: "icloud@example.com"),
        ]
        let changes = MailAccountDetailsReader.emailChanges(
            of: mailboxes,
            details: [
                Self.work: MailAccountInfo(description: "Work", email: "new@example.com"),
                Self.iCloud: MailAccountInfo(description: nil, email: "me@icloud.com"),
            ]
        )
        XCTAssertEqual(
            changes,
            [
                MailAccountEmailChange(
                    accountID: Self.iCloud,
                    name: Self.iCloud,
                    current: "icloud@example.com",
                    new: "me@icloud.com"
                ),
                MailAccountEmailChange(
                    accountID: Self.work,
                    name: "Work",
                    current: "old@example.com",
                    new: "new@example.com"
                ),
            ]
        )
    }

    func testEmailChangesIgnoresGainedUnchangedAndMissingAddresses() {
        let mailboxes = [
            mailbox(1, account: Self.work),
            mailbox(2, account: Self.iCloud, email: "same@example.com"),
            mailbox(3, account: Self.local, email: "local@example.com"),
            mailbox(4, account: nil, email: "x@example.com"),
        ]
        let changes = MailAccountDetailsReader.emailChanges(
            of: mailboxes,
            details: [
                Self.work: MailAccountInfo(description: "Work", email: "gained@example.com"),
                Self.iCloud: MailAccountInfo(description: "iCloud", email: "same@example.com"),
                Self.local: MailAccountInfo(description: "Local", email: nil),
            ]
        )
        XCTAssertEqual(changes, [])
    }

    func testEmailChangesAreSortedByNameThenIdentifier() {
        let mailboxes = [
            mailbox(1, account: Self.work, email: "a@example.com"),
            mailbox(2, account: Self.iCloud, email: "b@example.com"),
            mailbox(3, account: Self.local, email: "c@example.com"),
        ]
        let changes = MailAccountDetailsReader.emailChanges(
            of: mailboxes,
            details: [
                Self.work: MailAccountInfo(description: "Same", email: "w@example.com"),
                Self.iCloud: MailAccountInfo(description: "Same", email: "i@example.com"),
                Self.local: MailAccountInfo(description: "Alpha", email: "l@example.com"),
            ]
        )
        XCTAssertEqual(changes.map(\.accountID), [Self.local, Self.work, Self.iCloud])
    }

    private func makeDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "MailAccountDetailsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    func testAccessWithoutABookmarkReadsNoDetails() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        defaults.set(true, forKey: MailAccountDetailsAccess.detailsAllowedKey)
        let access = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults)
        XCTAssertFalse(access.isGranted)
        XCTAssertFalse(access.areDetailsAllowed, "The switch can't be on without a grant.")
        XCTAssertEqual(access.storedDetails(), .notAllowed)
        XCTAssertEqual(access.readDetails(), .notAllowed)
    }

    private func bookmark(of url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private static let workDetails = MailAccountInfo(description: "Work Mail", email: "work@example.com")

    func testStoredDetailsAreNotAllowedWhileTheSwitchIsOffButReadDetailsLoads() throws {
        _ = try writeAccountsDatabase(
            "\(Self.insert) (1, '\(Self.work)', 'Work Mail', NULL, 'work@example.com');"
        )
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        defaults.set(try bookmark(of: directory), forKey: MailAccountDetailsAccess.bookmarkKey)
        let access = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults)
        XCTAssertTrue(access.isGranted)
        XCTAssertFalse(access.areDetailsAllowed)
        XCTAssertEqual(access.storedDetails(), .notAllowed)
        XCTAssertEqual(access.readDetails(), .loaded([Self.work: Self.workDetails]))
    }

    func testSettingDetailsAllowedMakesStoredDetailsLoadAndKeepsTheGrantWhenOff() throws {
        _ = try writeAccountsDatabase(
            "\(Self.insert) (1, '\(Self.work)', 'Work Mail', NULL, 'work@example.com');"
        )
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        defaults.set(try bookmark(of: directory), forKey: MailAccountDetailsAccess.bookmarkKey)
        let access = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults)

        access.setDetailsAllowed(true)
        XCTAssertTrue(access.areDetailsAllowed)
        XCTAssertEqual(access.storedDetails(), .loaded([Self.work: Self.workDetails]))

        access.setDetailsAllowed(false)
        XCTAssertTrue(access.isGranted)
        XCTAssertFalse(access.areDetailsAllowed)
        XCTAssertEqual(access.storedDetails(), .notAllowed)
    }

    @MainActor
    func testRequestGrantIfNeededReturnsTrueWithoutAPanelWhenGranted() throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        defaults.set(try bookmark(of: directory), forKey: MailAccountDetailsAccess.bookmarkKey)
        let access = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults)
        XCTAssertTrue(access.requestGrantIfNeeded())
        XCTAssertFalse(access.areDetailsAllowed, "Requesting a grant doesn't change the switch.")
        XCTAssertFalse(access.wasOffered, "Showing no panel makes no offer.")
    }

    func testTheOfferIsMadeOnlyWhenMailIsOnReadableUngrantedAndNeverOffered() {
        func offer(_ on: Bool, _ readable: Bool, _ granted: Bool, _ offered: Bool) -> Bool {
            MailAccountDetailsAccess.shouldOffer(
                isMailOn: on,
                isMailReadable: readable,
                isGranted: granted,
                wasOffered: offered
            )
        }
        XCTAssertTrue(offer(true, true, false, false))
        XCTAssertFalse(offer(false, true, false, false), "Mail is off.")
        XCTAssertFalse(offer(true, false, false, false), "The Mail folder isn't readable.")
        XCTAssertFalse(offer(true, true, true, false), "There is a grant.")
        XCTAssertFalse(offer(true, true, false, true), "The offer was made.")
    }

    func testMarkingTheOfferPersists() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let access = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults)
        XCTAssertFalse(access.wasOffered)
        access.markOffered()
        XCTAssertTrue(access.wasOffered)
        XCTAssertTrue(MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults).wasOffered)
    }

    func testTheInstanceOfferFollowsTheGrantAndTheFlag() throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let access = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults)
        XCTAssertTrue(access.shouldOffer(isMailOn: true, isMailReadable: true))
        access.markOffered()
        XCTAssertFalse(access.shouldOffer(isMailOn: true, isMailReadable: true))

        let (grantedDefaults, grantedCleanup) = makeDefaults()
        defer { grantedCleanup() }
        grantedDefaults.set(try bookmark(of: directory), forKey: MailAccountDetailsAccess.bookmarkKey)
        let granted = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: grantedDefaults)
        XCTAssertFalse(granted.shouldOffer(isMailOn: true, isMailReadable: true))
    }

    func testDetailsAreUnreadableWhenTheDatabaseIsMissing() throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        defaults.set(try bookmark(of: directory), forKey: MailAccountDetailsAccess.bookmarkKey)
        defaults.set(true, forKey: MailAccountDetailsAccess.detailsAllowedKey)
        let access = MailAccountDetailsAccess(accountsDirectoryURL: directory, defaults: defaults)
        XCTAssertEqual(access.storedDetails(), .unreadable)
        XCTAssertEqual(access.readDetails(), .unreadable)
    }
}
