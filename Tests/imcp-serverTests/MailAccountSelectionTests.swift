import Envelope
import Foundation
import XCTest

final class MailAccountSelectionTests: XCTestCase {
    private struct Fake: MailAccountOwned, Equatable {
        var mailboxID: Envelope.Mailbox.ID
        var accountID: String?
        var accountEmail: String?
    }

    private static let work = "1A2B3C4D-0000-4000-8000-000000000001"
    private static let home = "2B3C4D5E-0000-4000-8000-000000000002"

    private func mailbox(_ rowID: Int64, account: String?, name: String = "INBOX") -> Fake {
        Fake(
            mailboxID: Envelope.Mailbox.ID("V10:\(rowID)")!,
            accountID: account,
            accountEmail: nil
        )
    }

    private var workInbox: Fake { mailbox(1, account: Self.work) }
    private var workArchive: Fake { mailbox(2, account: Self.work, name: "Archive") }
    private var homeInbox: Fake { mailbox(3, account: Self.home) }
    private var all: [Fake] { [workInbox, workArchive, homeInbox] }

    func testEveryAccountIsSharedByDefault() throws {
        let selection = MailAccountSelection()
        XCTAssertEqual(selection.sharedMailboxes(all), all)
        XCTAssertNil(try selection.homeMailboxIDs(for: all), "Sharing everything leaves the search unfiltered.")
    }

    func testDeselectingAnAccountLeavesOutItsMailboxes() throws {
        var selection = MailAccountSelection()
        selection.setSelected(false, for: Self.home)
        XCTAssertEqual(selection.sharedMailboxes(all), [workInbox, workArchive])
        XCTAssertEqual(try selection.homeMailboxIDs(for: all), [workInbox.mailboxID, workArchive.mailboxID])
    }

    func testAccountIdentifiersIgnoreCase() {
        var selection = MailAccountSelection()
        selection.setSelected(false, for: Self.home.lowercased())
        XCTAssertFalse(selection.isSelected(Self.home))
        XCTAssertEqual(MailAccountSelection.key(for: Self.home.lowercased()), Self.home)
        XCTAssertEqual(MailAccountSelection.key(for: "not-a-uuid"), "not-a-uuid")
    }

    func testNewAccountsFollowTheAutomaticSetting() {
        var selection = MailAccountSelection()
        selection.setShowsNewAccounts(false, existing: [Self.work])
        XCTAssertTrue(selection.isSelected(Self.work), "An account that existed keeps its choice.")
        XCTAssertFalse(selection.isSelected(Self.home), "An account that iMCP hasn't seen stays hidden.")

        selection.setShowsNewAccounts(true, existing: [Self.work, Self.home])
        XCTAssertTrue(selection.isSelected(Self.work))
        XCTAssertFalse(selection.isSelected(Self.home), "Turning the setting on keeps the current choices.")
        XCTAssertTrue(selection.isSelected("11111111-2222-3333-4444-555555555555"))
    }

    func testAMailboxWithoutAnAccountFollowsTheAutomaticSetting() {
        let orphan = mailbox(4, account: nil)
        XCTAssertTrue(MailAccountSelection().isShared(orphan))
        XCTAssertFalse(MailAccountSelection(showsNewAccounts: false).isShared(orphan))
    }

    func testOverlappingStoredKeysFailClosed() throws {
        let json = Data(#"{"selected":["A"],"deselected":["A"]}"#.utf8)
        let selection = try JSONDecoder().decode(MailAccountSelection.self, from: json)
        XCTAssertFalse(selection.isSelected("A"), "An account in both sets must not be shared.")
    }

    func testSharingNoAccountsSharesNothing() {
        var selection = MailAccountSelection()
        selection.setSelected(false, for: Self.work)
        selection.setSelected(false, for: Self.home)
        XCTAssertEqual(selection.sharedMailboxes(all), [])
        XCTAssertThrowsError(try selection.homeMailboxIDs(for: all)) { error in
            XCTAssertEqual(error as? MailAccountSelectionError, .noAccountsShared)
        }
    }

    func testAnEmptyIndexIsNotAnError() throws {
        let selection = MailAccountSelection(showsNewAccounts: false)
        XCTAssertNil(try selection.homeMailboxIDs(for: [Fake]()))
    }

    func testRequireRefusesAMailboxInAnAccountThatIsNotShared() throws {
        var selection = MailAccountSelection()
        selection.setSelected(false, for: Self.home)
        XCTAssertNoThrow(try selection.require(mailbox: workInbox.mailboxID, in: all))
        XCTAssertThrowsError(try selection.require(mailbox: homeInbox.mailboxID, in: all)) { error in
            XCTAssertEqual(error as? Envelope.MailError, .mailboxNotFound)
        }
        // A mailbox that isn't in the index passes, so Envelope reports that it doesn't exist.
        XCTAssertNoThrow(try selection.require(mailbox: Envelope.Mailbox.ID("V10:99")!, in: all))
    }

    func testRequireRefusesAMessageInAnAccountThatIsNotShared() {
        var selection = MailAccountSelection()
        selection.setSelected(false, for: Self.home)
        XCTAssertNoThrow(try selection.require(messageIn: workArchive.mailboxID, in: all))
        XCTAssertThrowsError(try selection.require(messageIn: homeInbox.mailboxID, in: all)) { error in
            XCTAssertEqual(error as? Envelope.MailError, .messageNotFound)
        }
    }

    func testErrorsTellTheClientWhereToChooseAccounts() {
        XCTAssertEqual(
            MailAccountSelectionError.noAccountsShared.localizedDescription,
            "No Mail accounts are shared with iMCP. The person using iMCP can choose accounts in Settings, under Mail."
        )
    }

    // MARK: - Store

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "MailAccountSelectionTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testAMissingStoredSelectionSharesEverything() {
        let store = MailAccountSelectionStore(defaults: defaults)
        XCTAssertEqual(store.selection, MailAccountSelection())
    }

    func testTheStoreKeepsTheSelection() {
        let store = MailAccountSelectionStore(defaults: defaults)
        var selection = MailAccountSelection()
        selection.setSelected(false, for: Self.home)
        store.selection = selection
        XCTAssertEqual(MailAccountSelectionStore(defaults: defaults).selection, selection)
    }

    func testACorruptStoredSelectionSharesNothing() {
        let store = MailAccountSelectionStore(defaults: defaults)
        defaults.set("not data", forKey: MailAccountSelectionStore.key)
        XCTAssertEqual(store.selection, MailAccountSelection(showsNewAccounts: false))

        defaults.set(Data(#"{"accounts":42}"#.utf8), forKey: MailAccountSelectionStore.key)
        XCTAssertEqual(store.selection, MailAccountSelection(showsNewAccounts: false))
        XCTAssertEqual(store.selection.sharedMailboxes(all), [])

        for corrupt in [Data("not json".utf8), Data(#"{"selected":42}"#.utf8)] {
            defaults.set(corrupt, forKey: MailAccountSelectionStore.key)
            XCTAssertEqual(store.selection, MailAccountSelection(showsNewAccounts: false))
            XCTAssertEqual(store.selection.sharedMailboxes(all), [])
        }
    }
}
