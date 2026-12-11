import Foundation
import JSONSchema
import MCP
import Ontology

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
    /// Otherwise the client reports this name itself, and any process can send any name.
    /// Show it, but do not use it to decide what the call can do.
    @TaskLocal public static var clientName: String?

    /// Whether iMCP verified ``clientName``:
    /// `true` when it's the signing identifier of a client that a verified code signature admitted,
    /// and `false` when the client reported it, or when there's no name.
    /// A window that shows the name can say whether the client chose it.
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
