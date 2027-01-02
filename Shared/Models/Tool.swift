import Foundation
import JSONSchema
import MCP
import OSLog
import Ontology

private let log = Logger.server

public struct Tool: Sendable {
    let name: String
    let description: String
    let inputSchema: JSONSchema
    let annotations: MCP.Tool.Annotations
    private let implementation: @Sendable ([String: Value]) async throws -> Value

    public init<T: Encodable>(
        name: String,
        description: String,
        inputSchema: JSONSchema,
        annotations: MCP.Tool.Annotations,
        implementation: @Sendable @escaping ([String: Value]) async throws -> T
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.annotations = annotations
        self.implementation = { input in
            let result = try await implementation(input)

            let encoder = JSONEncoder()
            encoder.userInfo[Ontology.DateTime.timeZoneOverrideKey] =
                TimeZone.current
            encoder.userInfo[JSONLD.omitsNestedTypesKey] = true
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

            let data = try encoder.encode(result)

            let decoder = JSONDecoder()
            return try decoder.decode(Value.self, from: data)
        }
    }

    public func callAsFunction(_ input: [String: Value]) async throws -> Value {
        try await implementation(input)
    }
}

extension Tool {
    /// The tool as `tools/list` returns it to clients, with `meta` as its `_meta`.
    func listing(meta: [String: Value] = [:]) throws -> MCP.Tool {
        MCP.Tool(
            name: name,
            description: description,
            inputSchema: try Value(inputSchema),
            annotations: annotations,
            _meta: meta.isEmpty ? nil : Metadata(additionalFields: meta)
        )
    }

    /// The tool's `tools/list` entry as pretty-printed JSON with sorted keys,
    /// which Settings copies with "Copy Tool Definition".
    ///
    /// This encodes the same value as the server, with the server's options and line breaks added.
    func definitionJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(listing()), as: UTF8.self)
    }
}

/// An error whose description, failure reason, and recovery suggestion a client may read.
///
/// Conform only an error type of iMCP's own, after checking that its text is meant for clients.
/// For any other error, the client gets only the domain and code.
protocol ClientReadableError: LocalizedError {}

/// An error that a tool throws when a setting in iMCP refuses the call.
protocol ToolRefusalError: ClientReadableError {
    /// Why the call was refused, or `nil` if the error is about something else.
    var refusal: ToolRefusal? { get }
}

extension CallTool.Result {
    /// Creates the result that reports a tool's error to the client,
    /// or throws a `CancellationError` again if the call was cancelled.
    ///
    /// The MCP SDK sends no response to a request whose handler throws `CancellationError`,
    /// as the MCP specification asks for a request that the client cancelled.
    /// The end of the client's connection also cancels the call.
    /// A `CancellationError` from a call that isn't cancelled is reported like any other error,
    /// because a request without a response would wait for the client's timeout.
    init(toolError error: any Error) throws {
        if error is CancellationError, Task.isCancelled {
            throw error
        }
        let message = Self.message(for: error)
        let text = "Error: \(message)"
        if let refusal = (error as? any ToolRefusalError)?.refusal {
            self.init(refusal: refusal, text: text)
        } else {
            self.init(content: [.text(text: text, annotations: nil, _meta: nil)], isError: true)
        }
    }

    /// Returns the text that tells the client what went wrong.
    ///
    /// A ``ClientReadableError``, or an `NSError` in one of iMCP's own domains,
    /// is described by its message, then its reason and suggestion, when it has them.
    /// Any other error is described by its domain and code only,
    /// because its text can hold file paths or other private data.
    /// The domain and code of an error, and those of the error that caused it, identify it in a bug report.
    private static func message(for error: any Error) -> String {
        if let error = error as? any ClientReadableError, let message = error.errorDescription, !message.isEmpty {
            return message.adding(error.failureReason).adding(error.recoverySuggestion)
        }
        let systemError = error as NSError
        let (domain, code) = (systemError.domain, systemError.code)
        var message = "The operation failed"
        if clientReadableDomains.contains(domain) {
            message = systemError.localizedDescription
                .adding(systemError.localizedFailureReason)
                .adding(systemError.localizedRecoverySuggestion)
        } else if domain == "MKErrorDomain", let text = mapKitMessages[code] {
            message = text
        }
        // Foundation's description of an error without one ends with the second form.
        if !message.contains("(\(domain) \(code))"), !message.contains("(\(domain) error \(code).)") {
            message += " (\(domain) \(code))"
        }
        if let cause = systemError.userInfo[NSUnderlyingErrorKey] as? NSError {
            message += " (caused by \(cause.domain) \(cause.code))"
        }
        return message
    }

    /// What to say for each `MKError.Code`.
    ///
    /// iMCP writes these texts, because MapKit's own can name a place from the request.
    /// The helper shares this file and doesn't use MapKit, so the codes are numbers.
    private static let mapKitMessages: [Int: String] = [
        1: "Apple Maps couldn't complete the request.",
        2: "Apple Maps couldn't be reached or failed. Check the internet connection and try again.",
        3: "Apple Maps got too many requests. Wait a minute and try again.",
        4: "Apple Maps found no such place.",
        5: "Apple Maps found no route between these places.",
        6: "Apple Maps sent an answer that couldn't be read.",
    ]

    /// The domains of the `NSError`s that iMCP's services create, whose messages iMCP writes,
    /// and of the MusicKit errors that are plain cases with one fixed text each.
    /// `MusicDataRequest.Error` isn't one of those: its text comes from Apple Music's answer.
    ///
    /// The client gets only the domain and code of an error in a domain that isn't listed.
    private static let clientReadableDomains: Set<String> = [
        "CalendarError",
        "CaptureServiceError",
        "ContactsService",
        "LocationServiceError",
        "MapsServiceError",
        "MusicKit.MusicSubscription.Error",
        "MusicKit.MusicTokenRequestError",
        "MusicServiceError",
        "RemindersError",
        "ShortcutsError",
        "SoundError",
        "WeatherServiceError",
    ]

