import Darwin
import Foundation
import MCP

/// A call to one of iMCP's tools.
struct ToolCall: Equatable {
    var tool: String
    var arguments: [String: Value] = [:]
}

/// What a tool returned.
struct ToolResult: Equatable {
    enum Content: Equatable {
        case text(String)
        /// An image or audio.
        case file(Data, mimeType: String)
    }

    var content: [Content]
    var isError = false
    /// Why the app refused the call without running the tool, if it did.
    var refusal: ToolRefusal? = nil

    /// The text parts of the result.
    var text: String {
        content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }
}

/// One connection to the app for one command: hello, `initialize`, requests, and close.
///
/// A command does one thing at a time and then exits, so the session blocks.
final class ToolSession {
    /// The longest message that the session reads, excluding the newline.
    /// The app can send an image or audio in one message.
    static let maximumMessageLength = 256 * 1024 * 1024
    /// How long the app has to answer `initialize`, which it does without asking the person.
    static let initializeTimeout: Duration = .seconds(15)

    /// The app's version, from `initialize`.
    private(set) var serverVersion: String?

    private let descriptor: Int32
    private var buffer = Data()
    private var searched = 0
    private var lastID = 0

    /// Connects to the app and initializes a session, and asks the app not to open a dialog.
    ///
    /// iMCP 1.10.0 and earlier don't know that request and can show a dialog.
    ///
    /// - Throws: ``CommandFailure`` with the code for an app that isn't running,
    ///   fails the signature check, or doesn't approve the credential.
    init(environment: CommandEnvironment) throws {
        let credential = try environment.presentedCredential()
        descriptor = try Self.connect(environment)
        try send(LocalSocketHello(credential: credential?.value, prompt: false).encoded())
        try initialize(source: credential?.source)
    }

    deinit {
        // This also runs when `init` throws, because every property has its value by then.
        close(descriptor)
    }

    private static func connect(_ environment: CommandEnvironment) throws -> Int32 {
        do {
            return try environment.connect()
        } catch {
            throw CommandFailure(connecting: error)
        }
    }

    /// Sends a hello that asks for a login or a logout, and returns the app's one-line answer.
    ///
    /// - Parameter timeout: How long to wait. A login waits for the person.
    static func exchange(
        _ hello: LocalSocketHello,
        environment: CommandEnvironment,
        timeout: Duration
    ) throws -> LocalSocketReply {
        let descriptor = try connect(environment)
        defer { close(descriptor) }
        do {
            try writeAll(hello.encoded(), to: descriptor)
            let line = try LocalSocket.readLine(
                from: descriptor,
                maximumLength: LocalSocketReply.maximumLength,
                timeout: timeout
            )
            return try LocalSocketReply.decode(line)
        } catch {
            throw CommandFailure(
                code: .unavailable,
                message:
                    "iMCP closed the connection without an answer. Check that its server is on and it's up to date."
            )
        }
    }

    /// How long the app has to send the code of a login, which it does without asking the person.
    static let codeTimeout: Duration = .seconds(15)

    /// Asks the app for a login, and saves the credential that it issues.
    ///
    /// The app first sends the code that its dialog shows.
    /// An app that doesn't know the code sends nothing, or a line without one, and the login fails.
    ///
    /// The app removes the earlier login only after `save` returns and it hears about it.
    /// If `save` throws, the app removes the new credential.
    ///
    /// - Returns: The app's last line, or its refusal.
    static func login(
        environment: CommandEnvironment,
        timeout: Duration,
        codeTimeout: Duration = codeTimeout,
        showCode: (LoginCode) -> Void,
        save: (String) throws -> Void
    ) throws -> LocalSocketReply {
        let descriptor = try connect(environment)
        defer { close(descriptor) }
        func readReply(timeout: Duration, or message: String) throws -> LocalSocketReply {
            do {
                let line = try LocalSocket.readLine(
                    from: descriptor,
                    maximumLength: LocalSocketReply.maximumLength,
                    timeout: timeout
                )
                return try LocalSocketReply.decode(line)
            } catch {
                throw CommandFailure(code: .unavailable, message: message)
            }
        }
        // If the app closed the connection already, there is no reply to read.
        try? writeAll(LocalSocketHello(login: true, showsCode: true).encoded(), to: descriptor)
        let noCode = """
            iMCP didn't send a login code. Check that its server is on and that it's up to date. \
            If you just updated iMCP, quit it and open it again.
            """
        let first = try readReply(timeout: codeTimeout, or: noCode)
        guard first.error == nil else { return first }
        guard let code = first.code.flatMap(LoginCode.init) else {
            throw CommandFailure(code: .unavailable, message: noCode)
        }
        showCode(code)
        let reply = try readReply(
            timeout: timeout,
            or: "iMCP closed the connection without an answer. Check that its server is on and it's up to date."
        )
        guard let credential = reply.credential, reply.error == nil else { return reply }
        try save(credential)
        try? writeAll(LocalSocketReply(saved: true).encoded(), to: descriptor)
        return try readReply(
            timeout: .seconds(10),
            or: "iMCP didn't confirm the login. Run \"imcp auth login\" again."
        )
    }

    // MARK: - Requests

