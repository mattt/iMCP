import ArgumentParser
import Foundation
import MCP

/// `imcp contacts`
struct ContactsCommand: ServiceCommand {
    static let serviceName = "Contacts"
    static let configuration = CommandConfiguration(
        commandName: "contacts",
        abstract: "List, search, and change contacts.",
        subcommands: [Me.self, Search.self, List.self, Photo.self, Create.self, Edit.self]
    )

    struct Me: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show your own contact card.",
            discussion: """
                Examples:
                  imcp contacts me
                  imcp contacts me --json | jq -r '.email[0]'

                Tool: contacts_me
                """
        )
        static let uses = [ToolUse("contacts_me")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ContactText.details(of: result, style: style)
        }
    }

    struct Search: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Search contacts by name, phone number, or email address.",
            discussion: """
                Examples:
                  imcp contacts search --name Appleseed
                  imcp contacts search --phone "+1 408 555 0100"
                  imcp contacts search --name Johnny --email johnny@example.com

                With several flags, a contact has to match all of them.

                Tool: contacts_search
                """
        )
        static let uses = [
            ToolUse(
                "contacts_search",
                ["name": "name", "phone": "phone", "email": "email", "limit": "limit"]
            )
        ]

        @Option(parsing: .unconditional, help: "The name to find.")
        var name: String?

        @Option(help: ArgumentHelp("The phone number to find.", valueName: "number"))
        var phone: String?

        @Option(help: ArgumentHelp("The email address to find.", valueName: "address"))
        var email: String?

        @Option(
            name: [.customShort("L"), .long],
            help: "The most contacts to print. The default is every match.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard name != nil || phone != nil || email != nil else {
                throw ValidationError("Give at least one of --name, --phone, and --email.")
            }
            try OrganizerInput.validatePage(limit: limit)
        }

        func call() -> ToolCall {
            Self.use.call(["name": name, "phone": phone, "email": email, "limit": limit])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ContactText.list(result, style: style)
        }
    }

    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List contacts.",
            discussion: """
                Examples:
                  imcp contacts list
                  imcp contacts list --limit 50 --offset 100

                Tool: contacts_list
                """
        )
        static let uses = [ToolUse("contacts_list", ["limit": "limit", "offset": "offset"])]

        @Option(
            name: [.customShort("L"), .long],
            help: "The most contacts to print. The default is every contact.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "How many contacts to skip.")
        var offset: Int?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            try OrganizerInput.validatePage(limit: limit, offset: offset)
        }

        func call() -> ToolCall {
            Self.use.call(["limit": limit, "offset": offset])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ContactText.list(result, style: style)
        }
    }

    struct Photo: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write a contact's photo to a file, unchanged.",
            discussion: """
                Examples:
                  imcp contacts photo <id> -o photo.jpg
                  imcp contacts photo <id> > photo.jpg

                Save the photo with this command before you replace or remove it.
                The command calls contacts_photo_fetch with output set to reference and fullSize set to true,
                then copies the file before the connection closes. "imcp contacts search" shows identifiers.

                Tool: contacts_photo_fetch
                """
        )
        static let uses = [
            ToolUse("contacts_photo_fetch", ["id": "identifier"], constants: ["output": "reference", "fullSize": true])
        ]

        @Argument(help: "The contact's identifier.")
        var id: String

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        mutating func validate() throws {
            try refuseJSON()
            // Request standard output explicitly so FileOptions can copy the temporary reference.
            file.path = file.path ?? "-"
        }

        func call() -> ToolCall {
            Self.use.call(["id": id])
        }
    }
}

// MARK: - Changing

extension ContactsCommand {
    /// A value and its label, as a person writes them: `work=jane@example.com`.
    struct Labeled: ExpressibleByArgument, Equatable {
        var label: String
        var value: String

        init?(argument: String) {
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            (label, value) = (parts[0], parts[1])
        }

        /// Returns the object that the tool takes, or `nil` without any values.
        static func object(_ values: [Labeled]) -> Value? {
            guard !values.isEmpty else { return nil }
            return .object(Dictionary(values.map { ($0.label, .string($0.value)) }) { $1 })
        }