    /// Runs a tool call from a client connection and returns the result that iMCP's server sends:
    /// audio or image content for audio or image data, JSON text for any other value,
    /// and for an error, the result that ``init(toolError:)`` makes.
    ///
    /// - Parameters:
    ///   - name: The tool, as anyone who can read the log sees it.
    ///   - connectionID: The client connection that made the call.
    ///   - clientLabel: The client, as anyone who can read the log sees it.
    ///   - clientName: The name that the client sends, which the log shows only as a hash.
    ///   - operation: Runs the tool.
    /// - Returns: `nil` if `operation` returns `nil` because the service doesn't have the tool.
    /// - Throws: The `CancellationError` of a call that was cancelled.
    static func forToolCall(
        named name: String,
        connectionID: UUID,
        clientLabel: String = "(not verified)",
        clientName: String = "",
        resultMeta: (() -> Metadata?)? = nil,
        operation: () async throws -> Value?
    ) async throws -> CallTool.Result? {
        do {
            // The connection can close before the tool starts.
            try Task.checkCancellation()
            guard let value = try await operation() else { return nil }
            log.notice(
                "Tool \(name, privacy: .public) executed successfully for \(connectionID), client \(clientLabel, privacy: .public) \(clientName, privacy: .private(mask: .hash))"
            )
            switch value {
            case .data(let mimeType?, let data) where mimeType.hasPrefix("audio/"):
                return CallTool.Result(
                    content: [
                        .audio(data: data.base64EncodedString(), mimeType: mimeType, annotations: nil, _meta: nil)
                    ],
                    isError: false
                )
            case .data(let mimeType?, let data) where mimeType.hasPrefix("image/"):
                return CallTool.Result(
                    content: [
                        .image(data: data.base64EncodedString(), mimeType: mimeType, annotations: nil, _meta: nil)
                    ],
                    isError: false
                )
            default:
                let encoder = JSONEncoder()
                encoder.userInfo[Ontology.DateTime.timeZoneOverrideKey] = TimeZone.current
                encoder.userInfo[JSONLD.omitsNestedTypesKey] = true
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let text = String(decoding: try encoder.encode(value), as: UTF8.self)
                return CallTool.Result(
                    content: [.text(text: text, annotations: nil, _meta: nil)],
                    isError: false,
                    _meta: resultMeta?()
                )
            }
        } catch {
            let result: CallTool.Result
            do {
                result = try CallTool.Result(toolError: error)
            } catch {
                log.notice(
                    "Tool \(name, privacy: .public) was cancelled for \(connectionID), client \(clientLabel, privacy: .public) \(clientName, privacy: .private(mask: .hash))"
                )
                throw error
            }
            log.error(
                "Error executing tool \(name, privacy: .public) for \(connectionID), client \(clientLabel, privacy: .public) \(clientName, privacy: .private(mask: .hash)): \(error.localizedDescription, privacy: .private)"
            )
            return result
        }
    }
}

/// Information about the tool call in progress.
public enum ToolCallContext {
    /// The client connection that made the call,
    /// so that a tool can tie what it keeps to the connection and remove it when the connection closes.
    @TaskLocal public static var connectionID: UUID?

    /// The name of the client that made the call, for display to the user, when it is known.
    ///
    /// For a connection that iMCP admitted by a verified code signature,
    /// this is the signing identifier, such as `com.anthropic.claude-code`,
    /// which the approval dialog showed.
    /// For a client with a credential that iMCP issued, this is the name in the credential's record.
    /// Otherwise the client reports this name itself, and any process can send any name.
    /// Show it, but do not use it to decide what the call can do.
    @TaskLocal public static var clientName: String?

    /// Whether iMCP verified ``clientName``:
    /// `true` when it's the signing identifier of a client that a verified code signature admitted,
    /// and `false` when it comes from a credential's record or from the client, or when there's no name.
    @TaskLocal public static var clientNameIsVerified = false

    /// Where a tool puts data that only the view of its result reads, such as calendar colors.
    @TaskLocal static var viewData: ToolViewDataBox?
}

/// Data for the view of a tool's result, kept out of the text that the model reads.
final class ToolViewDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Value] = [:]

    var data: [String: Value] { lock.withLock { stored } }

    func set(_ key: String, _ value: Value) { lock.withLock { stored[key] = value } }
}

/// A JSON-LD document that lists values in `@graph` under one `@context`.
///
/// Return a list as a graph so that its values keep their Schema.org context
/// without each value repeating it.
public struct JSONLDGraph<Element: Encodable>: Encodable {
    /// The values in the graph.
    public var elements: [Element]

    /// Properties of the document that apply to every value, such as attribution.
    public var properties: [String: Value]

    public init(_ elements: [Element], properties: [String: Value] = [:]) {
        self.elements = elements
        self.properties = properties
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }

        init(_ stringValue: String) { self.stringValue = stringValue }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode("https://schema.org", forKey: Key("@context"))
        try container.encode(elements, forKey: Key("@graph"))
        for (key, value) in properties {
            try container.encode(value, forKey: Key(key))
        }
    }
}

extension String {
    /// Returns this message with another sentence after it, unless there is none or the message already has it.
    fileprivate func adding(_ sentence: String?) -> String {
        guard let sentence, !sentence.isEmpty, !contains(sentence) else { return self }
        let end = last.map { ".!?:".contains($0) } == true ? "" : "."
        return "\(self)\(end) \(sentence)"
    }
}