    /// Calls a tool and returns its result, which can be a tool error.
    func call(_ call: ToolCall) throws -> ToolResult {
        struct Parameters: Encodable {
            var name: String
            var arguments: [String: Value]
        }
        struct Result: Decodable {
            struct Content: Decodable {
                var type: String
                var text: String?
                var data: String?
                var mimeType: String?
            }
            var content: [Content]
            var isError: Bool?
            var _meta: [String: Value]?
        }
        let result: Result = try request(
            "tools/call",
            parameters: Parameters(name: call.tool, arguments: call.arguments)
        )
        let content = try result.content.map { item -> ToolResult.Content in
            if let text = item.text { return .text(text) }
            guard let encoded = item.data, let data = Data(base64Encoded: encoded) else {
                throw CommandFailure(
                    code: .failure,
                    message: "\(call.tool) returned \"\(item.type)\" content that imcp can't read."
                )
            }
            return .file(data, mimeType: item.mimeType ?? "application/octet-stream")
        }
        let reason = result._meta?[ToolRefusal.metadataKey]?.stringValue
        return ToolResult(
            content: content,
            isError: result.isError ?? false,
            refusal: reason.flatMap(ToolRefusal.init(rawValue:))
        )
    }

    /// Returns the names of the tools that the app offers now.
    func listTools() throws -> [String] {
        struct Parameters: Encodable { var cursor: String? }
        struct Result: Decodable {
            struct Tool: Decodable { var name: String }
            var tools: [Tool]
            var nextCursor: String?
        }
        var names: [String] = []
        var cursor: String?
        repeat {
            let result: Result = try request("tools/list", parameters: Parameters(cursor: cursor))
            names += result.tools.map(\.name)
            guard result.nextCursor != cursor else { break }
            cursor = result.nextCursor
        } while cursor != nil
        return names
    }

    private struct Closed: Error {}

    private struct Request<Parameters: Encodable>: Encodable {
        var jsonrpc = "2.0"
        var id: Int
        var method: String
        var params: Parameters
    }

    private struct Response<Result: Decodable>: Decodable {
        var result: Result?
        var error: RemoteError?
    }

    /// Any message. A notification or a request from the app has a method.
    private struct Envelope: Decodable {
        var id: Int?
        var method: String?
    }

    private struct RemoteError: Error, Decodable {
        var code: Int
        var message: String
    }

    private func initialize(source: PresentedCredential.Source?) throws {
        struct Parameters: Encodable {
            struct Info: Encodable {
                var name = "Command Line"
                var version = "1"
            }
            var protocolVersion = "2025-06-18"
            var capabilities: [String: String] = [:]
            var clientInfo = Info()
        }
        struct Result: Decodable {
            struct Info: Decodable { var version: String }
            var serverInfo: Info
        }
        var timeout = timeval(tv_sec: Int(Self.initializeTimeout.components.seconds), tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        do {
            let result: Result = try exchange("initialize", parameters: Parameters())
            serverVersion = result.serverInfo.version
        } catch let error as RemoteError {
            guard error.code == MCPError.connectionClosed.code else {
                throw CommandFailure(code: .failure, message: "iMCP refused the connection: \(error.message)")
            }
            throw source == .environment ? CommandFailure.environmentCredentialNotApproved : .notApproved
        } catch is Closed {
            // The app closes without an answer when its server is off or it rejects the signature of `imcp`.
            throw CommandFailure(
                code: .unavailable,
                message: "iMCP closed the connection. Check that its server is on and that it's up to date."
            )
        }
        // The tool's own time isn't limited: a tool can wait for the person.
        timeout = timeval()
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        try send(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8) + [UInt8(ascii: "\n")])
    }

    private func request<Parameters: Encodable, Result: Decodable>(
        _ method: String,
        parameters: Parameters
    ) throws -> Result {
        do {
            return try exchange(method, parameters: parameters)
        } catch let error as RemoteError {
            throw CommandFailure(code: .failure, message: error.message)
        } catch is Closed {
            throw CommandFailure(code: .failure, message: "iMCP closed the connection before it answered.")
        }
    }

    /// Sends a request and reads messages until its response arrives.
    private func exchange<Parameters: Encodable, Result: Decodable>(
        _ method: String,
        parameters: Parameters
    ) throws -> Result {
        lastID += 1
        let encoder = JSONEncoder()
        // Base64 can be full of slashes, and the app limits the length of a message.
        encoder.outputFormatting = .withoutEscapingSlashes
        var data = try encoder.encode(Request(id: lastID, method: method, params: parameters))
        data.append(UInt8(ascii: "\n"))
        try send(data)
        while true {
            let line = try readMessage()
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: line),
                envelope.method == nil, envelope.id == lastID
            else { continue }
            guard let response = try? JSONDecoder().decode(Response<Result>.self, from: line) else {
                throw CommandFailure(code: .failure, message: "iMCP sent an answer to \(method) that imcp can't read.")
            }
            if let error = response.error { throw error }
            guard let result = response.result else {
                throw CommandFailure(code: .failure, message: "iMCP sent an empty answer to \(method).")
            }
            return result
        }
    }

    // MARK: - Bytes

    private func send(_ data: Data) throws {
        do {
            try Self.writeAll(data, to: descriptor)
        } catch {
            // The app can deny the connection and close it before it reads everything,
            // and its answer can still be there to read.
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw LocalSocket.Error.posix(call: "write", code: errno) }
                offset += count
            }
        }
    }

    private func readMessage() throws -> Data {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            if let newline = buffer[(buffer.startIndex + searched)...].firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(buffer[..<newline])
                buffer = Data(buffer[(newline + 1)...])
                searched = 0
                if line.isEmpty { continue }
                return line
            }
            searched = buffer.count
            guard buffer.count <= Self.maximumMessageLength else {
                throw CommandFailure(code: .failure, message: "iMCP sent an answer that is too long.")
            }
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw Closed() }
            buffer.append(contentsOf: chunk[..<count])
        }
    }
}
