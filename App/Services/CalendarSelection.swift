import Foundation
import OSLog
import os

private let log = Logger.service("calendar")

/// A calendar as the selection sees it: an identifier and a title.
protocol CalendarSelectable {
    var selectionIdentifier: String { get }
    var selectionTitle: String { get }
}

/// Which calendars iMCP exposes to clients.
///
/// By default, iMCP exposes every calendar, including calendars added later.
/// Turning off "Show new calendars automatically" in Settings
/// hides calendars that iMCP hasn't seen before until someone selects them.
/// Calendars are tracked by identifier,
/// so renaming a calendar or an account losing a calendar for a while
/// doesn't change the choices for the others.
struct CalendarSelection: Codable, Equatable {
    /// Whether a calendar that isn't in `selected` or `deselected` is shown.
    var showsNewCalendars = true
    private(set) var selected: Set<String> = []
    private(set) var deselected: Set<String> = []

    /// Existing selections retain their previous access until the person limits changes.
    enum WriteAccess: String, Codable, CaseIterable {
        case readOnly, createdByIMCP, all
    }

    var defaultWriteAccess: WriteAccess = .all
    var writeAccess: [String: WriteAccess] = [:]

    func access(for identifier: String) -> WriteAccess {
        guard isSelected(identifier) else { return .readOnly }
        return writeAccess[identifier] ?? defaultWriteAccess
    }

    /// The access that clients have in a calendar now.
    ///
    /// It is `readOnly` when the calendar's provider doesn't allow changes
    /// or when the service's "Allow tools that make changes" setting is off,
    /// because the write tools refuse every call then.
    /// Otherwise it is the calendar's setting.
    func effectiveAccess(
        for identifier: String,
        allowsContentModifications: Bool,
        writesEnabled: Bool
    ) -> WriteAccess {
        guard allowsContentModifications, writesEnabled else { return .readOnly }
        return access(for: identifier)
    }

    private enum CodingKeys: String, CodingKey {
        case showsNewCalendars
        case selected
        case deselected, defaultWriteAccess, writeAccess
    }

