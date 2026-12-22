import Contacts
import Foundation
import MCP
import Ontology
import XCTest
import os

final class ContactsTests: XCTestCase {
    func testNotedContactScriptCompiles() throws {
        let script = try XCTUnwrap(NSAppleScript(source: NotedContactSave.scriptSource))
        var errorInfo: NSDictionary?
        XCTAssertTrue(script.compileAndReturnError(&errorInfo), String(describing: errorInfo))
    }

    func testNotedSaveReplacesTheEarlierEntries() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: ["555-0103", "555-0104"])
        XCTAssertNil(run.error)
        XCTAssertEqual(run.phones, ["new1", "new2"])
        // The new entries go on the card before any earlier one comes off.
        XCTAssertEqual(run.history, ["add new1", "add new2", "delete A", "delete B", "save"])
    }

    /// A refused entry changes nothing: the one added before it is taken back, and a read confirms the card.
    func testNotedSaveTakesBackItsEntriesWhenOneIsRefused() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: ["555-0103", "555-0104"], failures: ["refuse"])
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unchanged)
        XCTAssertEqual(run.phones, ["A", "B"])
        XCTAssertEqual(run.history, ["add new1", "delete new1"])
        XCTAssertEqual(try notedSaveError(run).code, 3)
    }

    /// Contacts may add a phone and then fail to reply, so the script can't take the phone back.
    func testNoReplyAfterAnInsertionIsAnUnknownOutcome() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: ["555-0103"], failures: ["no reply"])
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unknown)
        XCTAssertEqual(run.phones, ["A", "B", "new1"])
        let error = try notedSaveError(run)
        XCTAssertEqual(error.code, 5)
        XCTAssertTrue(error.localizedDescription.contains("Read the card again"), error.localizedDescription)
        XCTAssertFalse(error.localizedDescription.contains("Automation"), error.localizedDescription)
    }

    func testFailedCleanupIsAnUnknownOutcome() throws {
        let run = try runNotedSave(
            phones: ["A", "B"],
            newPhones: ["555-0103", "555-0104"],
            failures: ["refuse", "cleanup"]
        )
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unknown)
        XCTAssertEqual(run.phones, ["A", "B", "new1"])
        XCTAssertEqual(try notedSaveError(run).code, 5)
    }

    func testFailedFinalSaveIsAnUnknownOutcome() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: ["555-0103"], failures: ["save"])
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unknown)
        XCTAssertEqual(run.history, ["add new1", "delete A", "delete B"])
        XCTAssertEqual(try notedSaveError(run).code, 5)
    }

    /// Sync removes phone A after the script reads the card. The phone in A's old place is the new one,
    /// which a removal by position would take off.
    func testAnEntryRemovedDuringTheUpdateIsAConflict() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: ["555-0103"], failures: ["sync"])
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.conflict)
        XCTAssertEqual(run.phones, ["B"])
        XCTAssertEqual(run.history, ["add new1", "delete new1"])
        try assertReportsAConflict(run, removed: 1)
    }

    /// Sync removes phone A, and then Contacts refuses the second new phone.
    /// The first new phone is taken back, but the card isn't as it was.
    func testARefusedEntryOnACardThatLostAnotherIsAConflict() throws {
        let run = try runNotedSave(
            phones: ["A", "B"],
            newPhones: ["555-0103", "555-0104"],
            failures: ["sync", "refuse"]
        )
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.conflict)
        XCTAssertEqual(run.phones, ["B"])
        XCTAssertEqual(run.history, ["add new1", "delete new1"])
        try assertReportsAConflict(run, removed: 1)
    }

    /// Sync removes phone A after the check for a conflict, right before the removals.
    func testAnEntryRemovedBeforeItsRemovalLeavesTheOthers() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: ["555-0103"], failures: ["late sync"])
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unknown)
        XCTAssertEqual(run.phones, ["B", "new1"])
        XCTAssertFalse(run.history.contains("delete new1"))
        XCTAssertEqual(try notedSaveError(run).code, 5)
    }

    /// An update that doesn't replace a list doesn't read it or remove from it.
    func testAnUpdateLeavesTheListsThatItDoesNotReplace() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: nil)
        XCTAssertNil(run.error)
        XCTAssertEqual(run.phones, ["A", "B"])
        XCTAssertEqual(run.reads, [])
        XCTAssertEqual(run.history, ["save"])
    }

    /// Only a refused Apple event, which changes nothing, points to the Automation setting.
    func testOnlyARefusedAppleEventSuggestsTheAutomationSetting() {
        let refused = NotedContactSave.error(for: .init(number: -1743, message: "Not authorized."))
        XCTAssertEqual(refused.code, 3)
        XCTAssertTrue(refused.localizedDescription.contains("Automation"), refused.localizedDescription)

        let timedOut = NotedContactSave.error(for: .init(number: -1712, message: "AppleEvent timed out."))
        XCTAssertEqual(timedOut.code, 5)
        XCTAssertFalse(timedOut.localizedDescription.contains("Automation"), timedOut.localizedDescription)
    }

    /// Contacts.app rewrites only what the call really changed, so a value that is ignored leaves the card alone.
    func testOnlyEditedPropertiesAreSaved() {
        let contact = CNMutableContact()
        let address = CNMutablePostalAddress()
        address.city = "Montpelier"
        address.subLocality = "Downtown"
        contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]

        let edited = contact.populate(from: [
            "identifier": "id",
            "jobTitle": "Editor",
            "familyName": 3,
            "phoneNumbers": ["mobile": "+1-202-555-0100"],
            "emailAddresses": "a@example.com",
            "postalAddresses": .null,
            "birthday": ["day": 3],
        ])
        XCTAssertEqual(edited, ["jobTitle", "phoneNumbers"])
        XCTAssertEqual(contact.postalAddresses.first?.value.subLocality, "Downtown")

        // Each list has its flag before its labels and values.
        let parameters = NotedContactSave.Request(contact, fields: edited).subroutine.parameters
        let flags = parameters.compactMap { if case .boolean(let flag) = $0 { flag } else { nil } }
        XCTAssertEqual(flags, [false, false, false, true, true, false, false, false])
    }

    /// An update waits for the one before it, including the part that Contacts.app saves.
    func testUpdatesRunOneAtATime() async {
        let updates = SerialOperations()
        let log = OSAllocatedUnfairLock(initialState: [String]())
        await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0 ..< 5 {
                group.addTask {
                    try await updates.run {
                        log.withLock { $0.append("start \(index)") }
                        try await Task.sleep(for: .milliseconds(5))
                        log.withLock { $0.append("end \(index)") }
                        if index == 2 { throw CocoaError(.fileNoSuchFile) }
                    }
                }
            }
            while await group.nextResult() != nil {}
        }
        let entries = log.withLock { $0 }
        XCTAssertEqual(entries.count, 10)
        for pair in stride(from: 0, to: entries.count, by: 2) {
            XCTAssertEqual(
                entries[pair].replacingOccurrences(of: "start", with: "end"),
                entries[pair + 1]
            )
        }
    }

    /// Update A waits, as for an Automation prompt, while update B waits behind it.
    /// "Allow tools that make changes" goes off before B runs, so B saves nothing.
    func testAQueuedStoreSaveChecksTheWriteSettingAgain() async throws {
        try await assertQueuedUpdateSavesNothing(throughContactsApp: false)
    }

    func testAQueuedContactsAppSaveChecksTheWriteSettingAgain() async throws {
        try await assertQueuedUpdateSavesNothing(throughContactsApp: true)
    }

    func testPersonKeepsItsExistingJSON() throws {
        let contact = CNMutableContact()
        contact.givenName = "Avery"
        contact.familyName = "Chen"
        contact.organizationName = "Oak Clinic"

        let person = try XCTUnwrap(Person(contact))
        XCTAssertEqual(try json(ContactCard(contact)) as NSDictionary, try json(person) as NSDictionary)
        XCTAssertEqual(
            try json(ContactCard.graph(from: [contact], limit: 1)) as NSDictionary,
            try json(JSONLDGraph([person])) as NSDictionary
        )
    }

    func testCompanyCardWithFamilyNameIsAPerson() throws {
        let contact = CNMutableContact()
        contact.contactType = .organization
        contact.familyName = "Chen"
        contact.organizationName = "Oak Clinic"

        let card = try json(ContactCard(contact))
        XCTAssertEqual(card["@type"] as? String, "Person")
        XCTAssertEqual(card["@id"] as? String, contact.identifier)
        XCTAssertEqual(card["familyName"] as? String, "Chen")
        XCTAssertEqual((card["worksFor"] as? [String: String])?["name"], "Oak Clinic")
        XCTAssertEqual(contact.contactType, .organization)
    }

    func testCompanyOnlyCardIsAnOrganization() throws {
        let contact = CNMutableContact()
        contact.contactType = .organization
        contact.organizationName = "Oak Clinic"
        contact.phoneNumbers = [
            CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: "+1-202-555-0100"))
        ]
        contact.emailAddresses = [
            CNLabeledValue(label: CNLabelWork, value: "desk@example.com" as NSString)
        ]

        let card = try json(ContactCard(contact))
        XCTAssertEqual(card["@context"] as? String, "https://schema.org")
        XCTAssertEqual(card["@type"] as? String, "Organization")
        XCTAssertEqual(card["@id"] as? String, contact.identifier)
        XCTAssertEqual(card["name"] as? String, "Oak Clinic")
        XCTAssertEqual(card["telephone"] as? [String], ["+1-202-555-0100"])
        XCTAssertEqual(card["email"] as? [String], ["desk@example.com"])
    }

    func testMixedGraphKeepsCardOrderAndTypesWhenPaged() throws {
        let person = CNMutableContact()
        person.givenName = "Avery"
        let organization = CNMutableContact()
        organization.contactType = .organization
        organization.organizationName = "Oak Clinic"
        let namedCompany = CNMutableContact()
        namedCompany.contactType = .organization
        namedCompany.givenName = "Robin"
        namedCompany.organizationName = "Pine Clinic"
        let contacts = [person, organization, namedCompany]

        let graph = try json(ContactCard.graph(from: contacts, limit: contacts.count))
        let cards = try XCTUnwrap(graph["@graph"] as? [[String: Any]])
        XCTAssertEqual(graph["@context"] as? String, "https://schema.org")
        XCTAssertEqual(cards.map { $0["@id"] as? String }, contacts.map(\.identifier))
        XCTAssertEqual(cards.map { $0["@type"] as? String }, ["Person", "Organization", "Person"])
        XCTAssertTrue(cards.allSatisfy { $0["@context"] == nil })
        XCTAssertEqual(cards.last?["worksFor"] as? [String: String], ["name": "Pine Clinic"])

        let page = try json(ContactCard.graph(from: contacts, offset: 1, limit: 1))
        let pageCards = try XCTUnwrap(page["@graph"] as? [[String: Any]])
        XCTAssertEqual(pageCards.map { $0["@id"] as? String }, [organization.identifier])
        XCTAssertEqual(pageCards.map { $0["@type"] as? String }, ["Organization"])
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.userInfo[JSONLD.omitsNestedTypesKey] = true
        let data = try encoder.encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Noted card saves

    /// A `CardStore` that keeps a card's phones in memory and sends no Apple events.
    ///
    /// `setUp` sets the card's phones and the failures to cause:
    /// "no reply" adds the first phone and then fails as an Apple event without a reply does,
    /// "refuse" fails the second phone without adding it,
    /// "cleanup" fails every removal, "save" fails every save,
    /// "sync" removes phone A when a phone is added,
    /// and "late sync" removes it when the card's other properties are set.
    private static let memoryCardStore = """
        script CardStore
            property phones : {}
            property failures : {}
            property addCount : 0
            property history : {}
            property reads : {}

            on findCard(personID)
            end findCard

            on entryIDs(theKind)
                set end of reads to theKind
                if theKind is "phone" then return items of phones
                return {}
            end entryIDs

            on addPhone(theLabel, theValue)
                set addCount to addCount + 1
                if failures contains "refuse" and addCount is 2 then error "refused" number -10000
                set theID to "new" & addCount
                set end of phones to theID
                set end of history to "add " & theID
                if failures contains "sync" then my removePhone("A")
                if failures contains "no reply" then error "AppleEvent timed out." number -1712
                return theID
            end addPhone

            on deleteEntry(theKind, theID)
                if failures contains "cleanup" then error "refused" number -10000
                if phones does not contain theID then error "Can't get phone." number -1728
                my removePhone(theID)
                set end of history to "delete " & theID
            end deleteEntry

            on removePhone(theID)
                set kept to {}
                repeat with entryID in phones
                    if contents of entryID is not theID then set end of kept to contents of entryID
                end repeat
                set phones to kept
            end removePhone

            on setFields(setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setBirthday, theDate)
                if failures contains "late sync" then my removePhone("A")
            end setFields

            on saveChanges()
                if failures contains "save" then error "AppleEvent timed out." number -1712
                set end of history to "save"
            end saveChanges
        end script

        on setUp(thePhones, theFailures)
            set CardStore's phones to thePhones
            set CardStore's failures to theFailures
        end setUp

        on phonesOnCard()
            return CardStore's phones
        end phonesOnCard

        on storeHistory()
            return CardStore's history
        end storeHistory

        on storeReads()
            return CardStore's reads
        end storeReads
        """

    private struct NotedSaveRun {
        let error: NSAppleScript.ExecutionError?
        let phones: [String]
        let history: [String]
        /// The kinds of entries whose IDs the script read.
        let reads: [String]
    }

    /// Runs `saveCard` with a memory card store, to replace the card's phones with `newPhones`,
    /// or to change only the given name when `newPhones` is `nil`.
    private func runNotedSave(
        phones: [String],
        newPhones: [String]?,
        failures: [String] = []
    ) throws -> NotedSaveRun {
        let source = Self.memoryCardStore + "\n" + NotedContactSave.saveCardSource
        let script = try XCTUnwrap(NSAppleScript(source: source))
        var errorInfo: NSDictionary?
        XCTAssertTrue(script.compileAndReturnError(&errorInfo), String(describing: errorInfo))

        func call(_ subroutine: NSAppleScript.Subroutine) -> (NSAppleEventDescriptor, NSAppleScript.ExecutionError?) {
            var errorInfo: NSDictionary?
            let result = script.executeAppleEvent(subroutine.event(), error: &errorInfo)
            return (result, errorInfo.map { NSAppleScript.ExecutionError(errorInfo: $0) })
        }
        func strings(_ handler: String) throws -> [String] {
            let (list, error) = call(NSAppleScript.Subroutine(handler, []))
            XCTAssertNil(error)
            return (0 ..< list.numberOfItems).compactMap { list.atIndex($0 + 1)?.stringValue }
        }

        XCTAssertNil(call(NSAppleScript.Subroutine("setUp", [.strings(phones), .strings(failures)])).1)
        let contact = CNMutableContact()
        contact.givenName = "Avery"
        contact.phoneNumbers = (newPhones ?? []).map {
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0))
        }
        let request = NotedContactSave.Request(contact, fields: newPhones == nil ? ["givenName"] : ["phoneNumbers"])
        let (_, error) = call(request.subroutine)
        return NotedSaveRun(
            error: error,
            phones: try strings("phonesOnCard"),
            history: try strings("storeHistory"),
            reads: try strings("storeReads")
        )
    }

    private func assertReportsAConflict(_ run: NotedSaveRun, removed: Int) throws {
        let error = try notedSaveError(run)
        let description = error.localizedDescription
        XCTAssertEqual(error.code, 4)
        XCTAssertFalse(description.contains("Nothing was changed"), description)
        XCTAssertTrue(
            description.contains("iMCP removed the new entries that were still on the card (\(removed))"),
            description
        )
        XCTAssertTrue(description.contains("Read the card again"), description)
    }

    private func notedSaveError(_ run: NotedSaveRun) throws -> NSError {
        NotedContactSave.error(for: try XCTUnwrap(run.error))
    }

    // MARK: - Queued updates

    private func assertQueuedUpdateSavesNothing(throughContactsApp: Bool) async throws {
        let updates = SerialOperations()
        let writes = OSAllocatedUnfairLock(initialState: true)
        let saved = OSAllocatedUnfairLock(initialState: [String]())
        let entered = AsyncStream.makeStream(of: Void.self)
        let release = AsyncStream.makeStream(of: Void.self)
        let source = Self.memoryCardStore + "\n" + NotedContactSave.saveCardSource

        @Sendable func editedContact() -> CNMutableContact {
            let contact = CNMutableContact()
            contact.givenName = "Avery"
            return contact
        }

        let first = Task {
            try await ContactsService.update(
                in: updates,
                areWritesEnabled: { writes.withLock { $0 } },
                saveWithStore: { _ in
                    (nil, NotedContactSave.Request(editedContact(), fields: ["givenName"]))
                },
                saveWithContactsApp: { _, checkWrites in
                    try checkWrites()
                    entered.continuation.yield()
                    for await _ in release.stream { break }
                    saved.withLock { $0.append("first") }
                }
            )
        }
        for await _ in entered.stream { break }

        let second = Task {
            try await ContactsService.update(
                in: updates,
                areWritesEnabled: { writes.withLock { $0 } },
                saveWithStore: { checkWrites in
                    let noted = try ContactsService.save(
                        editedContact(),
                        edited: ["givenName"],
                        checkWrites: checkWrites,
                        execute: { _ in
                            if throughContactsApp {
                                throw NSError(domain: NSCocoaErrorDomain, code: 134092)
                            }
                            saved.withLock { $0.append("second with the store") }
                        }
                    )
                    return (nil, noted)
                },
                saveWithContactsApp: { request, checkWrites in
                    try await NotedContactSave.save(request, source: source, beforeSending: checkWrites)
                    saved.withLock { $0.append("second with Contacts.app") }
                }
            )
        }
        // Let the second update join the queue while writes are still on.
        try await Task.sleep(for: .milliseconds(50))
        writes.withLock { $0 = false }
        release.continuation.yield()

        _ = try await first.value
        do {
            _ = try await second.value
            XCTFail("The second update saved after writes were turned off")
        } catch let error as WritesDisabledError {
            XCTAssertEqual(error, WritesDisabledError(tool: "contacts_update"))
        }
        XCTAssertEqual(saved.withLock { $0 }, ["first"])
    }
}
