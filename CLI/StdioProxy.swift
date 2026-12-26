import Dispatch
import Logging
import MCP
import ServiceLifecycle
import SystemPackage

import struct Foundation.Data

/// A proxy between standard I/O and a connected socket to the iMCP app.
actor StdioProxy {
    private let channel: DispatchIO
    private let queue = DispatchQueue(label: "me.mattt.iMCP.server.socket")
    private let input: FileDescriptor
    private let output: FileDescriptor
    private let stdinBufferSize: Int
    private let logger: Logger
    private var isRunning = false

    /// Whether the proxy has read anything from stdin.
    ///
    /// Once it has, the session belongs to this connection,
    /// and `imcp-server` must not continue it on another one.
    private(set) var hasReadInput = false

    /// How long a client can take to read the data that the proxy already has, once the session ends.
    ///
    /// The proxy reads the socket faster than a client can read stdout,
    /// so a session can end in the middle of a long result.
    private static let drainLimit = Duration.seconds(1)

    /// When the proxy gives up on a client that doesn't read, or `nil` while the session is open.
    private var drainDeadline: ContinuousClock.Instant?

    /// Creates a proxy that forwards stdin to `socket` and socket data to stdout.
    ///
    /// The proxy owns `socket` and closes it when it stops.
    ///
    /// - Parameters:
    ///   - socket: A socket connected to an app that passed the code-signing check.
    ///   - input: The descriptor to read as stdin. The proxy makes it nonblocking and doesn't close it.
    ///   - output: The descriptor to write as stdout. The proxy makes it nonblocking and doesn't close it.
    ///   - stdinBufferSize: Buffer size for reading from stdin.
    ///   - logger: The logger for the session.
    init(
        socket: Int32,
        input: FileDescriptor = .standardInput,
        output: FileDescriptor = .standardOutput,
        stdinBufferSize: Int = 10 * 1024 * 1024,
        logger: Logger
    ) {
        self.channel = DispatchIO(type: .stream, fileDescriptor: socket, queue: queue) { _ in
            close(socket)
        }
        self.channel.setLimit(lowWater: 1)
        self.input = input
        self.output = output
        self.stdinBufferSize = stdinBufferSize
        self.logger = logger
    }

    /// Sends `hello`, then relays messages until either side closes or the task is cancelled.
    func start(hello: Data) async throws {
        guard !isRunning else { return }
        isRunning = true

        do {
            try await withTaskCancellationHandler {
                try await write(hello)
                try await relay()
            } onCancel: {
                // Closing the channel ends pending reads and writes, which cancellation alone doesn't.
                channel.close(flags: .stop)
            }
        } catch {
            await stop()
            throw error
        }
        await stop()
    }

    private func relay() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [stdinBufferSize] in
                do {
                    try await self.handleStdinToSocket(bufferSize: stdinBufferSize)
                } catch {
                    self.logFailure(of: "Stdin handler", error)
                    throw error
                }
            }

            group.addTask {
                do {
                    try await self.handleSocketToStdout()
                } catch {
                    self.logFailure(of: "Socket handler", error)
                    throw error
                }
            }

            // Wait for either task to finish or fail.
            // Closing the channel ends a pending socket read,
            // and cancellation ends the stdin loop's sleep.
            let firstError: (any Swift.Error)?
            do {
                try await group.next()
                firstError = nil
            } catch {
                firstError = error
            }
            await self.stop()
            group.cancelAll()
            if let firstError {
                throw firstError
            }
        }
    }

    /// Logs why a handler ended. A shutdown ends both of them, which isn't an error.
    private nonisolated func logFailure(of handler: String, _ error: any Swift.Error) {
        if Task.isShuttingDownGracefully {
            logger.info("\(handler) stopped for the shutdown: \(error)")
        } else {
            logger.error("\(handler) failed: \(error)")
        }
    }

    /// Stops the proxy and closes the socket.
    func stop() async {
        isRunning = false
        channel.close(flags: .stop)
    }

    private func write(_ data: Data) async throws {
        let payload = data.withUnsafeBytes { DispatchData(bytes: $0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Swift.Error>) in
            channel.write(offset: 0, data: payload, queue: queue) { done, _, error in
                guard done else { return }
                if error == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: StdioProxyError.connectionClosed)
                }
            }
        }
    }

    private func setNonBlocking(fileDescriptor: FileDescriptor) throws {
        let flags = fcntl(fileDescriptor.rawValue, F_GETFL)
        guard flags >= 0 else {
            throw MCPError.transportError(Errno.badFileDescriptor)
        }
        let result = fcntl(fileDescriptor.rawValue, F_SETFL, flags | O_NONBLOCK)
        guard result >= 0 else {
            throw MCPError.transportError(Errno.badFileDescriptor)
        }
    }

    private func handleStdinToSocket(bufferSize: Int) async throws {
        try setNonBlocking(fileDescriptor: input)

        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var frames = MCPStdinFrames()

        while true {
            guard isRunning else {
                logger.debug("Connection no longer active, stopping stdin handler")
                throw StdioProxyError.connectionClosed
            }

            let bytesRead: Int
            do {
                bytesRead = try buffer.withUnsafeMutableBufferPointer { pointer in
                    try input.read(into: UnsafeMutableRawBufferPointer(pointer))
                }
            } catch let error as Errno where error == .wouldBlock {
                try await Task.sleep(for: .milliseconds(10))
                continue
            }

            if bytesRead == 0 {
                // The MCP client closed stdin. Exit rather than return:
                // a clean return made MCPService reconnect in a tight loop
                // while stdin stayed at EOF.
                logger.debug("EOF reached on stdin, stopping stdin handler")
                throw StdioProxyError.connectionClosed
            }

            hasReadInput = true
            for frame in try frames.append(Data(buffer[0 ..< bytesRead])) {
                try await write(frame)
                logger.debug("Sent \(frame.count) bytes to iMCP")
            }
        }
    }

    private func handleSocketToStdout() async throws {
        // A client that stops reading would otherwise block a write, and with it this actor.
        try setNonBlocking(fileDescriptor: output)

        let chunks = AsyncThrowingStream<DispatchData, Swift.Error> { continuation in
            channel.read(offset: 0, length: Int.max, queue: queue) { done, data, error in
                if let data, !data.isEmpty {
                    continuation.yield(data)
                }
                guard done else { return }
                if error == 0 || error == ECANCELED {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: Errno(rawValue: error))
                }
            }
        }

        do {
            for try await chunk in chunks {
                logger.debug("Received \(chunk.count) bytes from iMCP")
                try await writeToStdout(Data(chunk))
            }
        } catch is Errno {
            // The app reset the connection.
        }

        logger.debug("iMCP closed the connection")
        throw StdioProxyError.connectionClosed
    }

    /// Writes `data` to stdout, and waits while the client hasn't read what the pipe holds.
    ///
    /// Cancellation doesn't end the wait at once, because that would cut a result short.
    private func writeToStdout(_ data: Data) async throws {
        var remaining = data[...]
        while !remaining.isEmpty {
            do {
                let written = try remaining.withUnsafeBytes { try output.write($0) }
                remaining = remaining.dropFirst(written)
            } catch let error as Errno where error == .wouldBlock {
                if Task.isCancelled {
                    let deadline = drainDeadline ?? .now + Self.drainLimit
                    drainDeadline = deadline
                    guard .now < deadline else { throw CancellationError() }
                }
                // A new task doesn't inherit cancellation, which would end the sleep.
                await Task { try? await Task.sleep(for: .milliseconds(1)) }.value
            }
        }
    }
}
