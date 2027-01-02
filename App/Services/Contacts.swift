import Contacts
import Foundation
import ImageIO
import JSONSchema
import OSLog
import Ontology
import OrderedCollections
import UniformTypeIdentifiers
import zlib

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

    var properties: OrderedDictionary<String, JSONSchema> = [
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
        "photo": .object(
            description:
                "The contact's photo, as data or path, not both: an image file of up to \(maxSaveDataBytes) bytes and \(ContactPhoto.maxPixels) pixels. iMCP saves the file unchanged, with any metadata that it has, such as the location where a photo was taken."
                + (isUpdate ? " Replaces the photo that the contact has, which can't be recovered." : ""),
            properties: [
                "data": .string(
                    description:
                        "The image file's content in base64, or as a data URL that ends in base64 data"
                ),
                "path": .string(
                    description:
                        "The path of an image file in a folder shared with the Files service, which starts with the folder's name"
                ),
            ],
            additionalProperties: false
        ),
    ]
    if isUpdate {
        properties["removePhoto"] = .boolean(
            description: "Remove the contact's photo, which can't be recovered. Can't be true together with photo.",
            default: false
        )
    }
    return properties
}

/// What a call does to a contact's photo.
struct ContactPhoto: Equatable, Sendable {
    /// The new photo's file, unchanged, or nil to remove the photo that the contact has.
    var data: Data?

    /// Reads `photo` and `removePhoto`, or returns nil if the call leaves the photo as it is.
    init?(from arguments: [String: Value], files: any FilesRootProviding, isFilesServiceOn: Bool) throws {
        let isRemoval = try arguments.bool("removePhoto") ?? false
        let photo: [String: Value]
        switch arguments["photo"] {
        case nil, .null:
            guard isRemoval else { return nil }
            return
        case .object(let object):
            photo = object
        default:
            throw ArgumentError.invalid("photo must be an object with data or path")
        }
        guard !isRemoval else {
            throw ArgumentError.invalid("give photo or removePhoto, not both")
        }
        try photo.rejectUnknownKeys(allowed: ["data", "path"])

        let data: Data
        let source: PhotosService.SaveRequest.Source
        do {
            source = try PhotosService.saveRequest(from: photo).source
        } catch PhotosService.PhotosError.dataTooLarge {
            throw Self.tooLarge
        }
        switch source {
        case .data(let content):
            data = content
        case .path(let path):
            data = try PhotosService.withSharedFile(path, files: files, isFilesServiceOn: isFilesServiceOn) {
                input,
                _ in
                try input.read(upToCount: maxSaveDataBytes + 1) ?? Data()
            }
            guard data.count <= maxSaveDataBytes else { throw Self.tooLarge }
        }
        try Self.checkImage(data)
        self.data = data
    }

    private static let tooLarge = ArgumentError.invalid(
        "the photo is over \(maxSaveDataBytes) bytes; use a smaller image. Nothing was saved."
    )

    /// The most pixels that a new photo can have, which leaves room for a 48-megapixel camera.
    static let maxPixels = 50_000_000

    /// Throws unless `data` is an image that decodes completely and has at most ``maxPixels``.
    private static func checkImage(_ data: Data) throws {
        let unreadable = ArgumentError.invalid(
            "the photo isn't an image that iMCP can read, such as a JPEG or PNG file, or it's incomplete or damaged. Nothing was saved."
        )
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw unreadable }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { throw unreadable }
        // A small file can hold a huge image, so check the size before anything decodes it.
        guard width <= maxPixels / height else {
            throw ArgumentError.invalid(
                "the photo is \(width) x \(height), over \(maxPixels) pixels; use a smaller image. Nothing was saved."
            )
        }
        // ImageIO reports a damaged JPEG in the status, and only after the pixels were decoded.
        guard mimeType(of: data) != nil,
            let image = CGImageSourceCreateImageAtIndex(source, index, nil),
            image.dataProvider?.data != nil,
            CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
            CGImageSourceGetType(source) as String? != UTType.png.identifier || isIntactPNG(data)
        else { throw unreadable }
    }

    /// Whether every chunk of a PNG file up to its end chunk is there and matches its checksum.
    ///
    /// ImageIO fills in the missing pixels of a damaged PNG file without reporting an error.
    private static func isIntactPNG(_ data: Data) -> Bool {
        func integer(_ bytes: Data) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }
        // A chunk is a 4-byte length, a 4-byte type, the content, and a 4-byte checksum of the type and content.
        var rest = data.dropFirst(8)
        while rest.count >= 12 {
            let length = integer(rest.prefix(4))
            guard length <= rest.count - 12 else { return false }
            let checked = rest.dropFirst(4).prefix(4 + length)
            let checksum = checked.withUnsafeBytes {
                crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))
            }
            guard Int(checksum) == integer(rest.dropFirst(8 + length).prefix(4)) else { return false }
            if checked.prefix(4) == Data("IEND".utf8) { return true }
            rest = rest.dropFirst(12 + length)
        }
        return false
    }

    /// The MIME type of an image file, or nil if `data` isn't an image.
    static func mimeType(of data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceCreateImageAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) != nil,
            let type = CGImageSourceGetType(source),
            let mimeType = UTType(type as String)?.preferredMIMEType,
            mimeType.hasPrefix("image/")
        else { return nil }
        return mimeType
    }
}

