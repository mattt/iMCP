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

    /// Removing entries first would lose them if a new one couldn't be added.
    func testNotedContactScriptAddsBeforeItRemoves() throws {
        let source = NotedContactSave.scriptSource
        let lastAdded = try XCTUnwrap(source.range(of: "make new", options: .backwards))
        let firstRemoved = try XCTUnwrap(source.range(of: "then delete"))
        XCTAssertLessThan(lastAdded.lowerBound, firstRemoved.lowerBound)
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
}
