import Contacts
import Foundation

/// Saves a card that Contacts refuses to save.
///
/// A card with a note fails `CNSaveRequest` with Cocoa error 134092 in an app without Apple's
/// `com.apple.developer.contacts.notes` entitlement, even when the note isn't read or changed,
/// and the AddressBook framework fails the same way. Contacts.app has the entitlement,
/// so it is asked to make the change.
enum NotedContactSave {
    static func isNeeded(for error: NSError) -> Bool {
        error.domain == NSCocoaErrorDomain && error.code == 134092
    }

    /// The properties to write, as the script's `saveCard` handler takes them.
    struct Request: Sendable {
        let subroutine: NSAppleScript.Subroutine
        /// The values that the saved card must have, by property.
        private let expected: [String: Set<String>]

        /// Takes from `contact` the properties named in `fields`.
        init(_ contact: CNContact, fields: Set<String>) {
            func labels<T>(_ values: [CNLabeledValue<T>]) -> NSAppleScript.Subroutine.Parameter {
                .strings(values.map { $0.label ?? CNLabelOther })
            }
            expected = Dictionary(uniqueKeysWithValues: fields.map { ($0, Self.values(of: $0, in: contact)) })
            let addresses = contact.postalAddresses
            let birthday = fields.contains("birthday") ? contact.birthday : nil
            subroutine = NSAppleScript.Subroutine(
                "saveCard",
                [
                    .string(contact.identifier),
                    .boolean(fields.contains("givenName")), .string(contact.givenName),
                    .boolean(fields.contains("familyName")), .string(contact.familyName),
                    .boolean(fields.contains("organizationName")), .string(contact.organizationName),
                    .boolean(fields.contains("jobTitle")), .string(contact.jobTitle),
                    .boolean(fields.contains("phoneNumbers")), labels(contact.phoneNumbers),
                    .strings(contact.phoneNumbers.map { $0.value.stringValue }),
                    .boolean(fields.contains("emailAddresses")), labels(contact.emailAddresses),
                    .strings(contact.emailAddresses.map { $0.value as String }),
                    .boolean(fields.contains("postalAddresses")), labels(addresses),
                    .strings(addresses.map { $0.value.street }), .strings(addresses.map { $0.value.city }),
                    .strings(addresses.map { $0.value.state }),
                    .strings(addresses.map { $0.value.postalCode }),
                    .strings(addresses.map { $0.value.country }),
                    .boolean(birthday != nil),
                    .string(String(birthday?.day ?? 1)), .string(String(birthday?.month ?? 1)),
                    // Contacts keeps a birthday without a year as 1604.
                    .string(String(birthday?.year ?? 1604)),
                ]
            )
        }

        /// Reads the card after Contacts.app saved it, and checks that it has the requested values.
        ///
        /// A list may hold other entries too: the contact store adds those of linked cards.
        /// The script checks that the card itself has no others.
        ///
        /// - Returns: The card that was read.
        /// - Throws: An error that says the outcome is unknown
        ///   when the card can't be read or lacks a requested value.
        func savedCard(read: () throws -> CNContact) throws -> ContactCard? {
            let contact: CNContact
            do {
                contact = try read()
            } catch {
                throw NotedContactSave.unknownOutcome(
                    "the card couldn't be read after the save: \(error.localizedDescription)"
                )
            }
            let missing = expected.filter { !$0.value.isSubset(of: Self.values(of: $0.key, in: contact)) }
            guard missing.isEmpty else {
                throw NotedContactSave.unknownOutcome(
                    "the card doesn't have the requested values after the save for "
                        + missing.keys.sorted().joined(separator: ", ")
                )
            }
            return ContactCard(contact)
        }

