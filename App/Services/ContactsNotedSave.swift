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

    static let scriptSource = """
        on saveCard(personID, setFirst, firstValue, setLast, lastValue, setOrg, orgValue, setJob, jobValue, setPhones, phoneLabels, phoneValues, setEmails, emailLabels, emailValues, setAddresses, addressLabels, streets, cities, states, zips, countries, setBirthday, birthDay, birthMonth, birthYear)
            tell application id "com.apple.AddressBook"
                set thePerson to person id personID
                if setFirst then set first name of thePerson to firstValue
                if setLast then set last name of thePerson to lastValue
                if setOrg then set organization of thePerson to orgValue
                if setJob then set job title of thePerson to jobValue
                if setPhones then
                    repeat while (count of phones of thePerson) > 0
                        delete phone 1 of thePerson
                    end repeat
                    repeat with i from 1 to count of phoneValues
                        make new phone at end of phones of thePerson with properties {label:item i of phoneLabels, value:item i of phoneValues}
                    end repeat
                end if
                if setEmails then
                    repeat while (count of emails of thePerson) > 0
                        delete email 1 of thePerson
                    end repeat
                    repeat with i from 1 to count of emailValues
                        make new email at end of emails of thePerson with properties {label:item i of emailLabels, value:item i of emailValues}
                    end repeat
                end if
                if setAddresses then
                    repeat while (count of addresses of thePerson) > 0
                        delete address 1 of thePerson
                    end repeat
                    repeat with i from 1 to count of streets
                        make new address at end of addresses of thePerson with properties {label:item i of addressLabels, street:item i of streets, city:item i of cities, state:item i of states, zip:item i of zips, country:item i of countries}
                    end repeat
                end if
                if setBirthday then
                    set theDate to current date
                    set day of theDate to 1
                    set year of theDate to (birthYear as integer)
                    set month of theDate to (birthMonth as integer)
                    set day of theDate to (birthDay as integer)
                    set time of theDate to 43200
                    set birth date of thePerson to theDate
                end if
                save
            end tell
        end saveCard
        """
}
