import Contacts
import Foundation
import MCP
import XCTest

final class ContactsCommandTests: OrganizerCommandTestCase {
    // MARK: - Parsing

    func testReading() throws {
        XCTAssertEqual(try toolCall("contacts", "me"), ToolCall(tool: "contacts_me"))
        XCTAssertEqual(try toolCall("contacts", "list"), ToolCall(tool: "contacts_list"))
        XCTAssertEqual(
            try toolCall("contacts", "list", "--limit", "5", "--offset", "10"),
            ToolCall(tool: "contacts_list", arguments: ["limit": 5, "offset": 10])
        )
        XCTAssertEqual(
            try toolCall(
                ["contacts", "search", "--name", "Jane", "--phone", "+1 408 555 0100", "--email", "j@example.com"]
                    + ["-L", "3"]
            ),
            ToolCall(
                tool: "contacts_search",
                arguments: ["name": "Jane", "phone": "+1 408 555 0100", "email": "j@example.com", "limit": 3]
            )
        )
        assertUsageError("contacts", "search")
        assertUsageError("contacts", "search", "--limit", "3")
        assertUsageError("contacts", "search", "--name", "Jane", "--limit", "0")
        assertUsageError("contacts", "list", "--limit", "0")
        assertUsageError("contacts", "list", "--offset=-1")
    }

    func testCreate() throws {
        XCTAssertEqual(
            try toolCall(
                ["contacts", "create", "--given-name", "Jane", "--family-name", "Doe", "--organization-name", "Acme"]
                    + ["--job-title", "Engineer", "--phone", "mobile=408-555-0100", "--phone", "work=408-555-0199"]
                    + ["--email", "home=a=b@example.com", "--birthday", "1990-04-15"]
            ),
            ToolCall(
                tool: "contacts_create",
                arguments: [
                    "givenName": "Jane",
                    "familyName": "Doe",
                    "organizationName": "Acme",
                    "jobTitle": "Engineer",
                    "phoneNumbers": ["mobile": "408-555-0100", "work": "408-555-0199"],
                    "emailAddresses": ["home": "a=b@example.com"],
                    "birthday": ["year": 1990, "month": 4, "day": 15],
                ]
            )
        )
        assertUsageError("contacts", "create", "--family-name", "Doe")
    }

    func testEdit() throws {
        XCTAssertEqual(
            try toolCall("contacts", "edit", "c1:ABPerson", "--given-name", "Janet", "--job-title", ""),
            ToolCall(
                tool: "contacts_update",
                arguments: ["identifier": "c1:ABPerson", "givenName": "Janet", "jobTitle": ""]
            )
        )
        assertUsageError("contacts", "edit", "c1")
        assertUsageError("contacts", "edit", "--given-name", "Janet")
        XCTAssertEqual(
            try toolCall("contacts", "edit", "c1", "--remove-photo").arguments,
            ["identifier": "c1", "removePhoto": true]
        )
        assertUsageError("contacts", "edit", "c1", "--remove-photo", "--photo", "a.jpg")
    }

    func testPhotos() throws {
        try assertCommands(
            of: ContactsCommand.self,
            match: ContactsService.shared.tools,
            unused: ["contacts_photo_fetch": ["maxDimension"]]
        )
        XCTAssertEqual(
            try parsedCall("contacts", "photo", "c1", "-o", "a.jpg"),
            ToolCall(
                tool: "contacts_photo_fetch",
                arguments: ["identifier": "c1", "output": "reference", "fullSize": true]
            )
        )

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([0xFF, 0xD8, 0xFF]).write(to: file)
        XCTAssertEqual(
            try toolCall("contacts", "edit", "c1", "--photo", file.path).arguments,
            ["identifier": "c1", "photo": ["data": "/9j/"]]
        )
    }

    func testTextCanStartWithAHyphen() throws {
        XCTAssertEqual(
            try toolCall("contacts", "edit", "c1", "--job-title", "- None").arguments,
            ["identifier": "c1", "jobTitle": "- None"]
        )
    }

    func testLabeledValuesNeedALabelOfTheirOwn() {
        for value in ["408-555-0100", "=408-555-0100", "mobile="] {
            assertUsageError("contacts", "edit", "c1", "--phone", value)
        }
        assertUsageError("contacts", "edit", "c1", "--phone", "home=1", "--phone", "Home=2")
        assertUsageError("contacts", "edit", "c1", "--email", "home=a", "--email", "home=b")
    }

    func testBirthdays() throws {
        XCTAssertEqual(
            try toolCall("contacts", "edit", "c1", "--birthday", "02-29").arguments["birthday"],
            ["month": 2, "day": 29]
        )
        for value in ["2023-02-29", "13-01", "04-31", "0-1", "April 15", "90-04-15"] {
            assertUsageError("contacts", "edit", "c1", "--birthday", value)
        }
    }