        /// Throws if two values have the same label, because the tool keeps one value for each.
        static func validate(_ values: [Labeled], flag: String) throws {
            var labels: Set<String> = []
            for value in values where !labels.insert(value.label.lowercased()).inserted {
                throw ValidationError("\(flag) has two values with the label \"\(value.label)\".")
            }
        }
    }

    /// A birthday, with or without its year: `1990-04-15` or `04-15`.
    struct Birthday: ExpressibleByArgument, Equatable, ToolInput {
        var year: Int?
        var month: Int
        var day: Int

        init?(argument: String) {
            guard let match = argument.wholeMatch(of: #/(?:([0-9]{4})-)?([0-9]{1,2})-([0-9]{1,2})/#),
                let month = Int(match.2), let day = Int(match.3)
            else { return nil }
            year = match.1.flatMap { Int($0) }
            self.month = month
            self.day = day
            // A birthday without a year can be February 29.
            let date = DateComponents(
                calendar: Calendar(identifier: .gregorian),
                year: year ?? 2000,
                month: month,
                day: day
            )
            guard date.isValidDate else { return nil }
        }

        var toolValue: Value? {
            var object: [String: Value] = ["month": .int(month), "day": .int(day)]
            if let year { object["year"] = .int(year) }
            return .object(object)
        }
    }

    /// The flags that `create` and `edit` share.
    struct Fields: ParsableArguments {
        /// The entries that each command adds to its ``ToolUse``.
        static let properties = [
            "family-name": "familyName",
            "organization-name": "organizationName",
            "job-title": "jobTitle",
            "phone": "phoneNumbers",
            "email": "emailAddresses",
            "input": "postalAddresses",
            "birthday": "birthday",
            "photo": "photo",
        ]

        @Option(parsing: .unconditional, help: "The person's family name.")
        var familyName: String?

        @Option(parsing: .unconditional, help: "The name of the person's organization.")
        var organizationName: String?

        @Option(parsing: .unconditional, help: "The person's job title.")
        var jobTitle: String?

        @Option(
            help: ArgumentHelp(
                "A phone number and its label, such as mobile, work, or home. Repeat the flag for more.",
                valueName: "label=number"
            )
        )
        var phone: [Labeled] = []

        @Option(
            help: ArgumentHelp(
                "An email address and its label, such as work or home. Repeat the flag for more.",
                valueName: "label=address"
            )
        )
        var email: [Labeled] = []

        @Option(
            help: ArgumentHelp("The birthday, such as 1990-04-15, or 04-15 without a year.", valueName: "date")
        )
        var birthday: Birthday?

        @Option(
            help: ArgumentHelp("Read the photo from this image file, or \"-\" for standard input.", valueName: "file")
        )
        var photo: String?

        @OptionGroup var input: InputOptions

        func validate() throws {
            try Labeled.validate(phone, flag: "--phone")
            try Labeled.validate(email, flag: "--email")
        }

        func inputs() throws -> [String: (any ToolInput)?] {
            let addresses = try input.value()
            // The tool checks each address. It takes null as no addresses at all, and would change nothing.
            if let addresses, addresses.objectValue == nil {
                throw ValidationError("The input isn't a JSON object with an address for each label.")
            }
            let photo: Value? = try photo.map {
                ["data": .string(try encodedFile(at: $0, ifTooLarge: "Give a smaller image."))]
            }
            return [
                "family-name": familyName,
                "organization-name": organizationName,
                "job-title": jobTitle,
                "phone": Labeled.object(phone),
                "email": Labeled.object(email),
                "input": addresses,
                "birthday": birthday,
                "photo": photo,
            ]
        }
    }

    struct Create: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a contact.",
            discussion: """
                Examples:
                  imcp contacts create --given-name Johnny --family-name Appleseed --phone mobile=408-555-0100
                  echo '{"home": {"street": "1 Main St", "city": "Portland", "state": "OR"}}' |
                    imcp contacts create --given-name Jane --email work=jane@example.com --input -

                This command adds to your contacts.
                For postal addresses, --input reads a JSON object with an address for each label.
                An address has a street, city, state, postalCode, and country,
                or the field names of a contact card, such as streetAddress.

                Tool: contacts_create
                """
        )
        static let uses = [
            ToolUse("contacts_create", Fields.properties.merging(["given-name": "givenName"]) { $1 })
        ]