    init(
        showsNewCalendars: Bool = true,
        selected: Set<String> = [],
        deselected: Set<String> = []
    ) {
        self.showsNewCalendars = showsNewCalendars
        self.selected = selected
        self.deselected = deselected
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A stored value with none of the known keys is corrupt, not a first
        // run: `decodeIfPresent` alone would turn `{"calendars":42}` into the
        // default and share every calendar. Only a missing key gets the
        // first-run default.
        var sawKnownKey = false
        if let shows = try container.decodeIfPresent(Bool.self, forKey: .showsNewCalendars) {
            showsNewCalendars = shows
            sawKnownKey = true
        }
        if let selected = try container.decodeIfPresent(Set<String>.self, forKey: .selected) {
            self.selected = selected
            sawKnownKey = true
        }
        if let deselected = try container.decodeIfPresent(Set<String>.self, forKey: .deselected) {
            self.deselected = deselected
            sawKnownKey = true
        }
        if container.contains(.defaultWriteAccess) || container.contains(.writeAccess) {
            defaultWriteAccess = try container.decode(WriteAccess.self, forKey: .defaultWriteAccess)
            writeAccess = try container.decode([String: WriteAccess].self, forKey: .writeAccess)
        }
        guard sawKnownKey else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "no known keys")
            )
        }
    }

    func isSelected(_ identifier: String) -> Bool {
        if selected.contains(identifier) { return true }
        if deselected.contains(identifier) { return false }
        return showsNewCalendars
    }

    mutating func setSelected(_ isSelected: Bool, for identifier: String) {
        if isSelected {
            selected.insert(identifier)
            deselected.remove(identifier)
        } else {
            deselected.insert(identifier)
            selected.remove(identifier)
        }
    }

    /// Changes whether new calendars are shown,
    /// keeping every calendar in `identifiers` as it is now.
    mutating func setShowsNewCalendars(_ shows: Bool, existing identifiers: [String]) {
        for identifier in identifiers {
            setSelected(isSelected(identifier), for: identifier)
        }
        showsNewCalendars = shows
    }

    func filter<Calendar: CalendarSelectable>(_ calendars: [Calendar]) -> [Calendar] {
        calendars.filter { isSelected($0.selectionIdentifier) }
    }

    /// How many of the calendars are selected, which Settings shows beside an account's name.
    func selectedCount<Calendar: CalendarSelectable>(of calendars: [Calendar]) -> Int {
        filter(calendars).count
    }

    /// The calendars named in a request, matched case-insensitively.
    ///
    /// A name that matches a selected calendar resolves to it.
    /// A name that matches only calendars that aren't selected is an error,
    /// so a client learns why instead of getting no results.
    /// A name that matches no calendar at all resolves to nothing.
    func resolve<Calendar: CalendarSelectable>(
        names: [String],
        in calendars: [Calendar]
    ) throws -> [Calendar] {
        var resolved: [Calendar] = []
        for name in names {
            let matches = calendars.filter {
                $0.selectionTitle.lowercased() == name.lowercased()
            }
            let selectedMatches = matches.filter { isSelected($0.selectionIdentifier) }
            if selectedMatches.isEmpty, !matches.isEmpty {
                throw CalendarSelectionError.notShared(name)
            }
            resolved.append(contentsOf: selectedMatches)
        }
        return resolved
    }

    /// The calendar that a request names as the destination of a write,
    /// or `nil` when the request names none.
    ///
    /// An identifier is the preferred selector:
    /// when it is present, the title is ignored,
    /// and an identifier that matches no shared calendar is an error.
    /// The identifier of a calendar that isn't shared gets the same error
    /// as an identifier that no calendar has,
    /// so a client doesn't learn the title of a calendar or that it exists.
    /// A title must match exactly one shared calendar;
    /// iMCP never picks the first of several accounts with the same calendar title.
    /// The caller checks write access with `requireWrite`.
    func destination<C: CalendarSelectable>(
        identifier: String?,
        named name: String?,
        in calendars: [C]
    ) throws -> C? {
        if let identifier {
            guard let calendar = filter(calendars).first(where: { $0.selectionIdentifier == identifier }) else {
                throw CalendarSelectionError.unknownIdentifier(identifier)
            }
            return calendar
        }
        guard let name else { return nil }
        let matches = try resolve(names: [name], in: calendars)
        guard let calendar = matches.first else {
            throw CalendarSelectionError.unknown(name)
        }
        guard matches.count == 1 else {
            throw CalendarSelectionError.ambiguous(name)
        }
        return calendar
    }

    /// The default calendar, as the destination of a new event for a request that names no calendar.
    ///
    /// The error for a default calendar that isn't shared leaves out its title,
    /// because the request didn't give it.
    func defaultDestination<C: CalendarSelectable>(_ calendar: C?) throws -> C? {
        if let calendar, !isSelected(calendar.selectionIdentifier) {
            throw CalendarSelectionError.defaultNotShared
        }
        return calendar
    }

    func requireWrite<C: CalendarSelectable>(
        _ calendar: C?,
        editable: Bool,
        creating: Bool = false,
        owned: Bool = false
    ) throws {
        guard let calendar else { throw CalendarSelectionError.noCalendar }
        try require(calendar)
        let access = access(for: calendar.selectionIdentifier)
        guard editable, access != .readOnly else {
            throw CalendarSelectionError.restricted(calendar.selectionTitle)
        }
        if access == .createdByIMCP && !creating && !owned {
            throw CalendarSelectionError.ownershipRequired(calendar.selectionTitle)
        }
    }

    /// Throws unless the calendar is selected.
    func require<Calendar: CalendarSelectable>(_ calendar: Calendar) throws {
        guard isSelected(calendar.selectionIdentifier) else {
            throw CalendarSelectionError.notShared(calendar.selectionTitle)
        }
    }
}

