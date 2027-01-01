import Contacts
import Foundation
import JSONSchema
import OSLog
import Ontology
import OrderedCollections

private let log = Logger.service("contacts")

private let contactKeys =
    [
        CNContactTypeKey,
        CNContactGivenNameKey,
        CNContactFamilyNameKey,
        CNContactBirthdayKey,
        CNContactOrganizationNameKey,
        CNContactJobTitleKey,
        CNContactPhoneNumbersKey,
        CNContactEmailAddressesKey,
        CNContactInstantMessageAddressesKey,
        CNContactSocialProfilesKey,
        CNContactUrlAddressesKey,
        CNContactPostalAddressesKey,
        CNContactRelationsKey,
    ] as [CNKeyDescriptor]

/// The properties of a contact that `contacts_create` and `contacts_update` accept.
func contactProperties(isUpdate: Bool) -> OrderedDictionary<String, JSONSchema> {
    /// Describes a property whose value replaces a whole list of the contact.
    func list(_ values: String, _ value: String) -> String {
        let description = "\(values) as an object with one \(value) for each label. An empty value is an error."
        guard isUpdate else { return description }
        return description
            + " Replaces every one that the contact has: any that you don't send again is deleted, so send the ones to keep too. Omit it to leave them unchanged, or send an empty object to remove them all."
    }

    return [
        "givenName": .string(),
        "familyName": .string(),
        "organizationName": .string(),
        "jobTitle": .string(),
        "phoneNumbers": .object(
            description: list("Phone numbers", "phone number"),
            properties: [
                "mobile": .string(),
                "work": .string(),
                "home": .string(),
            ],
            additionalProperties: true
        ),
        "emailAddresses": .object(
            description: list("Email addresses", "email address"),
            properties: [
                "work": .string(),
                "home": .string(),
            ],
            additionalProperties: true
        ),
        "postalAddresses": .object(
            description: list("Postal addresses", "address")
                + " An address can also have the field names of a contact card, such as streetAddress and addressLocality.",
            properties: [
                "work": .object(
                    properties: [
                        "street": .string(),
                        "city": .string(),
                        "state": .string(),
                        "postalCode": .string(),
                        "country": .string(),
                    ]
                ),
                "home": .object(
                    properties: [
                        "street": .string(),
                        "city": .string(),
                        "state": .string(),
                        "postalCode": .string(),
                        "country": .string(),
                    ]
                ),
            ],
            additionalProperties: true
        ),
        "birthday": .object(
            properties: [
                "day": .integer(minimum: 1, maximum: 31),
                "month": .integer(minimum: 1, maximum: 12),
                "year": .integer(),
            ],
            required: ["day", "month"]
        ),
    ]
}

final class ContactsService: Service {
    private let contactStore = CNContactStore()
    private let contactStoreQueue = DispatchQueue(label: "iMCP.contacts", qos: .utility)

    static let shared = ContactsService()

    /// Runs each update to its end before the next one starts.
    private let updates = SerialOperations()

