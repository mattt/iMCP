import CryptoKit
import Foundation
import MCP

/// Views that show the results of iMCP's tools, for clients that support MCP Apps.
///
/// Each widget is an HTML file in the app's resources. Its address carries a digest of the file,
/// because clients keep a widget by its address; an older address still gets the current file.
enum AppWidget: String, CaseIterable, Sendable {
    /// Results drawn like the Apple apps: a note, calendar events, contacts, weather, and so on.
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
        case "events_fetch": return "events"
        case "contacts_me", "contacts_search", "contacts_list": return "contacts"
        case "weather_current": return "weather-current"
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
        default: return "auto"
        }
    }

    /// The view's `_meta` for `tool` in `tools/list`, or none for a tool whose result the view can't show.
    static func toolMeta(for tool: Tool) -> [String: Value] {
        guard let kind = kind(forTool: tool.name) else { return [:] }
        return view.toolMeta(kind: kind)
    }

    /// The `_meta` of a result of the tool named `name`:
    /// what kind of result it is, and any data the tool left for the view.
    static func resultMeta(forTool name: String, viewData: [String: Value] = [:]) -> Metadata? {
        guard let kind = kind(forTool: name) else { return nil }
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