    func testAddressesFromAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }

        try Data(#"{"home":{"street":"1 Main St","city":"Portland"}}"#.utf8).write(to: file)
        XCTAssertEqual(
            try toolCall("contacts", "edit", "c1", "--input", file.path).arguments,
            ["identifier": "c1", "postalAddresses": ["home": ["street": "1 Main St", "city": "Portland"]]]
        )
        // The tool takes null as no addresses, and would change nothing.
        for text in ["[]", "null", #""1 Main St""#, "{"] {
            try Data(text.utf8).write(to: file)
            assertUsageError("contacts", "edit", "c1", "--input", file.path)
        }
    }

    /// Runs the command with the tool's own reading of the arguments, and with a contact that is never saved.
    @MainActor
    func testTheToolChecksEachAddress() async throws {
        let app = try StubApp { call in
            let contact = CNMutableContact()
            let old = CNMutablePostalAddress()
            old.street = "Old"
            contact.postalAddresses = [CNLabeledValue(label: CNLabelWork, value: old)]
            do {
                try contact.populate(from: call.arguments ?? [:])
            } catch {
                return (try? CallTool.Result(toolError: error)) ?? CallTool.Result(content: [], isError: true)
            }
            let streets = contact.postalAddresses.map { "\"\($0.value.street)\"" }.joined(separator: ",")
            return CallTool.Result(
                content: [.text(text: "[\(streets)]", annotations: nil, _meta: nil)],
                isError: false
            )
        }
        defer { app.stop() }
        var runner = CommandRunner(app: app, credential: try app.trustedCredential())

        let accepted = [
            #"{"home":{"street":"1 Main St"}}"#: #"["1 Main St"]"#,
            #"{"home":{"streetAddress":"1 Main St","addressLocality":"Portland"}}"#: #"["1 Main St"]"#,
            #"{"home":{"street":"1 Main St","city":null}}"#: #"["1 Main St"]"#,
            "{}": "[]",
        ]
        for (input, streets) in accepted {
            runner.input = Data(input.utf8)
            let outcome = await runner.run("contacts", "edit", "c1", "--input", "-", "--json")
            XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
            XCTAssertEqual(outcome.text, streets + "\n", input)
        }

        let refused = [
            #"{"home":"1 Main St"}"#: "postalAddresses.home must be an object",
            #"{"home":{}}"#: "at least one of",
            #"{"home":{"street":5}}"#: "postalAddresses.home.street must be a string",
            #"{"home":{"zip":"97201"}}"#: "unknown field \"zip\"",
            #"{"home":{"street":""}}"#: "postalAddresses.home is empty",
        ]
        for (input, message) in refused {
            runner.input = Data(input.utf8)
            for command in [["edit", "c1"], ["create", "--given-name", "Jane"]] {
                let outcome = await runner.run(["contacts"] + command + ["--input", "-"])
                XCTAssertEqual(outcome.exitCode, 1, input)
                XCTAssertTrue(outcome.errors.contains(message), outcome.errors)
                XCTAssertTrue(outcome.output.isEmpty, outcome.text)
            }
        }
    }

    // MARK: - Text

    func testListText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@graph":[{"@id":"c1","email":["j@example.com"],"familyName":"Doe","givenName":"Jane",
                "telephone":["1","2"],"worksFor":{"name":"Acme"}},{"@id":"c2","name":"Acme"}]}
                """#
        )
        XCTAssertEqual(
            ContactsCommand.List.text(for: result, style: .plain),
            "Jane Doe  1, 2  j@example.com  Acme  c1\nAcme  c2"
        )
        XCTAssertEqual(
            ContactsCommand.Search.text(for: result, style: TextStyle(usesColor: true, width: 80)),
            "\u{1B}[1mJane Doe\u{1B}[0m  1, 2  j@example.com  Acme  c1\n\u{1B}[1mAcme\u{1B}[0m"
                + String(repeating: " ", count: 33) + "c2"
        )
    }

    func testContactText() throws {
        let contact = try JSONText(
            parsing: #"""
                {"@context":"https://schema.org","@id":"c1","@type":"Person","birthDate":"1990-04-15",
                "email":["j@example.com"],"familyName":"Doe","givenName":"Jane"}
                """#
        )
        XCTAssertEqual(
            ContactsCommand.Me.text(for: contact, style: .plain),
            "name: Jane Doe\nid: c1\nbirthDate: 1990-04-15\nemail: j@example.com"
        )
    }

    func testAnAddressIsWholeOnATerminal() throws {
        let contact = try JSONText(
            parsing: #"{"address":[{"addressLocality":"Portland","streetAddress":"123 Main Street"}],"name":"Acme"}"#
        )
        XCTAssertEqual(
            ContactsCommand.Me.text(for: contact, style: TextStyle(width: 20)),
            "name: Acme\naddress:\n  addressLocality: Portland  streetAddress: 123 Main Street"
        )
    }
}
