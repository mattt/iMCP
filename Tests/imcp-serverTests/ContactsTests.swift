import Contacts
import CoreGraphics
import Foundation
import ImageIO
import MCP
import Ontology
import UniformTypeIdentifiers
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
        // The save keeps the taken-back entry from counting as an unsaved change in the next update.
        XCTAssertEqual(run.history, ["add new1", "delete new1", "save"])
        XCTAssertEqual(try notedSaveError(run).code, 3)
    }

    /// A save in Contacts would include changes that aren't part of the update, such as a person's own edits.
    func testUnsavedChangesInContactsStopTheUpdate() throws {
        for newPhones in [["555-0103"], nil] {
            let run = try runNotedSave(phones: ["A", "B"], newPhones: newPhones, failures: ["unsaved"])
            XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unsavedChanges)
            XCTAssertEqual(run.phones, ["A", "B"])
            XCTAssertEqual(run.history, [])
            let error = try notedSaveError(run)
            XCTAssertEqual(error.code, 6)
            XCTAssertTrue(error.localizedDescription.contains("unsaved changes"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("Nothing was changed"), error.localizedDescription)
        }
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

    /// Sync removes a new phone before any earlier one comes off, so the earlier ones stay.
    func testANewEntryRemovedDuringTheUpdateKeepsTheEarlierOnes() throws {
        let one = try runNotedSave(phones: ["A"], newPhones: ["555-0103"], failures: ["sync new"])
        XCTAssertEqual(one.error?.number, NotedContactSave.ScriptError.conflict)
        XCTAssertEqual(one.phones, ["A"])
        XCTAssertEqual(one.history, ["add new1"])
        try assertReportsAConflict(one, removed: 0)

        // The new phone that is left is taken back.
        let two = try runNotedSave(phones: ["A"], newPhones: ["555-0103", "555-0104"], failures: ["sync new"])
        XCTAssertEqual(two.error?.number, NotedContactSave.ScriptError.conflict)
        XCTAssertEqual(two.phones, ["A"])
        XCTAssertEqual(two.history, ["add new1", "add new2", "delete new2"])
        try assertReportsAConflict(two, removed: 1)
    }

    /// Each list has its own check: here the phones are all there, but the new email address is gone.
    func testEachListIsCheckedBeforeAnyEntryIsRemoved() throws {
        let run = try runNotedSave(
            phones: ["A"],
            newPhones: ["555-0103"],
            emails: ["E"],
            newEmails: ["avery@example.com"],
            failures: ["sync new email"]
        )
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.conflict)
        XCTAssertEqual(run.phones, ["A"])
        XCTAssertEqual(run.emails, ["E"])
        XCTAssertEqual(run.history, ["add new1", "add new2", "delete new1"])
        try assertReportsAConflict(run, removed: 1)
    }

    func testReplacingTwoListsRemovesOnlyTheirEarlierEntries() throws {
        let run = try runNotedSave(
            phones: ["A", "B"],
            newPhones: ["555-0103"],
            emails: ["E"],
            newEmails: ["avery@example.com"]
        )
        XCTAssertNil(run.error)
        XCTAssertEqual(run.phones, ["new1"])
        XCTAssertEqual(run.emails, ["new2"])
        XCTAssertEqual(run.history, ["add new1", "add new2", "delete A", "delete B", "delete E", "save"])
    }

    func testAnEmptyReplacementRemovesTheEarlierEntries() throws {
        let run = try runNotedSave(phones: ["A", "B"], newPhones: [])
        XCTAssertNil(run.error)
        XCTAssertEqual(run.phones, [])
        XCTAssertEqual(run.history, ["delete A", "delete B", "save"])
    }

    /// An entry that something else adds during the update is neither replaced nor taken back.
    func testAnEntryAddedElsewhereDuringTheUpdateIsAConflict() throws {
        let run = try runNotedSave(phones: ["A"], newPhones: ["555-0103"], failures: ["sync other"])
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.conflict)
        XCTAssertEqual(run.phones, ["A", "C"])
        XCTAssertEqual(run.history, ["add new1", "delete new1"])
        try assertReportsAConflict(run, removed: 1)
    }

    /// Sync removes the new phone after the check of the lists: right before the first removal,
    /// and then between the two removals.
    func testANewEntryRemovedBeforeARemovalStopsTheRemovals() throws {
        let first = try runNotedSave(phones: ["A", "B"], newPhones: ["555-0103"], failures: ["late sync new"])
        XCTAssertEqual(first.error?.number, NotedContactSave.ScriptError.unknown)
        XCTAssertEqual(first.phones, ["A", "B"])
        XCTAssertEqual(try notedSaveError(first).code, 5)

        let second = try runNotedSave(
            phones: ["A", "B"],
            newPhones: ["555-0103"],
            failures: ["sync new after a removal"]
        )
        XCTAssertEqual(second.error?.number, NotedContactSave.ScriptError.unknown)
        XCTAssertEqual(second.phones, ["B"])
        XCTAssertEqual(try notedSaveError(second).code, 5)
    }

    func testANewEntryMissingAfterTheSaveIsAnUnknownOutcome() throws {
        let run = try runNotedSave(phones: ["A"], newPhones: ["555-0103"], failures: ["sync new at save"])
        XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unknown)
        XCTAssertEqual(run.history, ["add new1", "delete A", "save"])
        XCTAssertEqual(try notedSaveError(run).code, 5)
    }

    /// Contacts adds the second phone, but the script can't learn its ID, and the phone isn't in the list yet.
    /// The first phone is taken back, and the outcome is still unknown.
    func testAnAddedEntryWithoutAUsableIDIsAnUnknownOutcome() throws {
        for failure in ["ID error", "empty ID", "missing ID", "earlier ID", "repeated ID"] {
            let run = try runNotedSave(
                phones: ["A", "B"],
                newPhones: ["555-0103", "555-0104"],
                failures: [failure]
            )
            XCTAssertEqual(run.error?.number, NotedContactSave.ScriptError.unknown, failure)
            XCTAssertEqual(run.phones, ["A", "B"], failure)
            XCTAssertEqual(run.history, ["add new1", "add new2", "delete new1"], failure)
            XCTAssertEqual(try notedSaveError(run).code, 5, failure)
        }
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

    /// Contacts.app rewrites only what the call really changed, so omitted or null properties leave the card alone.
    func testOnlyEditedPropertiesAreSaved() throws {
        let contact = CNMutableContact()
        let address = CNMutablePostalAddress()
        address.city = "Montpelier"
        address.subLocality = "Downtown"
        contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]

        let edited = try contact.populate(from: [
            "identifier": "id",
            "jobTitle": "Editor",
            "familyName": .null,
            "phoneNumbers": ["mobile": "+1-202-555-0100"],
            "emailAddresses": .null,
            "postalAddresses": .null,
            "birthday": .null,
        ])
        XCTAssertEqual(edited, ["jobTitle", "phoneNumbers"])
        XCTAssertEqual(contact.postalAddresses.first?.value.subLocality, "Downtown")

        // Each list has its flag before its labels and values.
        let parameters = NotedContactSave.Request(contact, fields: edited).subroutine.parameters
        let flags = parameters.compactMap { if case .boolean(let flag) = $0 { flag } else { nil } }
        XCTAssertEqual(flags, [false, false, false, true, true, false, false, false])
    }

    /// The card in the result is the one read after the save, not the one built before the script ran.
    func testAnUpdateThroughContactsAppReturnsTheCardReadAfterTheSave() async throws {
        let card = try await ContactsService.update(
            in: SerialOperations(),
            areWritesEnabled: { true },
            saveWithStore: { _ in
                let edited = CNMutableContact()
                edited.givenName = "Avery"
                edited.jobTitle = "Before the save"
                return (ContactCard(edited), NotedContactSave.Request(edited, fields: ["givenName"]))
            },
            saveWithContactsApp: { request, _ in
                try request.savedCard {
                    let saved = CNMutableContact()
                    saved.givenName = "Avery"
                    saved.jobTitle = "After the save"
                    return saved
                }
            }
        )
        let saved = try json(XCTUnwrap(card))
        XCTAssertTrue(String(describing: saved).contains("After the save"), String(describing: saved))
    }

    func testASavedCardWithoutTheRequestedValuesIsAnUnknownOutcome() throws {
        func contact(phones: [String], jobTitle: String = "Editor") -> CNMutableContact {
            let contact = CNMutableContact()
            contact.jobTitle = jobTitle
            contact.phoneNumbers = phones.map {
                CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0))
            }
            return contact
        }
        let requested = contact(phones: ["+1-202-555-0103", "+1-202-555-0104"])
        let request = NotedContactSave.Request(requested, fields: ["jobTitle", "phoneNumbers"])

        let lost = contact(phones: ["+1-202-555-0104"])
        XCTAssertThrowsError(try request.savedCard { lost }) { error in
            XCTAssertEqual((error as NSError).code, 5)
            XCTAssertTrue(error.localizedDescription.contains("for phoneNumbers."), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("Read the card again"), error.localizedDescription)
        }
        let unsaved = contact(phones: ["+1-202-555-0103", "+1-202-555-0104"], jobTitle: "Writer")
        XCTAssertThrowsError(try request.savedCard { unsaved }) { error in
            XCTAssertTrue(error.localizedDescription.contains("for jobTitle."), error.localizedDescription)
        }
        XCTAssertThrowsError(try request.savedCard { throw CocoaError(.fileNoSuchFile) }) { error in
            XCTAssertEqual((error as NSError).code, 5)
        }
    }

    /// Contacts may write a value in another form, and the contact store adds the entries of linked cards.
    func testASavedCardMayDifferInForm() throws {
        let address = CNMutablePostalAddress()
        address.street = "1 Main St\nApt 2"
        address.city = "Montpelier"
        let requested = CNMutableContact()
        requested.phoneNumbers = [
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+1-202-555-0103"))
        ]
        requested.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]
        requested.birthday = DateComponents(month: 2, day: 3)
        let request = NotedContactSave.Request(requested, fields: ["phoneNumbers", "postalAddresses", "birthday"])

        let savedAddress = CNMutablePostalAddress()
        savedAddress.street = "1 Main St\rApt 2"
        savedAddress.city = "Montpelier"
        savedAddress.isoCountryCode = "us"
        let saved = CNMutableContact()
        saved.givenName = "Avery"
        saved.phoneNumbers = [
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+1 (202) 555-0103")),
            CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: "+1-202-555-0199")),
        ]
        saved.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: savedAddress)]
        saved.birthday = DateComponents(year: 1604, month: 2, day: 3)
        XCTAssertNotNil(try request.savedCard { saved })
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
    /// "Allow tools that make changes" goes off once B's turn comes, before its save with the store,
    /// so B saves nothing.
    func testAQueuedStoreSaveChecksTheWriteSettingAgain() async throws {
        try await assertQueuedUpdateSavesNothing(throughContactsApp: false)
    }

    /// The same, but the setting goes off while the store refuses B's card,
    /// so only the check right before the script can stop the save.
    func testAQueuedContactsAppSaveChecksTheWriteSettingAgain() async throws {
        try await assertQueuedUpdateSavesNothing(throughContactsApp: true)
    }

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

    // MARK: - Noted card saves

    /// A `CardStore` that keeps a card's phones and email addresses in memory and sends no Apple events.
    ///
    /// `setUp` sets the card's entries and the failures to cause:
    /// - "no reply" adds the first entry and then fails as an Apple event without a reply does.
    /// - "refuse" fails the second entry without adding it.
    /// - "cleanup" fails every removal, and "save" fails every save.
    /// - "unsaved" makes Contacts report unsaved changes.
    /// - "sync" removes phone A when an entry is added,
    ///   and "late sync" removes it when the card's other properties are set.
    /// - "sync new" removes the first new entry in place of phone A, and "late sync new" does so later.
    ///   "sync new after a removal" and "sync new at save" remove it at those steps.
    /// - "sync new email" removes the second new entry when it is added.
    /// - "sync other" adds phone C, which isn't part of the update.
    /// - "ID error", "empty ID", "missing ID", "earlier ID", and "repeated ID" give the second new entry
    ///   no usable ID and leave it out of the card's list.
    private static let memoryCardStore = """
        script CardStore
            property phones : {}
            property emails : {}
            property failures : {}
            property addCount : 0
            property history : {}
            property reads : {}

            on findCard(personID)
            end findCard

            on entryIDs(theKind)
                set end of reads to theKind
                if theKind is "phone" then return items of phones
                if theKind is "email" then return items of emails
                return {}
            end entryIDs

            on addPhone(theLabel, theValue)
                return my addEntry("phone")
            end addPhone

            on addEmail(theLabel, theValue)
                return my addEntry("email")
            end addEmail

            on addEntry(theKind)
                set addCount to addCount + 1
                if failures contains "refuse" and addCount is 2 then error "refused" number -10000
                set theID to "new" & addCount
                if not (addCount is 2 and my hasIDFailure()) then
                    if theKind is "phone" then
                        set end of phones to theID
                    else
                        set end of emails to theID
                    end if
                end if
                set end of history to "add " & theID
                if failures contains "sync" then my removeEntry("A")
                if failures contains "sync new" then my removeEntry("new1")
                if failures contains "sync new email" then my removeEntry("new2")
                if failures contains "sync other" then set end of phones to "C"
                if failures contains "no reply" then error "AppleEvent timed out." number -1712
                return theID
            end addEntry

            on hasIDFailure()
                repeat with theFailure in {"ID error", "empty ID", "missing ID", "earlier ID", "repeated ID"}
                    if failures contains (contents of theFailure) then return true
                end repeat
                return false
            end hasIDFailure

            on idOfEntry(theEntry)
                if theEntry is "new2" then
                    if failures contains "ID error" then error "Can't get id." number -1728
                    if failures contains "empty ID" then return ""
                    if failures contains "missing ID" then return missing value
                    if failures contains "earlier ID" then return "A"
                    if failures contains "repeated ID" then return "new1"
                end if
                return theEntry
            end idOfEntry

            on deleteEntry(theKind, theID)
                if failures contains "cleanup" then error "refused" number -10000
                if my entryIDs(theKind) does not contain theID then error "Can't get " & theKind & "." number -1728
                my removeEntry(theID)
                set end of history to "delete " & theID
                if failures contains "sync new after a removal" then my removeEntry("new1")
            end deleteEntry

            on removeEntry(theID)
                set phones to my listWithout(phones, theID)
                set emails to my listWithout(emails, theID)
            end removeEntry

            on listWithout(theIDs, theID)
                set kept to {}
                repeat with entryID in theIDs
                    if contents of entryID is not theID then set end of kept to contents of entryID
                end repeat
                return kept
            end listWithout

            on setFields(setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setBirthday, theDate)
                if failures contains "late sync" then my removeEntry("A")
                if failures contains "late sync new" then my removeEntry("new1")
            end setFields

            on hasUnsavedChanges()
                return failures contains "unsaved"
            end hasUnsavedChanges

            on saveChanges()
                if failures contains "save" then error "AppleEvent timed out." number -1712
                set end of history to "save"
                if failures contains "sync new at save" then my removeEntry("new1")
            end saveChanges
        end script

        on setUp(thePhones, theEmails, theFailures)
            set CardStore's phones to thePhones
            set CardStore's emails to theEmails
            set CardStore's failures to theFailures
        end setUp

        on phonesOnCard()
            return CardStore's phones
        end phonesOnCard

        on emailsOnCard()
            return CardStore's emails
        end emailsOnCard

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
        let emails: [String]
        let history: [String]
        /// The kinds of entries whose IDs the script read.
        let reads: [String]
    }

    /// Runs `saveCard` with a memory card store, to replace the card's phones with `newPhones`
    /// and its email addresses with `newEmails`, or to change only the given name when both are `nil`.
    private func runNotedSave(
        phones: [String],
        newPhones: [String]?,
        emails: [String] = [],
        newEmails: [String]? = nil,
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

        let setUp = NSAppleScript.Subroutine("setUp", [.strings(phones), .strings(emails), .strings(failures)])
        XCTAssertNil(call(setUp).1)
        let contact = CNMutableContact()
        contact.givenName = "Avery"
        contact.phoneNumbers = (newPhones ?? []).map {
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0))
        }
        contact.emailAddresses = (newEmails ?? []).map { CNLabeledValue(label: CNLabelHome, value: $0 as NSString) }
        var fields: Set<String> = []
        if newPhones != nil { fields.insert("phoneNumbers") }
        if newEmails != nil { fields.insert("emailAddresses") }
        let request = NotedContactSave.Request(contact, fields: fields.isEmpty ? ["givenName"] : fields)
        let (_, error) = call(request.subroutine)
        return NotedSaveRun(
            error: error,
            phones: try strings("phonesOnCard"),
            emails: try strings("emailsOnCard"),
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
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let entered = AsyncStream.makeStream(of: Void.self)
        let asked = AsyncStream.makeStream(of: Void.self)
        let release = AsyncStream.makeStream(of: Void.self)
        // Its `saveCard` succeeds, so a script that runs makes the second update succeed.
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
                    events.withLock { $0.append("first saved") }
                    return nil
                }
            )
        }
        for await _ in entered.stream { break }

        let second = Task {
            asked.continuation.yield()
            return try await ContactsService.update(
                in: updates,
                areWritesEnabled: { writes.withLock { $0 } },
                saveWithStore: { checkWrites in
                    events.withLock { $0.append("second started") }
                    if !throughContactsApp { writes.withLock { $0 = false } }
                    let noted = try ContactsService.save(
                        editedContact(),
                        edited: ["givenName"],
                        checkWrites: checkWrites,
                        execute: { _ in
                            events.withLock { $0.append("second reached the store") }
                            if throughContactsApp {
                                writes.withLock { $0 = false }
                                throw NSError(domain: NSCocoaErrorDomain, code: 134092)
                            }
                        }
                    )
                    return (nil, noted)
                },
                saveWithContactsApp: { request, checkWrites in
                    events.withLock { $0.append("second asked Contacts.app") }
                    try await NotedContactSave.save(request, source: source, beforeSending: checkWrites)
                    events.withLock { $0.append("second ran the script") }
                    return nil
                }
            )
        }
        for await _ in asked.stream { break }
        release.continuation.yield()

        _ = try await first.value
        do {
            _ = try await second.value
            XCTFail("The second update saved after writes were turned off")
        } catch let error as WritesDisabledError {
            XCTAssertEqual(error, WritesDisabledError(tool: "contacts_update"))
        }
        XCTAssertEqual(
            events.withLock { $0 },
            ["first saved", "second started"]
                + (throughContactsApp ? ["second reached the store", "second asked Contacts.app"] : [])
        )
    }
}
