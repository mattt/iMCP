import Foundation

/// Edits the iMCP entry in the `mcpServers` of a client's JSON settings file,
/// such as Claude Desktop's configuration or Claude Code's `~/.claude.json`.
enum ClaudeDesktopSettings {
    private typealias Object = [String: Any]

    private struct InvalidObject: LocalizedError {
        let field: String
        let client: String

        var errorDescription: String? {
            "Expected a JSON object for \(field) in the \(client) configuration."
        }
    }

    /// Reads the selected destination after the setup and save panels have closed.
    ///
    /// iMCP trusts Claude Desktop and Claude Code by their code signatures, so it writes no credential.
    /// It keeps the server's environment as it is,
    /// including a credential that an earlier version wrote,
    /// which keeps working.
    ///
    /// - Parameter client: The client's name, for errors.
    static func update(at url: URL, command: String, client: String = "Claude Desktop") throws {
        var config = try read(at: url, client: client)
        var servers = try object(config["mcpServers"], field: "mcpServers", client: client)
        var server = try object(servers["iMCP"], field: "mcpServers.iMCP", client: client)
        if server["env"] != nil {
            _ = try object(server["env"], field: "mcpServers.iMCP.env", client: client)
        }

        server["command"] = command
        servers["iMCP"] = server
        config["mcpServers"] = servers

        let data = try JSONSerialization.data(
            withJSONObject: config,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func read(at url: URL, client: String) throws -> Object {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }
        return try object(JSONSerialization.jsonObject(with: data), field: "the document", client: client)
    }

    private static func object(_ value: Any?, field: String, client: String) throws -> Object {
        guard let value else { return [:] }
        guard let object = value as? Object else { throw InvalidObject(field: field, client: client) }
        return object
    }
}
