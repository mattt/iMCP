import CryptoKit
import Foundation
import MCP

/// Views that show the results of iMCP's tools, for clients that support MCP Apps.
///
/// Each widget is an HTML file in the app's resources. Its address carries a digest of the file,
/// because clients keep a widget by its address; an older address still gets the current file.
enum AppWidget: String, CaseIterable, Sendable {
    /// Results drawn like the Apple apps: a note, calendar events, reminders, contacts, weather, and so on.
    /// The result's `_meta[viewKey]` names the kind; the view reads the same JSON text that the model gets.
    case view = "imcp-view"

    static let mimeType = "text/html;profile=mcp-app"
    /// The `_meta` key that names the kind of result, such as `note` or `events`.
    static let viewKey = "imcp/view"
    /// The `_meta` key of data that only the view reads, such as calendar colors.
    static let viewDataKey = "imcp/viewData"
    private static let scheme = "ui://imcp/"

    var html: String? {
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: "html") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    var uri: String {
        let digest = html.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() } ?? ""
        return Self.scheme + rawValue + "-" + digest.prefix(12) + ".html"
    }

    /// The widget at `uri`, at this address or an earlier one.
    init?(uri: String) {
        guard uri.hasPrefix(Self.scheme), uri.hasSuffix(".html") else { return nil }
        let name = uri.dropFirst(Self.scheme.count).dropLast(".html".count)
        guard let widget = Self.allCases.first(where: { name == $0.rawValue || name.hasPrefix($0.rawValue + "-") })
        else { return nil }
        self = widget
    }

    /// The `_meta` of a tool whose results this widget shows as `kind`.
    func toolMeta(kind: String) -> [String: Value] {
        let uri = uri
        return [
            "ui": ["resourceUri": .string(uri)],
            "ui/resourceUri": .string(uri),
            "openai/outputTemplate": .string(uri),
            Self.viewKey: .string(kind),
        ]
    }

    /// The kind of view for the tool named `name`, or `nil` for one whose result the view can't show,
    /// such as an image or a recording.
    static func kind(forTool name: String) -> String? {
        let binary = ["capture_", "photo", "_audio_fetch", "messages_attachment_read", "maps_generate", "files_read"]
        if binary.contains(where: { name.hasPrefix($0) || name.hasSuffix($0) }) { return nil }
        switch name {
        case "notes_read": return "note"
        case "events_fetch", "events_create", "events_update": return "events"
        case "calendars_list": return "calendars"
        case "contacts_me", "contacts_search", "contacts_list", "contacts_create", "contacts_update": return "contacts"
        case "reminders_today", "reminders_overdue", "reminders_upcoming", "reminders_fetch", "reminders_search",
            "reminders_get", "reminders_create", "reminders_update", "reminders_complete", "reminders_delete_batch":
            return "reminders"
        case "reminders_lists", "reminders_lists_get": return "reminder-lists"
        case "weather_current": return "weather-current"
        case "weather_minute": return "weather-minute"
        case "weather_hourly": return "weather-hourly"
        case "weather_daily": return "weather-daily"
        case "mail_messages_search": return "mail-list"
        case "mail_messages_read": return "mail-message"
        case "messages_fetch": return "messages-thread"
        case "maps_search", "maps_explore", "location_geocode", "location_reverse-geocode": return "maps-places"
        case "maps_directions", "maps_eta": return "maps-trip"
        case "location_current": return "location"
        case "music_now_playing": return "music-now"
        case "music_catalog_search", "music_playlist_tracks": return "music-items"
        case "music_playlists_list": return "music-playlists"
        case "phone_calls_fetch": return "phone-calls"
        case "voicemails_fetch": return "voicemails"
        case "voice_memos_fetch": return "voice-memos"
        case "shortcuts_list": return "shortcuts"
        case "files_list", "files_search": return "files"
        case "homes_list": return "home-homes"
        case "rooms_list": return "home-rooms"
        case "scenes_list": return "home-scenes"
        case "accessories_list": return "home-accessories"
        default: return "auto"
        }
    }

    /// Which results get a card.
    enum CardMode: String, CaseIterable {
        /// No result gets one.
        case none
        /// Every result the view can draw.
        case every
        /// Only changes, such as a new reminder or an updated event. Lookups, which a model often makes for
        /// itself while it researches, come back as text alone.
        case changes
        /// Only a change that left something for the person to do, because all or part of it failed.
        case actionNeeded
    }

    /// The setting that holds the `CardMode`.
    static let cardModeKey = "resultCardsMode"

    static func cardMode(in defaults: UserDefaults = .standard) -> CardMode {
        defaults.string(forKey: cardModeKey).flatMap(CardMode.init) ?? .actionNeeded
    }

    /// Whether a change left something for the person to do: all or part of it failed.
    static func needsAction(_ result: Value) -> Bool {
        guard let object = result.objectValue else { return false }
        if object["actionStatus"]?.stringValue == "FailedActionStatus" { return true }
        if ["failed", "partial"].contains(object["status"]?.stringValue ?? "") { return true }
        if let failed = object["failed"] {
            if let list = failed.arrayValue { return !list.isEmpty }
            return failed.intValue.map { $0 > 0 } ?? (failed.stringValue != nil)
        }
        return ["items", "results"].contains { key in
            object[key]?.arrayValue?.contains { $0.objectValue?["status"]?.stringValue == "failed" } == true
        }
    }

    /// The kind of a result that gets no card. The view draws nothing for it,
    /// for a client that still has the tool list from before the setting changed.
    static let hiddenKind = "none"

    /// Whether clients get a card for `tool`'s results. Unless every result gets one,
    /// a tool gets one when it makes changes and has a view of its own; the generic view (`auto`) doesn't count.
    static func showsCard(for tool: Tool, defaults: UserDefaults = .standard) -> Bool {
        guard cardMode(in: defaults) != .none, let kind = kind(forTool: tool.name) else { return false }
        guard cardMode(in: defaults) != .every else { return true }
        return tool.isWrite && kind != "auto"
    }

    /// The view's `_meta` for `tool` in `tools/list`, or none for a tool whose results get no card.
    static func toolMeta(for tool: Tool, defaults: UserDefaults = .standard) -> [String: Value] {
        guard showsCard(for: tool, defaults: defaults), let kind = kind(forTool: tool.name) else { return [:] }
        return view.toolMeta(kind: kind)
    }

    /// The `_meta` of a result of `tool`: what kind of result it is, and any data the tool left for the view.
    static func resultMeta(
        for tool: Tool,
        viewData: [String: Value] = [:],
        needsAction: Bool = false,
        defaults: UserDefaults = .standard
    ) -> Metadata? {
        guard let kind = kind(forTool: tool.name) else { return nil }
        guard showsCard(for: tool, defaults: defaults),
            needsAction || cardMode(in: defaults) != .actionNeeded
        else {
            return Metadata(additionalFields: [viewKey: .string(hiddenKind)])
        }
        var fields: [String: Value] = [viewKey: .string(kind)]
        if !viewData.isEmpty { fields[viewDataKey] = .object(viewData) }
        return Metadata(additionalFields: fields)
    }

    /// The widget's `resources/list` entry.
    var resource: Resource {
        Resource(
            name: "imcp-" + rawValue,
            uri: uri,
            title: "iMCP",
            mimeType: Self.mimeType,
            _meta: Metadata(additionalFields: ["ui": Self.policy])
        )
    }

    /// The widget's contents for `resources/read`.
    func contents(for requested: String) -> ReadResource.Result? {
        guard let html else { return nil }
        return ReadResource.Result(contents: [
            .text(html, uri: requested, mimeType: Self.mimeType, _meta: Metadata(additionalFields: ["ui": Self.policy]))
        ])
    }

    /// No network access, and no outside files but Apple Music artwork. The card draws its own border.
    private static let policy: Value = [
        "prefersBorder": false,
        "csp": [
            "connectDomains": [],
            "resourceDomains": [
                "https://*.mzstatic.com", "https://is1-ssl.mzstatic.com", "https://is2-ssl.mzstatic.com",
                "https://is3-ssl.mzstatic.com", "https://is4-ssl.mzstatic.com", "https://is5-ssl.mzstatic.com",
            ],
        ],
    ]
}