        @Option(parsing: .unconditional, help: "The person's given name.")
        var givenName: String

        @OptionGroup var fields: Fields
        @OptionGroup var output: OutputOptions

        func call() throws -> ToolCall {
            Self.use.call(try fields.inputs().merging(["given-name": givenName]) { $1 })
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ContactText.details(of: result, style: style)
        }
    }

    struct Edit: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change a contact.",
            discussion: """
                Examples:
                  imcp contacts edit <id> --job-title "Head Gardener"
                  imcp contacts edit <id> --phone mobile=408-555-0100 --phone work=408-555-0199
                  imcp contacts edit <id> --photo portrait.jpg

                This command changes your contacts. Properties without a flag stay as they are.
                --phone replaces every phone number of the contact, --email every email address,
                and --input every postal address, so give the ones to keep too.
                iMCP keeps one value for each label, and its results don't show labels,
                so look at the contact in the Contacts app first.
                For postal addresses, --input reads a JSON object with an address for each label.
                An address has a street, city, state, postalCode, and country,
                or the field names of a contact card, such as streetAddress.
                An empty object, {}, removes every address.
                To remove every phone number or email address, send {} as phoneNumbers or emailAddresses:
                  echo '{"identifier": "<id>", "phoneNumbers": {}}' | imcp api contacts_update --input -
                --photo and --remove-photo can't be undone,
                so first run "imcp contacts photo <id> -o <path>" to save the stored file.
                If you call contacts_photo_fetch directly, set output to reference and fullSize to true,
                then copy the file before the connection closes.

                Tool: contacts_update
                """
        )
        static let uses = [
            ToolUse(
                "contacts_update",
                Fields.properties.merging([
                    "id": "identifier", "given-name": "givenName", "remove-photo": "removePhoto",
                ]) { $1 }
            )
        ]

        @Argument(help: "The contact's identifier, from \"imcp contacts search\".")
        var id: String

        @Option(parsing: .unconditional, help: "The person's given name.")
        var givenName: String?

        @Flag(help: "Remove the contact's photo.")
        var removePhoto = false

        @OptionGroup var fields: Fields
        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard !removePhoto || fields.photo == nil else {
                throw ValidationError("Give --photo or --remove-photo, not both.")
            }
        }

        func call() throws -> ToolCall {
            let own: [String: (any ToolInput)?] = [
                "id": id, "given-name": givenName, "remove-photo": removePhoto ? true : nil,
            ]
            return try OrganizerInput.requiringChange(
                Self.use.call(try fields.inputs().merging(own) { $1 }),
                besides: ["identifier"]
            )
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ContactText.details(of: result, style: style)
        }
    }
}

// MARK: - Text

/// The text format of contact cards, each of which is a person or an organization.
enum ContactText {
    /// Returns one line for each contact.
    static func list(_ result: JSONText, style: TextStyle) -> String {
        guard let contacts = GenericText.listElements(of: result) else {
            return GenericText.format(result, style: style)
        }
        let rows = contacts.map { contact in
            OrganizerText.Row(
                name: name(of: contact) ?? contact["worksFor"]?["name"]?.scalarText ?? "",
                details: [
                    joined(contact["telephone"]),
                    joined(contact["email"]),
                    name(of: contact) == nil ? nil : contact["worksFor"]?["name"]?.scalarText,
                ],
                id: contact["@id"]?.scalarText
            )
        }
        return OrganizerText.list(rows, style: style)
    }

    /// Returns one contact as `key: value` lines, with its name first.
    static func details(of contact: JSONText, style: TextStyle) -> String {
        OrganizerText.object(
            contact,
            first: [("name", name(of: contact)), ("id", contact["@id"]?.scalarText)],
            shown: ["name", "givenName", "familyName", "@id"],
            style: style
        )
    }

    private static func name(of contact: JSONText) -> String? {
        if let name = contact["name"]?.scalarText { return name }
        let parts = [contact["givenName"], contact["familyName"]].compactMap { $0?.scalarText }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func joined(_ values: JSONText?) -> String? {
        values?.elements?.compactMap(\.scalarText).joined(separator: ", ")
    }
}
