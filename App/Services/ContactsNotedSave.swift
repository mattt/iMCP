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

        /// Takes from `contact` the properties named in `fields`.
        init(_ contact: CNContact, fields: Set<String>) {
            func labels<T>(_ values: [CNLabeledValue<T>]) -> NSAppleScript.Subroutine.Parameter {
                .strings(values.map { $0.label ?? CNLabelOther })
            }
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
        /// An entry to replace was gone, so the card changed during the update.
        /// The new entries were taken back, and a read of the card confirmed it.
        static let conflict = 30002
        /// Contacts may have made some or all of the change.
        static let unknown = 30003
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
            case ScriptError.conflict:
                (
                    4,
                    "\(prefix), and the card changed in Contacts during the update: \(error.message). "
                        + "Nothing was changed. Read the card again before you retry the update."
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
    /// `saveCard` adds the new entries before it removes any earlier one.
    /// It removes only the entries that were there when it started, by their IDs,
    /// and only from the lists that the update replaces.
    /// When an entry can't be added, or one to remove is gone because the card changed during the update,
    /// it takes back the entries it added and reads the card to confirm that it holds no other new entry.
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
            on error theMessage number theNumber
                if theNumber is -1743 then error theMessage number theNumber
                error theMessage number 30001
            end try
            set addedEntries to {}
            try
                if setPhones then
                    repeat with i from 1 to count of phoneValues
                        set end of addedEntries to {"phone", CardStore's addPhone(item i of phoneLabels, item i of phoneValues)}
                    end repeat
                end if
                if setEmails then
                    repeat with i from 1 to count of emailValues
                        set end of addedEntries to {"email", CardStore's addEmail(item i of emailLabels, item i of emailValues)}
                    end repeat
                end if
                if setAddresses then
                    repeat with i from 1 to count of streets
                        set end of addedEntries to {"address", CardStore's addAddress(item i of addressLabels, item i of streets, item i of cities, item i of states, item i of zips, item i of countries)}
                    end repeat
                end if
                -- An entry to replace that is gone means that the card changed during the update.
                set currentIDs to my idsOfKinds(kinds)
                repeat with k from 1 to count of kinds
                    repeat with theID in item k of oldIDs
                        if (item k of currentIDs) does not contain (contents of theID) then error "an entry to replace was removed from the card during the update" number 30002
                    end repeat
                end repeat
            on error theMessage number theNumber
                my takeBack(addedEntries, kinds, oldIDs, theMessage, theNumber)
            end try
            try
                CardStore's setFields(setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setBirthday, theDate)
                repeat with k from 1 to count of kinds
                    repeat with theID in item k of oldIDs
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
        end saveCard

        -- Removes the entries that saveCard added, then raises an error that says whether the card is as it was.
        on takeBack(addedEntries, kinds, oldIDs, theMessage, theNumber)
            set isRestored to false
            try
                repeat with i from (count of addedEntries) to 1 by -1
                    set {theKind, theID} to item i of addedEntries
                    CardStore's deleteEntry(theKind, theID)
                end repeat
                set isRestored to my hasOnly(my idsOfKinds(kinds), oldIDs)
            end try
            if not isRestored then error "a new entry may still be on the card: " & theMessage number 30003
            if theNumber is 30002 then error theMessage number 30002
            error "a new entry couldn't be added: " & theMessage number 30001
        end takeBack

        -- The IDs of the card's entries, as one list for each kind.
        on idsOfKinds(kinds)
            set theIDs to {}
            repeat with theKind in kinds
                set end of theIDs to CardStore's entryIDs(contents of theKind)
            end repeat
            return theIDs
        end idsOfKinds

        -- Whether every entry in currentIDs was in oldIDs.
        on hasOnly(currentIDs, oldIDs)
            repeat with k from 1 to count of currentIDs
                repeat with theID in item k of currentIDs
                    if (item k of oldIDs) does not contain (contents of theID) then return false
                end repeat
            end repeat
            return true
        end hasOnly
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
                    return id of (make new phone at end of phones of thePerson with properties {label:theLabel, value:theValue})
                end tell
            end addPhone

            on addEmail(theLabel, theValue)
                tell application id "com.apple.AddressBook"
                    return id of (make new email at end of emails of thePerson with properties {label:theLabel, value:theValue})
                end tell
            end addEmail

            on addAddress(theLabel, theStreet, theCity, theState, theZip, theCountry)
                tell application id "com.apple.AddressBook"
                    return id of (make new address at end of addresses of thePerson with properties {label:theLabel, street:theStreet, city:theCity, state:theState, zip:theZip, country:theCountry})
                end tell
            end addAddress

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

            on saveChanges()
                tell application id "com.apple.AddressBook" to save
            end saveChanges
        end script
        """
}