        /// The values of a property, without the differences in form that Contacts may make:
        /// spaces around text, line endings, the punctuation of a phone number,
        /// a label's constant or its name, and 1604 for a birthday without a year.
        private static func values(of field: String, in contact: CNContact) -> Set<String> {
            func text(_ value: String) -> String {
                value.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            }
            func entries<T>(_ values: [CNLabeledValue<T>], _ value: (T) -> String) -> Set<String> {
                Set(
                    values.map {
                        let label = CNLabeledValue<T>.localizedString(forLabel: $0.label ?? CNLabelOther)
                        return "\(label.lowercased()): \(value($0.value))"
                    }
                )
            }
            switch field {
            case "givenName": return [text(contact.givenName)]
            case "familyName": return [text(contact.familyName)]
            case "organizationName": return [text(contact.organizationName)]
            case "jobTitle": return [text(contact.jobTitle)]
            case "phoneNumbers":
                return entries(contact.phoneNumbers) { number in
                    number.stringValue.filter { $0.isLetter || $0.isNumber || "+*#,;".contains($0) }
                }
            case "emailAddresses":
                return entries(contact.emailAddresses) { text($0 as String) }
            case "postalAddresses":
                return entries(contact.postalAddresses) {
                    [$0.street, $0.city, $0.state, $0.postalCode, $0.country].map(text).joined(separator: " | ")
                }
            case "birthday":
                guard let birthday = contact.birthday else { return [] }
                return ["\(birthday.year ?? 1604)-\(birthday.month ?? 0)-\(birthday.day ?? 0)"]
            default: return []
            }
        }
    }

    /// Asks Contacts.app to save the card.
    ///
    /// - Parameters:
    ///   - source: The script, which tests replace with one that sends no Apple events.
    ///   - beforeSending: A check that runs right before the script, which throws to stop it.
    static func save(
        _ request: Request,
        source: String = scriptSource,
        beforeSending: @escaping @Sendable () throws -> Void
    ) async throws {
        do {
            _ = try await NSAppleScript.execute(source, calling: request.subroutine, beforeSending: beforeSending)
        } catch let error as NSAppleScript.ExecutionError {
            throw Self.error(for: error)
        }
    }

    /// The error numbers that `saveCard` raises to say what it left on the card.
    enum ScriptError {
        /// The card is as it was: nothing was changed, or the new entries were taken back,
        /// and a read of the card confirmed it.
        static let unchanged = 30001
        /// The card changed during the update: an entry that it had at the start was gone, for example.
        /// The new entries were taken back, and a read of the card confirmed that none is left.
        static let conflict = 30002
        /// Contacts may have made some or all of the change.
        static let unknown = 30003
        /// Contacts had unsaved changes before the update, which a save would include, so nothing was changed.
        static let unsavedChanges = 30004
    }

    private static func unknownOutcome(_ message: String) -> NSError {
        error(for: .init(number: ScriptError.unknown, message: message))
    }

    /// The error for a script that failed.
    ///
    /// An Apple event without a reply may still have made its change,
    /// so the card is said to be unchanged only when the script confirmed it,
    /// or when Contacts refused the first Apple event.
    /// Any other failure means that the card may have changed.
    static func error(for error: NSAppleScript.ExecutionError) -> NSError {
        let prefix = "This card has a note, so Contacts has to save it"
        let (code, description): (Int, String) =
            switch error.number {
            case -1743:
                (
                    3,
                    "\(prefix), and iMCP isn't allowed to control Contacts: \(error.message). Nothing was changed. "
                        + "Check that iMCP may control Contacts in System Settings > Privacy & Security > Automation."
                )
            case ScriptError.unchanged:
                (3, "\(prefix), and that failed: \(error.message). Nothing was changed.")
            case ScriptError.unsavedChanges:
                (
                    6,
                    "\(prefix), but \(error.message), and saving the card would save them too. Nothing was changed. "
                        + "Finish or cancel the edits in Contacts before you retry the update."
                )
            case ScriptError.conflict:
                (
                    4,
                    "\(prefix), and the card changed in Contacts during the update: \(error.message). "
                        + "Read the card again before you retry the update."
                )
            default:
                (
                    5,
                    "\(prefix), and iMCP can't tell how much of the change Contacts made: \(error.message). "
                        + "The card may have changed. Read the card again before you retry the update."
                )
            }
        return NSError(domain: "ContactsService", code: code, userInfo: [NSLocalizedDescriptionKey: description])
    }

