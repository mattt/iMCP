import Contacts
import Ontology

/// Helper for working with contact label constants
enum CNContactLabel {
    static func from(string: String) -> String {
        switch string.lowercased() {
        case "mobile": return CNLabelPhoneNumberMobile
        case "work": return CNLabelWork
        case "home": return CNLabelHome
        default: return string
        }
    }

    static var allPhoneLabels: [String] {
        return [CNLabelPhoneNumberMobile, CNLabelWork, CNLabelHome]
    }

    static var allEmailLabels: [String] {
        return [CNLabelWork, CNLabelHome]
    }

    static var allAddressLabels: [String] {
        return [CNLabelWork, CNLabelHome]
    }
}

extension CNMutableContact {
    /// Populate a contact from provided arguments dictionary
    ///
    /// The phone numbers, email addresses, and postal addresses each replace the contact's whole list.
    /// - Throws: An error that names the first value of the wrong type, before the contact changes.
    func populate(from arguments: [String: Value]) throws {
        try Self.validate(arguments)

        // Set given name
        if case let .string(givenName) = arguments["givenName"] {
            self.givenName = givenName
        }

        // Set family name
        if case let .string(familyName) = arguments["familyName"] {
            self.familyName = familyName
        }

        // Set organization name
        if case let .string(organizationName) = arguments["organizationName"] {
            self.organizationName = organizationName
        }

        // Set job title
        if case let .string(jobTitle) = arguments["jobTitle"] {
            self.jobTitle = jobTitle
        }

        // Set phone numbers
        if case let .object(phoneNumbers) = arguments["phoneNumbers"] {
            self.phoneNumbers = phoneNumbers.compactMap { entry in
                guard case let .string(value) = entry.value, !value.isEmpty else { return nil }
                return CNLabeledValue(
                    label: CNContactLabel.from(string: entry.key),
                    value: CNPhoneNumber(stringValue: value)
                )
            }
        }

        // Set email addresses
        if case let .object(emailAddresses) = arguments["emailAddresses"] {
            self.emailAddresses = emailAddresses.compactMap { entry in
                guard case let .string(value) = entry.value, !value.isEmpty else { return nil }
                return CNLabeledValue(
                    label: CNContactLabel.from(string: entry.key),
                    value: value as NSString
                )
            }
        }

        // Set postal addresses
        if case let .object(postalAddresses) = arguments["postalAddresses"] {
            self.postalAddresses = try postalAddresses.map { label, value in
                CNLabeledValue(
                    label: CNContactLabel.from(string: label),
                    value: try Self.postalAddress(from: value, label: label)
                )
            }
        }

        // Set birthday
        if case let .object(birthdayData) = arguments["birthday"],
            case let .int(day) = birthdayData["day"],
            case let .int(month) = birthdayData["month"]
        {
            var dateComponents = DateComponents()
            dateComponents.day = day
            dateComponents.month = month

            if case let .int(year) = birthdayData["year"] {
                dateComponents.year = year
            }

            self.birthday = dateComponents
        }
    }

    /// Throws unless each argument has the type that ``populate(from:)`` reads.
    ///
    /// Without this check, a value of the wrong type would be left out of the list that replaces the contact's own,
    /// and the value that the contact had would be lost.
    /// An argument that is null counts as absent, as it does for the other tools.
    private static func validate(_ arguments: [String: Value]) throws {
        for name in ["givenName", "familyName", "organizationName", "jobTitle"] {
            switch arguments[name] {
            case nil, .null, .string: break
            default: throw ArgumentError.invalid("\(name) must be a string")
            }
        }

        for (name, example) in [
            ("phoneNumbers", #"{"mobile": "408-555-0100"}"#),
            ("emailAddresses", #"{"work": "name@example.com"}"#),
        ] {
            let form = "an object with a string for each label, such as \(example)"
            for (label, value) in try object(name, in: arguments, form: form) ?? [:] {
                guard case .string = value else {
                    throw ArgumentError.invalid("\(name).\(label) must be a string; \(name) is \(form)")
                }
            }
        }

        let form = #"an object with an address for each label, such as {"home": {"street": "1 Main St"}}"#
        for (label, value) in try object("postalAddresses", in: arguments, form: form) ?? [:] {
            _ = try postalAddress(from: value, label: label)
        }

        let birthdayForm =
            #"an object with integers for day, month, and an optional year, such as {"day": 15, "month": 4}"#
        if let birthday = try object("birthday", in: arguments, form: birthdayForm) {
            for key in ["day", "month", "year"] {
                switch birthday[key] {
                case .int: break
                case nil where key == "year", .null where key == "year": break
                default: throw ArgumentError.invalid("birthday.\(key) must be an integer; birthday is \(birthdayForm)")
                }
            }
        }
    }

    /// The fields of an address argument, and the name of each in the contact cards that the tools return.
    private static let addressFields:
        [(name: String, cardName: String, property: ReferenceWritableKeyPath<CNMutablePostalAddress, String>)] = [
            ("street", "streetAddress", \.street),
            ("city", "addressLocality", \.city),
            ("state", "addressRegion", \.state),
            ("postalCode", "postalCode", \.postalCode),
            ("country", "addressCountry", \.country),
        ]

    /// Reads one address, which can have the field names of a contact card,
    /// so that a client can send back an address that it got.
    /// - Throws: An error if the address has a field that would be lost, or has none at all.
    private static func postalAddress(from value: Value, label: String) throws -> CNMutablePostalAddress {
        let path = "postalAddresses.\(label)"
        let accepted =
            "the fields street, city, state, postalCode, and country, or streetAddress, addressLocality, addressRegion, postalCode, and addressCountry as in a contact card"
        guard case .object(let fields) = value else {
            throw ArgumentError.invalid("\(path) must be an object with \(accepted)")
        }

        let address = CNMutablePostalAddress()
        var names: [String: String] = [:]
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            guard let field = addressFields.first(where: { $0.name == key || $0.cardName == key }) else {
                throw ArgumentError.invalid("\(path) has an unknown field \"\(key)\"; an address has \(accepted)")
            }
            // Null counts as absent.
            if case .null = value { continue }
            guard case .string(let text) = value else {
                throw ArgumentError.invalid("\(path).\(key) must be a string")
            }
            if let other = names.updateValue(key, forKey: field.name), address[keyPath: field.property] != text {
                throw ArgumentError.invalid(
                    "\(path) has different values for \(other) and \(key), which are the same field"
                )
            }
            address[keyPath: field.property] = text
        }
        guard !names.isEmpty else {
            throw ArgumentError.invalid("\(path) must have at least one of \(accepted)")
        }
        return address
    }

    private static func object(
        _ name: String,
        in arguments: [String: Value],
        form: String
    ) throws -> [String: Value]? {
        switch arguments[name] {
        case nil, .null: return nil
        case .object(let object): return object
        default: throw ArgumentError.invalid("\(name) must be \(form)")
        }
    }
}