final class ContactsService: Service {
    private let contactStore = CNContactStore()
    private let contactStoreQueue = DispatchQueue(label: "iMCP.contacts", qos: .utility)
    private static let photoQueue = DispatchQueue(label: "iMCP.contacts.photos", qos: .utility)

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
    private func fetchContact(
        withIdentifier identifier: String,
        extraKeys: [CNKeyDescriptor] = []
    ) throws -> CNMutableContact {
        // Preserve the stored identity and leave unfetched fields untouched.
        let request = CNContactFetchRequest(keysToFetch: contactKeys + extraKeys)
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

    /// Reads the photo arguments off the cooperative threads, since a file in a shared folder can be slow to read.
    ///
    /// After the read, a cancelled call and "Allow tools that make changes" are checked again,
    /// so that `tool` doesn't save if the call was cancelled or the setting was turned off.
    static func photo(
        from arguments: [String: Value],
        tool: String,
        files: any FilesRootProviding = FilesRootStore.shared,
        isFilesServiceOn: Bool = PhotosService.isFilesServiceOn,
        areWritesEnabled: () -> Bool
    ) async throws -> ContactPhoto? {
        let photo = try await Task.detached {
            try ContactPhoto(from: arguments, files: files, isFilesServiceOn: isFilesServiceOn)
        }.value
        try Task.checkCancellation()
        guard areWritesEnabled() else { throw WritesDisabledError(tool: tool) }
        return photo
    }

    /// The `identifier` argument.
    private static func identifier(from arguments: [String: Value]) throws -> String {
        guard case let .string(identifier) = arguments["identifier"], !identifier.isEmpty else {
            throw NSError(
                domain: "ContactsService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Valid contact identifier required"]
            )
        }
        return identifier
    }