    /// The script that saves a card: the card store, then the steps that use it.
    static let scriptSource = cardStoreSource + "\n" + saveCardSource

    /// The steps of `saveCard`, which ask a `CardStore` script object to read and change the card.
    /// Tests run them with a `CardStore` that sends no Apple events.
    ///
    /// Contacts can save only all of its pending changes,
    /// so `saveCard` changes nothing when there are some before it starts.
    /// `saveCard` adds the new entries before it removes any earlier one.
    /// It removes only the entries that were there when it started, by their IDs,
    /// and only from the lists that the update replaces.
    /// Before it sets a property or removes an entry, each list must hold its earlier entries and the new ones,
    /// and before each removal, the new ones must still be there.
    /// When an entry can't be added, or the card changed during the update, it takes back the entries it added,
    /// then reads the card.
    /// The card is ``ScriptError/unchanged`` only when it holds the entries it had at the start, and no others.
    /// After the save, it reads the lists again and checks that they hold the new entries and no others.
    ///
    /// Each error says what the script left on the card, as ``ScriptError`` describes.
    /// An Apple event without a reply may still have made its change,
    /// so every error after the first change is ``ScriptError/unknown`` unless a read confirms the card.
    static let saveCardSource = """
        on saveCard(personID, setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setPhones, phoneLabels, phoneValues, setEmails, emailLabels, emailValues, setAddresses, addressLabels, streets, cities, states, zips, countries, setBirthday, birthDay, birthMonth, birthYear)
            -- Nothing is changed before the first entry is added.
            try
                set theDate to missing value
                if setBirthday then
                    set theDate to current date
                    set day of theDate to 1
                    set year of theDate to (birthYear as integer)
                    set month of theDate to (birthMonth as integer)
                    set day of theDate to (birthDay as integer)
                    set time of theDate to 43200
                end if
                set kinds to {}
                if setPhones then set end of kinds to "phone"
                if setEmails then set end of kinds to "email"
                if setAddresses then set end of kinds to "address"
                CardStore's findCard(personID)
                set oldIDs to my idsOfKinds(kinds)
                -- Contacts saves every pending change at once, so check for others right before the first one here.
                if CardStore's hasUnsavedChanges() then error "Contacts has other unsaved changes" number 30004
            on error theMessage number theNumber
                if theNumber is -1743 or theNumber is 30004 then error theMessage number theNumber
                error theMessage number 30001
            end try
            -- The IDs of the entries that this update added, as one list for each kind.
            set newIDs to {}
            repeat count of kinds times
                set end of newIDs to {}
            end repeat
            try
                set k to 0
                if setPhones then
                    set k to k + 1
                    repeat with i from 1 to count of phoneValues
                        set end of item k of newIDs to my addedID(CardStore's addPhone(item i of phoneLabels, item i of phoneValues), item k of oldIDs, item k of newIDs)
                    end repeat
                end if
                if setEmails then
                    set k to k + 1
                    repeat with i from 1 to count of emailValues
                        set end of item k of newIDs to my addedID(CardStore's addEmail(item i of emailLabels, item i of emailValues), item k of oldIDs, item k of newIDs)
                    end repeat
                end if
                if setAddresses then
                    set k to k + 1
                    repeat with i from 1 to count of streets
                        set end of item k of newIDs to my addedID(CardStore's addAddress(item i of addressLabels, item i of streets, item i of cities, item i of states, item i of zips, item i of countries), item k of oldIDs, item k of newIDs)
                    end repeat
                end if
                -- Each list must hold the entries it had and the new ones, and no others,
                -- or the card changed during the update.
                set currentIDs to my idsOfKinds(kinds)
                repeat with k from 1 to count of kinds
                    if not my containsAll(item k of currentIDs, item k of oldIDs) then error "an entry to replace was removed from the card during the update" number 30002
                    if not my containsAll(item k of currentIDs, item k of newIDs) then error "a new entry was removed from the card during the update" number 30002
                    if not my containsAll((item k of oldIDs) & (item k of newIDs), item k of currentIDs) then error "another entry was added to the card during the update" number 30002
                end repeat
            on error theMessage number theNumber
                my takeBack(kinds, oldIDs, newIDs, theMessage, theNumber)
            end try
            try
                CardStore's setFields(setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setBirthday, theDate)
                repeat with k from 1 to count of kinds
                    repeat with theID in item k of oldIDs
                        -- Never remove an earlier entry unless the ones that replace it are there.
                        if not my containsAll(CardStore's entryIDs(item k of kinds), item k of newIDs) then error "a new entry is gone from the card, so iMCP stopped removing the earlier ones"
                        CardStore's deleteEntry(item k of kinds, contents of theID)
                    end repeat
                end repeat
            on error theMessage
                -- Keep the new entries, which the card would otherwise lose with the earlier ones.
                try
                    CardStore's saveChanges()
                end try
                error "the new entries were added, but the rest of the change may not have been made: " & theMessage number 30003
            end try
            try
                CardStore's saveChanges()
            on error theMessage
                error "Contacts didn't confirm that it saved the change: " & theMessage number 30003
            end try
            try
                set currentIDs to my idsOfKinds(kinds)
            on error theMessage
                error "the card couldn't be read after the change: " & theMessage number 30003
            end try
            repeat with k from 1 to count of kinds
                if not (my containsAll(item k of currentIDs, item k of newIDs) and my containsAll(item k of newIDs, item k of currentIDs)) then error "the card doesn't hold the new entries, and only those, after the change" number 30003
            end repeat
        end saveCard

        -- The ID of an entry that was just added.
        -- Without a usable ID, the entry can't be told from the others, so it can't be checked or taken back.
        on addedID(theEntry, oldIDs, newIDs)
            try
                set theID to CardStore's idOfEntry(theEntry)
            on error theMessage
                error "Contacts added an entry but didn't give its ID: " & theMessage number 30003
            end try
            if theID is missing value or theID is "" or oldIDs contains theID or newIDs contains theID then
                error "Contacts added an entry but didn't give it an ID of its own" number 30003
            end if
            return theID
        end addedID

        -- Removes the entries that saveCard added, then raises an error that says what is on the card.
        on takeBack(kinds, oldIDs, newIDs, theMessage, theNumber)
            set removedCount to 0
            set isRead to false
            set hasOldEntries to true
            set hasNewEntries to false
            set hasOtherEntries to false
            try
                repeat with k from (count of kinds) to 1 by -1
                    set currentIDs to CardStore's entryIDs(item k of kinds)
                    repeat with i from (count of item k of newIDs) to 1 by -1
                        set theID to item i of item k of newIDs
                        if currentIDs contains theID then
                            CardStore's deleteEntry(item k of kinds, theID)
                            set removedCount to removedCount + 1
                        end if
                    end repeat
                end repeat
                set currentIDs to my idsOfKinds(kinds)
                repeat with k from 1 to count of kinds
                    if not my containsAll(item k of currentIDs, item k of oldIDs) then set hasOldEntries to false
                    repeat with theID in item k of currentIDs
                        if (item k of newIDs) contains (contents of theID) then
                            set hasNewEntries to true
                        else if (item k of oldIDs) does not contain (contents of theID) then
                            set hasOtherEntries to true
                        end if
                    end repeat
                end repeat
                set isRead to true
            end try
            -- After a conflict, every new entry has a known ID, so any other entry came from elsewhere.
            -- After a failed addition, it may be the entry that Contacts added without saying so.
            if theNumber is 30003 or not isRead or hasNewEntries or (hasOtherEntries and theNumber is not 30002) then
                error "a new entry may still be on the card: " & theMessage number 30003
            end if
            if theNumber is not 30002 then
                if hasOldEntries then
                    -- The entries that were added and taken back count as unsaved changes,
                    -- which would stop the next update.
                    try
                        CardStore's saveChanges()
                    end try
                    error "a new entry couldn't be added: " & theMessage number 30001
                end if
                set theMessage to "a new entry couldn't be added (" & theMessage & "), and an entry that the card had before is gone"
            end if
            error theMessage & ". iMCP removed the new entries that were still on the card (" & removedCount & ") and changed nothing else" number 30002
        end takeBack

        -- The IDs of the card's entries, as one list for each kind.
        on idsOfKinds(kinds)
            set theIDs to {}
            repeat with theKind in kinds
                set end of theIDs to CardStore's entryIDs(contents of theKind)
            end repeat
            return theIDs
        end idsOfKinds

        on containsAll(theIDs, expectedIDs)
            repeat with theID in expectedIDs
                if theIDs does not contain (contents of theID) then return false
            end repeat
            return true
        end containsAll
        """