    private func runContactStore<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            contactStoreQueue.async {
                continuation.resume(with: Result { try operation() })
            }
        }
    }

    /// Reads a card to edit. Call it on the contact store's queue.
    private func fetchContact(withIdentifier identifier: String) throws -> CNMutableContact {
        // Preserve the stored identity and leave unfetched fields untouched.
        let request = CNContactFetchRequest(keysToFetch: contactKeys)
        request.predicate = CNContact.predicateForContacts(withIdentifiers: [identifier])
        request.mutableObjects = true
        request.unifyResults = true

        var contact: CNMutableContact?
        try contactStore.enumerateContacts(with: request) { fetchedContact, stop in
            contact = fetchedContact as? CNMutableContact
            stop.pointee = true
        }

        guard let contact else {
            throw NSError(
                domain: "ContactsService",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Contact not found with identifier: \(identifier)"]
            )
        }
        return contact
    }

    /// The filters of `contacts_search`, without a name or an email address that is blank.
    static func searchFilters(
        from arguments: [String: Value]
    ) throws -> (name: String?, phone: String?, email: String?) {
        let name = try arguments.string("name")?.trimmingCharacters(in: .whitespaces)
        let phone = try arguments.string("phone")
        let email = try arguments.string("email")?.trimmingCharacters(in: .whitespaces).lowercased()
        return (
            name: name?.isEmpty == true ? nil : name,
            phone: phone,
            email: email?.isEmpty == true ? nil : email
        )
    }

    /// The contacts that every one of `results` has, in the order of the first result.
    static func contactsInEveryResult(_ results: [[CNContact]]) -> [CNContact] {
        guard let first = results.first else { return [] }
        let others = results.dropFirst().map { Set($0.map(\.identifier)) }
        return first.filter { contact in others.allSatisfy { $0.contains(contact.identifier) } }
    }

    var isActivated: Bool {
        get async {
            let status = CNContactStore.authorizationStatus(for: .contacts)
            return status == .authorized
        }
    }

    func activate() async throws {
        log.debug("Activating contacts service")
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            log.debug("Contacts access authorized")
            return
        case .denied:
            log.error("Contacts access denied")
            throw NSError(
                domain: "ContactsService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Contacts access denied"]
            )
        case .restricted:
            log.error("Contacts access restricted")
            throw NSError(
                domain: "ContactsService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Contacts access restricted"]
            )
        case .notDetermined:
            log.debug("Requesting contacts access")
            _ = try await contactStore.requestAccess(for: .contacts)
        @unknown default:
            log.error("Unknown contacts authorization status")
            throw NSError(
                domain: "ContactsService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Unknown contacts authorization status"]
            )
        }
    }

    var tools: [Tool] {
        Tool(
            name: "contacts_me",
            description:
                "Get the user's contact card. A Person can include name, phone number, email, birthday, relations, address, online presence, and occupation. An Organization can include only name, phone number, email, and address. Always run this tool when the user asks a question that requires personal information about themselves.",
            inputSchema: .object(
                properties: [:],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Who Am I?",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { _ in
            let contact = try await self.runContactStore {
                try self.contactStore.unifiedMeContactWithKeys(toFetch: contactKeys)
            }
            return ContactCard(contact)
        }

        Tool(
            name: "contacts_search",
            description:
                "Search contacts by name, phone number, and/or email. Returns Person and Organization cards.",
            inputSchema: .object(
                properties: [
                    "name": .string(
                        description: "Name to search for"
                    ),
                    "phone": .string(
                        description: "Phone number to search for"
                    ),
                    "email": .string(
                        description: "Email address to search for"
                    ),
                    "limit": .integer(
                        description: "Maximum number of contacts to return. Returns every match by default.",
                        minimum: 1
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Search Contacts",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let filters = try Self.searchFilters(from: arguments)
            var predicates: [NSPredicate] = []

            if let name = filters.name {
                predicates.append(CNContact.predicateForContacts(matchingName: name))
            }

            if let phone = filters.phone {
                let phoneNumber = CNPhoneNumber(stringValue: phone)
                predicates.append(CNContact.predicateForContacts(matching: phoneNumber))
            }

            if let email = filters.email {
                predicates.append(CNContact.predicateForContacts(matchingEmailAddress: email))
            }

            guard !predicates.isEmpty else {
                throw NSError(
                    domain: "ContactsService",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: "At least one valid search parameter is required"
                    ]
                )
            }

            // Contacts doesn't support compound predicates, so search with each one.
            let contacts = try await self.runContactStore {
                Self.contactsInEveryResult(
                    try predicates.map {
                        try self.contactStore.unifiedContacts(matching: $0, keysToFetch: contactKeys)
                    }
                )
            }

            let limit = arguments["limit"]?.intValue.map { max($0, 1) } ?? Int.max
            return ContactCard.graph(from: contacts, limit: limit)
        }

        Tool(
            name: "contacts_list",
            description:
                "List Person and Organization contact cards in a stable order. Returns every contact by default. Use limit and offset to page through large address books.",
            inputSchema: .object(
                properties: [
                    "limit": .integer(
                        description: "Maximum number of contacts to return",
                        minimum: 1
                    ),
                    "offset": .integer(
                        description: "Number of contacts to skip, in the same stable order",
                        default: .int(0),
                        minimum: 0
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "List Contacts",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            var limit = Int.max
            if case .int(let value) = arguments["limit"], value > 0 {
                limit = value
            }
            var offset = 0
            if case .int(let value) = arguments["offset"], value > 0 {
                offset = value
            }

            let contacts = try await self.runContactStore {
                var results: [CNContact] = []
                let request = CNContactFetchRequest(keysToFetch: contactKeys)
                request.unifyResults = true
                request.sortOrder = .userDefault
                try self.contactStore.enumerateContacts(with: request) { contact, _ in
                    results.append(contact)
                }
                return results
            }

            return ContactCard.graph(from: contacts, offset: offset, limit: limit)
        }

        Tool(
            name: "contacts_update",
            description:
                "Update an existing contact and return its Person or Organization card. Supply only the properties to change. phoneNumbers, emailAddresses, and postalAddresses each replace the contact's whole list: a value that you don't send again is deleted, so send the values to keep with the new ones. Contacts results don't show labels, such as mobile or work, so ask the person for the labels of the values to keep. Reading or changing contact notes is not supported.",
            inputSchema: .object(
                properties: ([
                    "identifier": .string(
                        description: "Unique identifier of the contact to update"
                    )
                ] as OrderedDictionary).merging(
                    contactProperties(isUpdate: true),
                    uniquingKeysWith: { new, _ in new }
                ),
                required: ["identifier"]
            ),
            annotations: .init(
                title: "Update Contact",
                readOnlyHint: false,
                destructiveHint: true,
                openWorldHint: false
            )
        ) { arguments in
            guard case let .string(identifier) = arguments["identifier"], !identifier.isEmpty else {
                throw NSError(
                    domain: "ContactsService",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Valid contact identifier required"]
                )
            }

            return try await Self.update(
                in: self.updates,
                areWritesEnabled: { self.areWritesEnabled() },
                saveWithStore: { checkWrites in
                    try await self.runContactStore { () -> (ContactCard?, NotedContactSave.Request?) in
                        let updatedContact = try self.fetchContact(withIdentifier: identifier)
                        let edited = try updatedContact.populate(from: arguments)
                        let noted = try Self.save(
                            updatedContact,
                            edited: edited,
                            checkWrites: checkWrites,
                            execute: { try self.contactStore.execute($0) }
                        )
                        return (ContactCard(updatedContact), noted)
                    }
                },
                saveWithContactsApp: { request, checkWrites in
                    try await NotedContactSave.save(request, beforeSending: checkWrites)
                    return try await self.runContactStore {
                        try request.savedCard { try self.fetchContact(withIdentifier: identifier) }
                    }
                }
            )
        }

        Tool(
            name: "contacts_create",
            description:
                "Create a new contact with the specified information.",
            inputSchema: .object(
                properties: contactProperties(isUpdate: false),
                required: ["givenName"]
            ),
            annotations: .init(
                title: "Create Contact",
                readOnlyHint: false,
                openWorldHint: false
            )
        ) { arguments in
            return try await self.runContactStore {
                let newContact = CNMutableContact()
                try newContact.populate(from: arguments)

                if newContact.givenName.isEmpty {
                    throw NSError(
                        domain: "ContactsService",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Given name is required"]
                    )
                }

                let saveRequest = CNSaveRequest()
                saveRequest.add(newContact, toContainerWithIdentifier: nil)

                try self.contactStore.execute(saveRequest)
                return Person(newContact)
            }
        }
    }
}

extension ContactsService {
    /// Runs the steps of `contacts_update` after every earlier update has ended.
    ///
    /// An update can wait for a while, such as for the person to answer an Automation prompt
    /// in an earlier update, so each save checks again, right before it writes,
    /// that "Allow tools that make changes" is still on.
    ///
    /// - Parameters:
    ///   - saveWithStore: Reads the card, applies the change, and saves it with the contact store,
    ///     after the given check. Returns the card, and the request for Contacts.app
    ///     when the store can't save a card with a note.
    ///   - saveWithContactsApp: Asks Contacts.app to save the card, after the given check.
    ///     Returns the card as it is after the save.
    static func update(
        in updates: SerialOperations,
        areWritesEnabled: @escaping @Sendable () -> Bool,
        saveWithStore:
            @escaping @Sendable (_ checkWrites: @escaping @Sendable () throws -> Void) async throws -> (
                ContactCard?, NotedContactSave.Request?
            ),
        saveWithContactsApp:
            @escaping @Sendable (NotedContactSave.Request, _ checkWrites: @escaping @Sendable () throws -> Void)
            async throws -> ContactCard?
    ) async throws -> ContactCard? {
        let checkWrites: @Sendable () throws -> Void = {
            guard areWritesEnabled() else { throw WritesDisabledError(tool: "contacts_update") }
        }
        // Serialize the fetch, edit, and save together, with the save through Contacts.app,
        // so later updates use the latest contact.
        return try await updates.run {
            let (card, noted) = try await saveWithStore(checkWrites)
            guard let noted else { return card }
            return try await saveWithContactsApp(noted, checkWrites)
        }
    }

    /// Saves `contact` with the store once `checkWrites` passes.
    ///
    /// - Returns: The request for Contacts.app when the store can't save the card because it has a note,
    ///   or `nil` when the store saved it or there is nothing to save.
    static func save(
        _ contact: CNMutableContact,
        edited: Set<String>,
        checkWrites: () throws -> Void,
        execute: (CNSaveRequest) throws -> Void
    ) throws -> NotedContactSave.Request? {
        let saveRequest = CNSaveRequest()
        saveRequest.update(contact)

        try checkWrites()
        do {
            try execute(saveRequest)
        } catch let error as NSError where NotedContactSave.isNeeded(for: error) {
            return edited.isEmpty ? nil : NotedContactSave.Request(contact, fields: edited)
        }
        return nil
    }
}

/// Runs asynchronous operations one at a time, in the order they are given.
actor SerialOperations {
    private var last: Task<Void, Never>?

    /// Runs `operation` once every earlier one has ended.
    /// An operation whose caller is cancelled while it waits never starts.
    func run<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await operation()
        }
        last = Task { _ = await task.result }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// A Contacts card represented as a Schema.org person or organization.
enum ContactCard: Encodable {
    case person(Person)
    case organization(Organization)

    /// Company cards with a given or family name represent people.
    init?(_ contact: CNContact) {
        if let person = Person(contact) {
            self = .person(person)
        } else if contact.contactType == .organization,
            !contact.givenName.isEmpty || !contact.familyName.isEmpty
        {
            guard let copy = contact.mutableCopy() as? CNMutableContact else { return nil }
            copy.contactType = .person
            guard let person = Person(copy) else { return nil }
            self = .person(person)
        } else {
            guard var organization = Organization(contact) else { return nil }
            organization.identifier = contact.identifier
            self = .organization(organization)
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .person(let person):
            try person.encode(to: encoder)
        case .organization(let organization):
            try organization.encode(to: encoder)
        }
    }

    /// Maps cards before paging, preserving the order from Contacts.
    static func graph(from contacts: [CNContact], offset: Int = 0, limit: Int) -> some Encodable {
        let page = contacts.compactMap(ContactCard.init).dropFirst(offset).prefix(limit)
        let includesTypes = page.contains {
            if case .organization = $0 { return true }
            return false
        }
        return JSONLDGraph(page.map { GraphEntry(card: $0, includesType: includesTypes) })
    }

    private struct GraphEntry: Encodable {
        let card: ContactCard
        let includesType: Bool

        private enum CodingKeys: String, CodingKey {
            case type = "@type"
        }

        func encode(to encoder: Encoder) throws {
            try card.encode(to: encoder)
            // Tool results omit nested types by default. Identify each node on pages with organizations.
            if includesType {
                var container = encoder.container(keyedBy: CodingKeys.self)
                switch card {
                case .person:
                    try container.encode("Person", forKey: .type)
                case .organization:
                    try container.encode("Organization", forKey: .type)
                }
            }
        }
    }
}