    private static func notFound(_ identifier: String) -> NSError {
        NSError(
            domain: "ContactsService",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Contact not found with identifier: \(identifier)"]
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

    /// Builds the photo tool with a loader that supplies the bytes stored for a contact.
    static func photoTool(
        files: ImageExport.ReferenceFiles = ImageExport.referenceFiles,
        fetch: @escaping @Sendable (String) async throws -> Data?
    ) -> Tool {
        Tool(
            name: "contacts_photo_fetch",
            description: """
                Fetch a contact's photo as an upright JPEG scaled to fit maxDimension, \
                without its location or other metadata. A contact without a photo returns an error. \
                Before replacing or removing a photo, save a copy with output set to reference and fullSize set to true. \
                Copy the file from its URL before the connection closes.
                """,
            inputSchema: .object(
                properties: [
                    "identifier": .string(
                        description: "The @id of the contact, as returned by contacts_search"
                    ),
                    "maxDimension": ImageExport.dimensionProperty,
                    "output": ImageExport.outputProperty,
                    "fullSize": ImageExport.fullSizeProperty(store: "Contacts"),
                ],
                required: ["identifier"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Fetch Contact Photo",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let identifier = try Self.identifier(from: arguments)
            let maxDimension = try ImageExport.maxDimension(from: arguments)
            let output = try ImageExport.output(from: arguments)
            let fullSize = try ImageExport.fullSize(from: arguments, output: output)
            guard let data = try await fetch(identifier) else {
                throw ArgumentError.invalid("Contacts has no full-size photo for this contact")
            }
            try Task.checkCancellation()
            let connectionID = ToolCallContext.connectionID
            return try await withCheckedThrowingContinuation { continuation in
                photoQueue.async {
                    continuation.resume(
                        with: Result {
                            try Self.exportPhoto(
                                data,
                                identifier: identifier,
                                maxDimension: maxDimension,
                                output: output,
                                fullSize: fullSize,
                                files: files,
                                connectionID: connectionID
                            )
                        }
                    )
                }
            }
        }
    }

    private static func exportPhoto(
        _ data: Data,
        identifier: String,
        maxDimension: Int,
        output: ImageExport.Output,
        fullSize: Bool,
        files: ImageExport.ReferenceFiles,
        connectionID: UUID?
    ) throws -> Value {
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let index = source.map(CGImageSourceGetPrimaryImageIndex) ?? 0
        let properties = source.flatMap {
            CGImageSourceCopyPropertiesAtIndex($0, index, nil) as? [CFString: Any]
        }
        let width = properties?[kCGImagePropertyPixelWidth] as? Int
        let height = properties?[kCGImagePropertyPixelHeight] as? Int
        if fullSize {
            let type = source.flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
            let url = try ImageExport.writeReferenceFile(
                data,
                pathExtension: type?.preferredFilenameExtension ?? "dat",
                files: files,
                connectionID: connectionID
            )
            return ImageExport.referenceValue(
                id: identifier,
                url: url,
                encodingFormat: type?.preferredMIMEType ?? type?.identifier,
                size: data.count,
                width: width,
                height: height
            )
        }

        let size = ImageExport.targetSize(
            width: width ?? 0,
            height: height ?? 0,
            maxDimension: maxDimension
        )
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height)),
            ] as [CFString: Any]
        guard let source,
            let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
        else {
            throw ArgumentError.invalid("the contact's photo isn't an image that iMCP can read")
        }
        return try ImageExport.jpegResult(
            of: image,
            id: identifier,
            output: output,
            files: files,
            connectionID: connectionID
        )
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

        Self.photoTool { identifier in
            try await self.runContactStore {
                let contacts = try self.contactStore.unifiedContacts(
                    matching: CNContact.predicateForContacts(withIdentifiers: [identifier]),
                    keysToFetch: [CNContactImageDataKey as CNKeyDescriptor]
                )
                guard let contact = contacts.first else { throw Self.notFound(identifier) }
                return contact.imageData
            }
        }

        Tool(
            name: "contacts_update",
            description:
                "Update an existing contact and return its Person or Organization card. Supply only the properties to change. phoneNumbers, emailAddresses, and postalAddresses each replace the contact's whole list: a value that you don't send again is deleted, so send the values to keep with the new ones. Contacts results don't show labels, such as mobile or work, so ask the person for the labels of the values to keep. Before replacing or removing a photo, save a copy with contacts_photo_fetch using output set to reference and fullSize set to true. Copy the file from its URL before the connection closes. Reading or changing contact notes is not supported.",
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
            let identifier = try Self.identifier(from: arguments)
            let photo = try await Self.photo(
                from: arguments,
                tool: "contacts_update",
                areWritesEnabled: { self.areWritesEnabled() }
            )

            return try await Self.update(
                in: self.updates,
                areWritesEnabled: { self.areWritesEnabled() },
                saveWithStore: { checkWrites in
                    try await self.runContactStore { () -> (ContactCard?, NotedContactSave.Request?) in
                        let photoKeys = photo == nil ? [] : [CNContactImageDataKey as CNKeyDescriptor]
                        let updatedContact = try self.fetchContact(withIdentifier: identifier, extraKeys: photoKeys)
                        let edited = try updatedContact.populate(from: arguments)
                        if let photo { updatedContact.imageData = photo.data }
                        let noted = try Self.save(
                            updatedContact,
                            edited: edited,
                            includesPhoto: photo != nil,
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
            let photo = try await Self.photo(
                from: arguments,
                tool: "contacts_create",
                areWritesEnabled: { self.areWritesEnabled() }
            )
            return try await self.runContactStore {
                let newContact = CNMutableContact()
                try newContact.populate(from: arguments)
                newContact.imageData = photo?.data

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
        includesPhoto: Bool = false,
        checkWrites: () throws -> Void,
        execute: (CNSaveRequest) throws -> Void
    ) throws -> NotedContactSave.Request? {
        let saveRequest = CNSaveRequest()
        saveRequest.update(contact)

        try checkWrites()
        do {
            try execute(saveRequest)
        } catch let error as NSError where NotedContactSave.isNeeded(for: error) && !includesPhoto {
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
