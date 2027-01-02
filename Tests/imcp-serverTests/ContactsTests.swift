import Contacts
import CoreGraphics
import Foundation
import ImageIO
import MCP
import Ontology
import UniformTypeIdentifiers
import XCTest

final class ContactsTests: XCTestCase {
    func testSearchKeepsTheContactsThatEveryFilterFinds() {
        let (a, b, c) = (CNMutableContact(), CNMutableContact(), CNMutableContact())
        XCTAssertEqual(ContactsService.contactsInEveryResult([[a, b, c], [c, a]]), [a, c])
        XCTAssertEqual(ContactsService.contactsInEveryResult([[a, b, c], [c, a], [c]]), [c])
        XCTAssertEqual(ContactsService.contactsInEveryResult([[b, a]]), [b, a])
        XCTAssertEqual(ContactsService.contactsInEveryResult([[a], []]), [])
    }

    // MARK: - Photos

    private struct Folders: FilesRootProviding {
        let access: FilesAccess
        func statuses() -> [FilesRootStatus] { [] }
        func withAccess<T>(_ body: (FilesAccess) throws -> T) throws -> T { try body(access) }
    }

    private func image(width: Int, height: Int, metadata: [CFString: Any]? = nil) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), metadata as CFDictionary?)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testPhotoFetchScalesAndOrientsItsDefaultJPEGWithoutSourceMetadata() async throws {
        let original = try image(
            width: 2048,
            height: 1024,
            metadata: [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 45.5152,
                    kCGImagePropertyGPSLatitudeRef: "N",
                    kCGImagePropertyGPSLongitude: 122.6784,
                    kCGImagePropertyGPSLongitudeRef: "W",
                ],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
            ]
        )
        let source = try imageProperties(original)
        XCTAssertEqual(source[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertNotNil(source[kCGImagePropertyGPSDictionary])
        XCTAssertNotNil(
            (source[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal]
        )
        XCTAssertNotNil((source[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel])
        let tool = ContactsService.photoTool { _ in original }

        guard case .data(let mimeType, let jpeg) = try await tool(["identifier": "c1"]) else {
            return XCTFail("Expected an inline image")
        }
        XCTAssertEqual(mimeType, "image/jpeg")
        let properties = try imageProperties(jpeg)
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 512)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 1024)
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int ?? 1, 1)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertNil(
            (properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal]
        )
        XCTAssertNil((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel])
    }

    func testPhotoFetchDoesNotEnlargeASmallImage() async throws {
        let original = try image(width: 64, height: 32)
        let tool = ContactsService.photoTool { _ in original }
        guard case .data(_, let jpeg) = try await tool(["identifier": "c1"]) else {
            return XCTFail("Expected an inline image")
        }
        let properties = try imageProperties(jpeg)
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 64)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 32)
    }

    func testPhotoFetchWritesAFullSizeReferenceWithTheStoredBytes() async throws {
        let original = try encode(image(width: 2048, height: 1536), as: .tiff)
        XCTAssertGreaterThan(original.count, maxSaveDataBytes)
        let files = makePhotoReferenceFiles()
        let connection = UUID()
        let tool = ContactsService.photoTool(files: files) { identifier in
            XCTAssertEqual(identifier, "c1")
            return original
        }
        let result = try await ToolCallContext.$connectionID.withValue(connection) {
            try await tool(["identifier": "c1", "output": "reference", "fullSize": true, "maxDimension": 1])
        }
        let reference = try XCTUnwrap(result.objectValue)
        let url = try XCTUnwrap(reference["contentUrl"]?.stringValue.flatMap(URL.init(string:)))
        XCTAssertEqual(reference["encodingFormat"], "image/tiff")
        XCTAssertEqual(reference["contentSize"], .int(original.count))
        XCTAssertEqual(url.deletingLastPathComponent().path, files.directory(for: connection).path)
        XCTAssertEqual(try Data(contentsOf: url), original)

        files.close(connection)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testPhotoFetchWritesAScaledJPEGReference() async throws {
        let original = try image(width: 128, height: 64)
        let tool = ContactsService.photoTool(files: makePhotoReferenceFiles()) { _ in original }
        let result = try await tool(["identifier": "c1", "output": "reference", "maxDimension": 48.0])
        let reference = try XCTUnwrap(result.objectValue)
        let url = try XCTUnwrap(reference["contentUrl"]?.stringValue.flatMap(URL.init(string:)))
        XCTAssertEqual(url.pathExtension, "jpg")
        XCTAssertEqual(reference["encodingFormat"], "image/jpeg")
        let properties = try imageProperties(Data(contentsOf: url))
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 48)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 24)
    }

    func testPhotoFetchRejectsInvalidOutputArgumentsBeforeLoadingThePhoto() async throws {
        let tool = ContactsService.photoTool { _ in
            XCTFail("Invalid arguments must fail before loading the photo")
            return nil
        }
        let cases: [([String: Value], String)] = [
            (["fullSize": true], "fullSize needs output set to reference"),
            (["fullSize": true, "output": "image"], "fullSize needs output set to reference"),
            (["fullSize": "true"], "fullSize has the wrong type"),
            (["output": 1], "output has the wrong type"),
            (["output": "url"], "output must be image or reference"),
            (["maxDimension": 0], "maxDimension must be from 1 to 4096"),
            (["maxDimension": 4097], "maxDimension must be from 1 to 4096"),
            (["maxDimension": 1.5], "maxDimension has the wrong type"),
        ]
        for (arguments, message) in cases {
            var arguments = arguments
            arguments["identifier"] = "c1"
            do {
                _ = try await tool(arguments)
                XCTFail("Expected a failure for \(arguments)")
            } catch {
                XCTAssertEqual(error.localizedDescription, "Invalid argument: \(message)")
            }
        }
    }

    func testPhotoFetchReportsAContactWithoutAPhoto() async throws {
        let contact = CNMutableContact()
        let photo = contact.imageData
        let tool = ContactsService.photoTool { _ in photo }
        do {
            _ = try await tool(["identifier": .string(contact.identifier)])
            XCTFail("Expected a missing photo error")
        } catch {
            XCTAssertEqual(
                error.localizedDescription,
                "Invalid argument: Contacts has no full-size photo for this contact"
            )
        }
    }

    private func imageProperties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private func makePhotoReferenceFiles() -> ImageExport.ReferenceFiles {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return ImageExport.ReferenceFiles(root: root)
    }

    func testAPhotoComesFromDataOrASharedFolder() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let shared = URL(fileURLWithPath: try XCTUnwrap(FilesAccess.realPath(base.path)))
        let folders = Folders(access: FilesAccess(roots: [FilesRoot(name: "Shared", url: shared)]))
        func photo(_ arguments: [String: Value], isFilesServiceOn: Bool = true) throws -> ContactPhoto? {
            try ContactPhoto(from: arguments, files: folders, isFilesServiceOn: isFilesServiceOn)
        }

        // A photo keeps its size and its bytes, wherever it comes from.
        let large = try image(width: 2048, height: 1024)
        let encoded = Value.string(large.base64EncodedString())
        XCTAssertEqual(try photo(["photo": ["data": encoded]])?.data, large)
        XCTAssertEqual(ContactPhoto.mimeType(of: large), "image/jpeg")
        try large.write(to: shared.appendingPathComponent("a.jpg"))
        XCTAssertEqual(try photo(["photo": ["path": "Shared/a.jpg"]])?.data, large)

        try Data(count: maxSaveDataBytes + 1).write(to: shared.appendingPathComponent("big.jpg"))
        let tooLarge = Value.string(Data(count: maxSaveDataBytes + 1).base64EncodedString())
        for source: Value in [["path": "Shared/big.jpg"], ["data": tooLarge]] {
            XCTAssertThrowsError(try photo(["photo": source])) {
                XCTAssertTrue($0.localizedDescription.contains("use a smaller image"), $0.localizedDescription)
            }
        }
        XCTAssertThrowsError(try photo(["photo": ["path": "Shared/a.jpg"]], isFilesServiceOn: false))
        XCTAssertThrowsError(try photo(["photo": ["path": "Shared/../../a.jpg"]]))

        XCTAssertNil(try photo([:]))
        XCTAssertNil(try photo(["photo": .null, "removePhoto": false]))
        XCTAssertEqual(try photo(["removePhoto": true]), try XCTUnwrap(photo(["photo": .null, "removePhoto": true])))
        XCTAssertNil(try XCTUnwrap(photo(["removePhoto": true])).data)

        let invalid: [[String: Value]] = [
            ["photo": encoded],
            ["photo": [:]],
            ["photo": ["data": "aGVsbG8="]],
            ["photo": ["data": encoded, "path": "Shared/a.jpg"]],
            ["photo": ["data": encoded, "url": "https://example.com/a.jpg"]],
            ["photo": ["data": encoded], "removePhoto": true],
            ["removePhoto": "yes"],
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try photo(arguments), "\(arguments)")
        }
    }

    private func encode(_ jpeg: Data, as type: UTType) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func photo(_ data: Data) throws -> ContactPhoto? {
        try ContactPhoto(
            from: ["photo": ["data": .string(data.base64EncodedString())]],
            files: Folders(access: FilesAccess(roots: [])),
            isFilesServiceOn: false
        )
    }

    func testAnIncompleteOrDamagedPhotoIsRefused() throws {
        let jpeg = try image(width: 400, height: 300)
        for type in [UTType.jpeg, .png, .heic, .tiff, .gif] {
            let whole = try encode(jpeg, as: type)
            XCTAssertEqual(try photo(whole)?.data, whole, type.identifier)
            for count in [whole.count / 2, whole.count * 95 / 100] {
                XCTAssertThrowsError(try photo(whole.prefix(count)), "\(type.identifier), \(count) bytes") {
                    XCTAssertTrue($0.localizedDescription.contains("incomplete or damaged"), $0.localizedDescription)
                }
            }
        }

        var damaged = try encode(jpeg, as: .png)
        damaged[damaged.count / 2] ^= 0xFF
        XCTAssertThrowsError(try photo(damaged))
    }

    func testASmallFileWithAHugeImageIsRefused() throws {
        let huge = try encode(try image(width: 10_000, height: 5_001), as: .png)
        XCTAssertLessThan(huge.count, maxSaveDataBytes)
        XCTAssertThrowsError(try photo(huge)) {
            XCTAssertTrue($0.localizedDescription.contains("10000 x 5001"), $0.localizedDescription)
        }
    }

    /// Shared folders that run a step of the test while a file in them is read.
    private struct InterruptedFolders: FilesRootProviding {
        let access: FilesAccess
        let interrupt: @Sendable () -> Void
        func statuses() -> [FilesRootStatus] { [] }
        func withAccess<T>(_ body: (FilesAccess) throws -> T) throws -> T {
            interrupt()
            return try body(access)
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    func testAPhotoIsNotSavedIfTheCallIsCancelledOrWritesGoOffDuringTheRead() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let shared = URL(fileURLWithPath: try XCTUnwrap(FilesAccess.realPath(base.path)))
        let jpeg = try image(width: 30, height: 20)
        try jpeg.write(to: shared.appendingPathComponent("a.jpg"))
        let access = FilesAccess(roots: [FilesRoot(name: "Shared", url: shared)])
        let arguments: [String: Value] = ["photo": ["path": "Shared/a.jpg"]]

        let unchanged = try await ContactsService.photo(
            from: arguments,
            tool: "contacts_update",
            files: Folders(access: access),
            isFilesServiceOn: true,
            areWritesEnabled: { true }
        )
        XCTAssertEqual(unchanged?.data, jpeg)

        for tool in ["contacts_create", "contacts_update"] {
            let writesOff = Flag()
            do {
                _ = try await ContactsService.photo(
                    from: arguments,
                    tool: tool,
                    files: InterruptedFolders(access: access, interrupt: { writesOff.set() }),
                    isFilesServiceOn: true,
                    areWritesEnabled: { !writesOff.isSet }
                )
                XCTFail("\(tool) went on while writes were off")
            } catch let error as WritesDisabledError {
                XCTAssertEqual(error.tool, tool)
            }
        }

        let started = DispatchSemaphore(value: 0)
        let cancelled = DispatchSemaphore(value: 0)
        let folders = InterruptedFolders(
            access: access,
            interrupt: {
                started.signal()
                cancelled.wait()
            }
        )
        let call = Task {
            try await ContactsService.photo(
                from: arguments,
                tool: "contacts_update",
                files: folders,
                isFilesServiceOn: true,
                areWritesEnabled: { true }
            )
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                started.wait()
                continuation.resume()
            }
        }
        call.cancel()
        cancelled.signal()
        do {
            _ = try await call.value
            XCTFail("A cancelled call went on")
        } catch is CancellationError {}
    }

    func testOnlyFetchingAPhotoIsARead() throws {
        let service = ContactsService.shared
        XCTAssertEqual(service.writeToolNames, ["contacts_create", "contacts_update"])
        XCTAssertTrue(service.tools.contains { $0.name == "contacts_photo_fetch" })
    }

    // MARK: - Arguments

    private func contactWithLists() -> CNMutableContact {
        let contact = CNMutableContact()
        contact.givenName = "Avery"
        contact.phoneNumbers = [
            CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: "1")),
            CNLabeledValue(label: CNLabelHome, value: CNPhoneNumber(stringValue: "2")),
        ]
        contact.emailAddresses = [CNLabeledValue(label: CNLabelWork, value: "a@example.com")]
        let address = CNMutablePostalAddress()
        address.street = "1 Main St"
        contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]
        return contact
    }

    func testAValueOfTheWrongTypeIsAnErrorAndChangesNothing() throws {
        let cases: [(name: String, value: Value, path: String, form: String)] = [
            ("givenName", 5, "givenName", "string"),
            ("phoneNumbers", "408-555-0100", "phoneNumbers", "object"),
            ("phoneNumbers", ["408-555-0100"], "phoneNumbers", "object"),
            ("phoneNumbers", ["mobile": 4_085_550_100], "phoneNumbers.mobile", "string"),
            ("phoneNumbers", ["mobile": .null], "phoneNumbers.mobile", "string"),
            ("phoneNumbers", ["work": "1", "mobile": ["2"]], "phoneNumbers.mobile", "string"),
            ("emailAddresses", 5, "emailAddresses", "object"),
            ("emailAddresses", ["home": true], "emailAddresses.home", "string"),
            ("postalAddresses", "1 Main St", "postalAddresses", "object"),
            ("postalAddresses", ["home": "1 Main St"], "postalAddresses.home", "object"),
            ("postalAddresses", ["home": ["postalCode": 97201]], "postalAddresses.home.postalCode", "string"),
            ("birthday", "1990-04-15", "birthday", "object"),
            ("birthday", ["day": 15], "birthday.month", "integer"),
            ("birthday", ["day": 15, "month": 4, "year": "1990"], "birthday.year", "integer"),
        ]
        for (name, value, path, form) in cases {
            let contact = contactWithLists()
            // The valid change must not happen either.
            XCTAssertThrowsError(try contact.populate(from: ["familyName": "Chen", name: value]), path) {
                let message = $0.localizedDescription
                XCTAssertTrue(message.contains("\(path) must be"), message)
                XCTAssertTrue(message.contains(form), message)
            }
            XCTAssertEqual(contact.givenName, "Avery", path)
            XCTAssertEqual(contact.familyName, "", path)
            XCTAssertEqual(contact.phoneNumbers.map(\.value.stringValue), ["1", "2"], path)
            XCTAssertEqual(contact.emailAddresses.map(\.value), ["a@example.com"], path)
            XCTAssertEqual(contact.postalAddresses.map(\.value.street), ["1 Main St"], path)
            XCTAssertNil(contact.birthday, path)
        }
    }

    func testACardsAddressCanBeSentBackUnchanged() throws {
        let contact = CNMutableContact()
        contact.givenName = "Avery"
        let address = CNMutablePostalAddress()
        address.street = "1 Main St"
        address.city = "Portland"
        address.state = "OR"
        address.postalCode = "97201"
        address.country = "United States"
        contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]

        let card = try JSONDecoder().decode(
            Value.self,
            from: JSONSerialization.data(withJSONObject: json(ContactCard(contact)))
        )
        let sent = try XCTUnwrap(card.objectValue?["address"]?.arrayValue?.first)
        XCTAssertEqual(sent.objectValue?["addressLocality"], "Portland")
        try contact.populate(from: ["postalAddresses": ["home": sent]])

        XCTAssertEqual(contact.postalAddresses.map(\.label), [CNLabelHome])
        XCTAssertEqual(contact.postalAddresses.first?.value, address)
    }

    func testAnAddressFieldThatWouldBeLostIsAnError() throws {
        let cases: [(address: Value, message: String)] = [
            (["street": "2 Main St", "zip": "97201"], "unknown field \"zip\""),
            (["zip": "97201"], "unknown field \"zip\""),
            ([:], "at least one of"),
            (["street": .null], "at least one of"),
            (["street": "2 Main St", "streetAddress": "3 Main St"], "different values"),
        ]
        for (address, expected) in cases {
            let contact = contactWithLists()
            XCTAssertThrowsError(try contact.populate(from: ["postalAddresses": ["home": address]]), expected) {
                let message = $0.localizedDescription
                XCTAssertTrue(message.contains(expected), message)
                if expected != "different values" {
                    XCTAssertTrue(message.contains("street, city, state, postalCode, and country"), message)
                }
            }
            XCTAssertEqual(contact.postalAddresses.map(\.value.street), ["1 Main St"])
        }
    }

    func testANullAddressFieldCountsAsAbsent() throws {
        let contact = contactWithLists()
        try contact.populate(from: ["postalAddresses": ["work": ["street": "2 Main St", "city": .null]]])
        XCTAssertEqual(contact.postalAddresses.map(\.value.street), ["2 Main St"])
        XCTAssertEqual(contact.postalAddresses.map(\.value.city), [""])
    }

    func testAnEmptyValueIsAnErrorAndChangesNothing() throws {
        let cases: [(name: String, value: Value, label: String)] = [
            ("phoneNumbers", ["mobile": ""], "mobile"),
            ("phoneNumbers", ["mobile": " \n\t"], "mobile"),
            ("phoneNumbers", ["work": "3", "Boat": ""], "Boat"),
            ("emailAddresses", ["home": ""], "home"),
            ("emailAddresses", ["home": "\u{A0}"], "home"),
            ("postalAddresses", ["work": ["street": ""]], "work"),
            ("postalAddresses", ["work": ["streetAddress": " ", "city": "", "country": .null]], "work"),
        ]
        for (name, value, label) in cases {
            let contact = contactWithLists()
            XCTAssertThrowsError(try contact.populate(from: ["familyName": "Chen", name: value]), "\(name) \(value)") {
                XCTAssertEqual(
                    $0.localizedDescription,
                    "Invalid argument: \(name).\(label) is empty. To leave a value out of the list, omit its label. To remove every value, send an empty object, {}, as \(name)."
                )
            }
            XCTAssertEqual(contact.familyName, "")
            XCTAssertEqual(contact.phoneNumbers.map(\.value.stringValue), ["1", "2"])
            XCTAssertEqual(contact.emailAddresses.map(\.value), ["a@example.com"])
            XCTAssertEqual(contact.postalAddresses.map(\.value.street), ["1 Main St"])

            // contacts_create fills a new contact in the same way.
            XCTAssertThrowsError(try CNMutableContact().populate(from: ["givenName": "Avery", name: value]))
        }
    }

    func testAnEmptyObjectRemovesEveryValue() throws {
        let contact = contactWithLists()
        try contact.populate(from: ["phoneNumbers": [:]])
        XCTAssertEqual(contact.phoneNumbers, [])
        XCTAssertEqual(contact.emailAddresses.count, 1)
        XCTAssertEqual(contact.postalAddresses.count, 1)
        try contact.populate(from: ["emailAddresses": [:], "postalAddresses": [:]])
        XCTAssertEqual(contact.emailAddresses, [])
        XCTAssertEqual(contact.postalAddresses, [])
    }

    func testAnAddressCanHaveAnEmptyField() throws {
        let contact = contactWithLists()
        try contact.populate(from: ["postalAddresses": ["work": ["street": "", "city": "Portland"]]])
        XCTAssertEqual(contact.postalAddresses.map(\.value.city), ["Portland"])
    }

    func testTheListsSayHowToRemoveValues() throws {
        for isUpdate in [true, false] {
            let properties = contactProperties(isUpdate: isUpdate)
            for name in ["phoneNumbers", "emailAddresses", "postalAddresses"] {
                let schema = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(properties[name]))
                let description = try XCTUnwrap(schema.objectValue?["description"]?.stringValue)
                XCTAssertTrue(description.contains("An empty value is an error"), description)
                XCTAssertEqual(description.contains("send an empty object to remove them all"), isUpdate, description)
            }
        }
    }

    func testAListReplacesOnlyItsOwnValues() throws {
        let contact = contactWithLists()
        try contact.populate(from: ["phoneNumbers": ["mobile": "3"], "emailAddresses": .null])
        XCTAssertEqual(contact.phoneNumbers.map(\.value.stringValue), ["3"])
        XCTAssertEqual(contact.phoneNumbers.map(\.label), [CNLabelPhoneNumberMobile])
        XCTAssertEqual(contact.emailAddresses.count, 1)
        XCTAssertEqual(contact.postalAddresses.count, 1)

        try contact.populate(from: ["birthday": ["day": 15, "month": 4]])
        XCTAssertEqual(contact.birthday?.month, 4)
        XCTAssertNil(contact.birthday?.year)
    }

    func testTheUpdateToolSaysThatItReplacesLists() throws {
        let tools = ContactsService.shared.tools
        let update = try XCTUnwrap(tools.first { $0.name == "contacts_update" })
        XCTAssertTrue(update.description.contains("replace the contact's whole list"))
        XCTAssertTrue(update.description.contains("results don't show labels"))
        func descriptions(_ name: String) throws -> [String] {
            let tool = try XCTUnwrap(tools.first { $0.name == name })
            let schema = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(tool.inputSchema))
            let properties = try XCTUnwrap(schema.objectValue?["properties"]?.objectValue)
            return try ["phoneNumbers", "emailAddresses", "postalAddresses"].map {
                try XCTUnwrap(properties[$0]?.objectValue?["description"]?.stringValue)
            }
        }
        XCTAssertTrue(try descriptions("contacts_update").allSatisfy { $0.contains("send the ones to keep too") })
        XCTAssertFalse(try descriptions("contacts_create").contains { $0.contains("deleted") })
    }

    // MARK: - Cards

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
