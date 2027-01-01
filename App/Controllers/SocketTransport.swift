import Dispatch
import Foundation
import Logging
import MCP

/// An MCP transport over a connected socket
/// that carries newline-delimited JSON-RPC messages,
/// like the stdio transport that `imcp-server` relays.
actor SocketTransport: Transport {
    /// The longest message the transport accepts, excluding the newline.
    static let maximumMessageLength = 16 * 1024 * 1024

    nonisolated let logger: Logger

    private let channel: DispatchIO
    private let queue: DispatchQueue
    private let onEnd: @Sendable () -> Void
    private let messages: AsyncThrowingStream<Data, Swift.Error>
    private let continuation: AsyncThrowingStream<Data, Swift.Error>.Continuation
    private var isConnected = false
    private var isClosed = false
    private var closesAfterDenial = false
    private var isSendingLastMessage = false

    /// Creates a transport that owns `descriptor` and closes it when the transport disconnects.
    ///
    /// - Parameter onEnd: Called once when a connected transport can receive nothing more,
    ///   because the peer closed its end or the transport disconnected.
    ///   The stream of messages ends only after its reader has handled the messages before the end,
    ///   which can take as long as the tools in a batch.
    init(descriptor: Int32, logger: Logger? = nil, onEnd: @escaping @Sendable () -> Void = {}) {
        self.onEnd = onEnd
        let queue = DispatchQueue(label: "me.mattt.iMCP.socket-transport")
        self.queue = queue
        self.channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: queue) { _ in
            close(descriptor)
        }
        self.channel.setLimit(lowWater: 1)
        self.logger =
            logger
            ?? Logger(label: "me.mattt.iMCP.socket-transport", factory: { _ in SwiftLogNoOpLogHandler() })
        (self.messages, self.continuation) = AsyncThrowingStream.makeStream()
    }

    func connect() async throws {
        guard !isConnected else { return }
        guard !isClosed else {
            throw MCPError.transportError(POSIXError(.ENOTCONN))
        }
        isConnected = true

        // The read handler runs on the channel's serial queue,
        // so the framer sees chunks in order.
        let framer = LineFramer(maximumLength: Self.maximumMessageLength)
        let continuation = self.continuation
        let onEnd = self.onEnd
        channel.read(offset: 0, length: Int.max, queue: queue) { done, data, error in
            defer { if done { onEnd() } }
            if let data, !data.isEmpty {
                do {
                    for message in try framer.append(Data(data)) {
                        continuation.yield(message)
                    }
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
            }
            guard done else { return }
            if error == 0 || error == ECANCELED {
                continuation.finish()
            } else {
                continuation.finish(
                    throwing: MCPError.transportError(POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO))
                )
            }
        }
    }

    /// Closes the socket, whether or not the transport connected.
    func disconnect() async {
        closeNow()
    }

    private func closeNow() {
        guard !isClosed else { return }
        isClosed = true
        isConnected = false
        channel.close(flags: .stop)
        continuation.finish()
    }

    /// Sends nothing more except the error response that denies `initialize`,
    /// and closes the socket after it.
    ///
    /// A client can send other requests with `initialize`, and their answers can come first,
    /// so the transport looks for the denial itself.
    func disconnectAfterDenial() {
        closesAfterDenial = true
    }

    /// Whether `message` is the error response that ``ConnectionApprovalGate`` denies `initialize` with.
    private static func isDenial(_ message: Data) -> Bool {
        struct Response: Decodable {
            struct Failure: Decodable { var code: Int }
            var error: Failure?
        }
        let response = try? JSONDecoder().decode(Response.self, from: message)
        return response?.error?.code == MCPError.connectionClosed.code
    }

    func send(_ data: Data) async throws {
        guard isConnected, !isSendingLastMessage else {
            throw MCPError.transportError(POSIXError(.ENOTCONN))
        }
        // The actor can start another send while this one waits for the write.
        // Only this message goes out; a later send fails.
        let isLastMessage = closesAfterDenial
        if isLastMessage {
            guard Self.isDenial(data) else {
                throw MCPError.transportError(POSIXError(.ENOTCONN))
            }
            isSendingLastMessage = true
        }
        defer {
            if isLastMessage {
                closeNow()
            }
        }

        var message = data
        message.append(UInt8(ascii: "\n"))
        let payload = message.withUnsafeBytes { DispatchData(bytes: $0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Swift.Error>) in
            channel.write(offset: 0, data: payload, queue: queue) { done, _, error in
                guard done else { return }
                if error == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: MCPError.transportError(POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO))
                    )
                }
            }
        }
    }

    func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        messages
    }
}

/// Watches a socket whose peer only waits for an answer, and reports once if the peer goes away.
final class SocketPeerMonitor: Sendable {
    private let source: any DispatchSourceRead
    private let cancellation = DispatchGroup()

    /// Starts watching `descriptor`, which must stay open until ``stop()`` returns.
    init(descriptor: Int32, onClose: @escaping @Sendable () -> Void) {
        source = DispatchSource.makeReadSource(
            fileDescriptor: descriptor,
            queue: DispatchQueue(label: "me.mattt.iMCP.socket-peer")
        )
        cancellation.enter()
        source.setCancelHandler { [cancellation] in cancellation.leave() }
        source.setEventHandler { [source] in
            guard !source.isCancelled, !LocalSocket.isPeerWaiting(on: descriptor) else { return }
            source.cancel()
            onClose()
        }
        source.activate()
    }

    /// Stops watching, and returns when the descriptor is no longer in use.
    func stop() async {
        source.cancel()
        await withCheckedContinuation { continuation in
            cancellation.notify(queue: .global()) { continuation.resume() }
        }
    }
}

/// Splits a byte stream into newline-delimited messages.
///
/// Not thread-safe: use it from one serial queue.
final class LineFramer: @unchecked Sendable {
    struct MessageTooLong: Swift.Error {}

    private let maximumLength: Int
    private var pending = Data()

    init(maximumLength: Int) {
        self.maximumLength = maximumLength
    }

    /// Adds `data` and returns the complete, nonblank messages it finishes.
    func append(_ data: Data) throws -> [Data] {
        // What was pending has no newline, so only the new bytes are searched.
        // Searching all of a long message again for each chunk takes quadratic time.
        var searched = pending.count
        pending.append(data)
        var messages: [Data] = []
        while let newline = pending[(pending.startIndex + searched)...].firstIndex(of: UInt8(ascii: "\n")) {
            searched = 0
            let message = Data(pending[..<newline])
            pending.removeSubrange(...newline)
            guard message.count <= maximumLength else { throw MessageTooLong() }
            if !message.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                messages.append(message)
            }
        }
        guard pending.count <= maximumLength else { throw MessageTooLong() }
        return messages
    }
}