    /// The `CardStore` that reads and changes the card in Contacts.app.
    static let cardStoreSource = """
        script CardStore
            property thePerson : missing value

            on findCard(personID)
                tell application id "com.apple.AddressBook" to set thePerson to person id personID
            end findCard

            on entryIDs(theKind)
                tell application id "com.apple.AddressBook"
                    if theKind is "phone" then return id of phones of thePerson
                    if theKind is "email" then return id of emails of thePerson
                    return id of addresses of thePerson
                end tell
            end entryIDs

            on addPhone(theLabel, theValue)
                tell application id "com.apple.AddressBook"
                    return (make new phone at end of phones of thePerson with properties {label:theLabel, value:theValue})
                end tell
            end addPhone

            on addEmail(theLabel, theValue)
                tell application id "com.apple.AddressBook"
                    return (make new email at end of emails of thePerson with properties {label:theLabel, value:theValue})
                end tell
            end addEmail

            on addAddress(theLabel, theStreet, theCity, theState, theZip, theCountry)
                tell application id "com.apple.AddressBook"
                    return (make new address at end of addresses of thePerson with properties {label:theLabel, street:theStreet, city:theCity, state:theState, zip:theZip, country:theCountry})
                end tell
            end addAddress

            -- Apart from the handlers that add an entry, so that a failure here says that the entry was added.
            on idOfEntry(theEntry)
                tell application id "com.apple.AddressBook" to return id of theEntry
            end idOfEntry

            -- Fails when the card has no entry with the ID.
            on deleteEntry(theKind, theID)
                tell application id "com.apple.AddressBook"
                    if theKind is "phone" then
                        delete (first phone of thePerson whose id is theID)
                    else if theKind is "email" then
                        delete (first email of thePerson whose id is theID)
                    else
                        delete (first address of thePerson whose id is theID)
                    end if
                end tell
            end deleteEntry

            on setFields(setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setBirthday, theDate)
                tell application id "com.apple.AddressBook"
                    if setFirst then set first name of thePerson to firstValue
                    if setLast then set last name of thePerson to lastValue
                    if setOrg then set organization of thePerson to orgValue
                    if setJob then set job title of thePerson to jobValue
                    if setBirthday then set birth date of thePerson to theDate
                end tell
            end setFields

            on hasUnsavedChanges()
                tell application id "com.apple.AddressBook" to return (get unsaved)
            end hasUnsavedChanges

            on saveChanges()
                tell application id "com.apple.AddressBook" to save
            end saveChanges
        end script
        """
}
