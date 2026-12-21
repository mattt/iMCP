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

    static func save(_ request: Request) async throws {
        do {
            _ = try await NSAppleScript.execute(scriptSource, calling: request.subroutine)
        } catch let error as NSAppleScript.ExecutionError {
            throw NSError(
                domain: "ContactsService",
                code: 3,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "This card has a note, so Contacts has to save it, and that failed: \(error.message). "
                        + "Check that iMCP may control Contacts in System Settings > Privacy & Security > Automation."
                ]
            )
        }
    }

    /// `saveCard` adds the new entries before it removes any earlier one.
    /// When an entry can't be added, it takes back the ones it added, so the card keeps what it had.
    /// It removes only the entries that were there when it started, by their IDs,
    /// and only from the lists that the update replaces.
    /// When one of those entries is gone before the removal, the card changed during the update,
    /// so it takes back the new entries and stops.
    static let scriptSource = """
        on saveCard(personID, setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setPhones, phoneLabels, phoneValues, setEmails, emailLabels, emailValues, setAddresses, addressLabels, streets, cities, states, zips, countries, setBirthday, birthDay, birthMonth, birthYear)
            if setBirthday then
                set theDate to current date
                set day of theDate to 1
                set year of theDate to (birthYear as integer)
                set month of theDate to (birthMonth as integer)
                set day of theDate to (birthDay as integer)
                set time of theDate to 43200
            end if
            tell application id "com.apple.AddressBook"
                set thePerson to person id personID
                set {oldPhones, oldEmails, oldAddresses, addedEntries} to {{}, {}, {}, {}}
                if setPhones then set oldPhones to id of phones of thePerson
                if setEmails then set oldEmails to id of emails of thePerson
                if setAddresses then set oldAddresses to id of addresses of thePerson
                try
                    if setPhones then
                        repeat with i from 1 to count of phoneValues
                            set end of addedEntries to (make new phone at end of phones of thePerson with properties {label:item i of phoneLabels, value:item i of phoneValues})
                        end repeat
                    end if
                    if setEmails then
                        repeat with i from 1 to count of emailValues
                            set end of addedEntries to (make new email at end of emails of thePerson with properties {label:item i of emailLabels, value:item i of emailValues})
                        end repeat
                    end if
                    if setAddresses then
                        repeat with i from 1 to count of streets
                            set end of addedEntries to (make new address at end of addresses of thePerson with properties {label:item i of addressLabels, street:item i of streets, city:item i of cities, state:item i of states, zip:item i of zips, country:item i of countries})
                        end repeat
                    end if
                    -- An entry to replace that is gone means that the card changed during the update.
                    if setPhones then
                        set currentIDs to id of phones of thePerson
                        repeat with theID in oldPhones
                            if currentIDs does not contain (contents of theID) then error "a phone to replace was removed from the card during the update" number 30002
                        end repeat
                    end if
                    if setEmails then
                        set currentIDs to id of emails of thePerson
                        repeat with theID in oldEmails
                            if currentIDs does not contain (contents of theID) then error "an email address to replace was removed from the card during the update" number 30002
                        end repeat
                    end if
                    if setAddresses then
                        set currentIDs to id of addresses of thePerson
                        repeat with theID in oldAddresses
                            if currentIDs does not contain (contents of theID) then error "an address to replace was removed from the card during the update" number 30002
                        end repeat
                    end if
                on error addMessage number addNumber
                    repeat with i from (count of addedEntries) to 1 by -1
                        delete (item i of addedEntries)
                    end repeat
                    if addNumber is 30002 then error "nothing was changed, because " & addMessage number addNumber
                    error "nothing was changed, because a new entry couldn't be added: " & addMessage number addNumber
                end try
                try
                    if setFirst then set first name of thePerson to firstValue
                    if setLast then set last name of thePerson to lastValue
                    if setOrg then set organization of thePerson to orgValue
                    if setJob then set job title of thePerson to jobValue
                    if setBirthday then set birth date of thePerson to theDate
                    repeat with theID in oldPhones
                        delete (first phone of thePerson whose id is (contents of theID))
                    end repeat
                    repeat with theID in oldEmails
                        delete (first email of thePerson whose id is (contents of theID))
                    end repeat
                    repeat with theID in oldAddresses
                        delete (first address of thePerson whose id is (contents of theID))
                    end repeat
                on error changeMessage number changeNumber
                    save
                    error "the new entries were added, but the rest of the change wasn't finished, so read the card before trying again: " & changeMessage number changeNumber
                end try
                save
            end tell
        end saveCard
        """
}