enum CalendarSelectionError: ClientReadableError, Equatable, CustomStringConvertible {
    case noCalendar
    case unknown(String)
    case ambiguous(String)
    case unknownIdentifier(String)
    case restricted(String)
    case ownershipRequired(String)
    case notShared(String)
    case defaultNotShared

    var description: String { localizedDescription }

    var errorDescription: String? {
        switch self {
        case .noCalendar:
            return "No calendar is available for this change."
        case .unknown(let name):
            return "No shared calendar is named \"\(name)\"."
        case .ambiguous(let name):
            return
                "More than one shared calendar is named \"\(name)\". "
                + "Pass calendarIdentifier with an identifier from calendars_list to choose one."
        case .unknownIdentifier(let identifier):
            return
                "No shared calendar has the identifier \"\(identifier)\". "
                + "Get calendar identifiers from calendars_list."
        case .restricted(let title):
            return "This change isn't allowed in \"\(title)\". Check the calendar's write access in Settings."
        case .ownershipRequired(let title):
            return
                "Only events created by iMCP on this Mac can be changed in \"\(title)\" (writeAccess: createdByIMCP). "
                + "iMCP could not verify ownership of this event."
        case .notShared(let title):
            return
                "The calendar \"\(title)\" isn't shared with iMCP. "
                + "The person using iMCP can choose calendars in Settings, under Calendar."
        case .defaultNotShared:
            return
                "The default calendar isn't shared with iMCP. "
                + "Pass calendarIdentifier with an identifier from calendars_list to choose another."
        }
    }
}

/// Keeps the selection in `UserDefaults`.
struct CalendarSelectionStore {
    static let key = "calendarSelection"

    var defaults: UserDefaults = .standard

    var selection: CalendarSelection {
        get {
            // A missing key is a first run: share everything. A present value
            // that is not data, or that decodes to nothing, is corrupt: share
            // no calendars until it is set again.
            guard let object = defaults.object(forKey: Self.key) else {
                return CalendarSelection()
            }
            guard let data = object as? Data else {
                log.error(
                    "Calendar selection is not data; sharing no calendars until updated: \(String(describing: type(of: object)), privacy: .public)"
                )
                return CalendarSelection(showsNewCalendars: false)
            }
            do {
                return try JSONDecoder().decode(CalendarSelection.self, from: data)
            } catch {
                log.error(
                    "Failed to decode calendar selection; sharing no calendars until updated: \(error.localizedDescription, privacy: .public)"
                )
                return CalendarSelection(showsNewCalendars: false)
            }
        }
        nonmutating set {
            do {
                defaults.set(try JSONEncoder().encode(newValue), forKey: Self.key)
            } catch {
                log.error(
                    "Failed to encode calendar selection: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }
}

/// Only successful creates grant ownership. A move can transfer it but cannot create it.
/// Keep identifiers local to this Mac, scoped to a calendar. Never infer ownership from event text.
struct CreatedEvents {
    struct Key: Hashable, Codable {
        let calendar: String
        let item: String

        init?(calendar: String?, item: String?, recurring: Bool) {
            guard !recurring, let calendar, !calendar.isEmpty, let item, !item.isEmpty else { return nil }
            self.calendar = calendar
            self.item = item
        }
    }

    private static let lock = OSAllocatedUnfairLock()
    private static let key = "calendarEventsCreatedByIMCP"
    var defaults: UserDefaults = .standard

    private var keys: Set<Key> {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode(Set<Key>.self, from: data)) ?? []
    }

    func contains(_ key: Key?) -> Bool {
        guard let key else { return false }
        return Self.lock.withLock { keys.contains(key) }
    }

    func record(_ key: Key?, replacing old: Key? = nil) {
        Self.lock.withLock {
            var current = keys
            if let old, current.remove(old) == nil { return }
            if let key { current.insert(key) }
            if let data = try? JSONEncoder().encode(current) {
                defaults.set(data, forKey: Self.key)
            }
        }
    }
}
