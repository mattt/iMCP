import Darwin
import Foundation

/// What a process wrote to one of its output streams.
struct ProcessOutput: Sendable, Equatable {
    var data = Data()
    /// Whether `data` is everything that was written, up to the end of the stream.
    var isComplete = true

    /// The output as text, with a note when some of it is missing.
    var message: String {
        let text = String(decoding: data, as: UTF8.self)
        return isComplete ? text : text + " [output incomplete]"
    }
}

/// The process was still running when its time ran out.
struct ProcessTimeoutError: Error {}

extension Process {
    /// How long to keep reading after the process exits.
    ///
    /// What the process itself wrote is already in the pipe by then.
    /// The stream ends only when every child that inherited the pipe has closed it, which can take forever.
    static let drainTime: DispatchTimeInterval = .seconds(1)

    /// How many bytes of each stream to keep. The rest is read, so that the process can go on, and dropped.
    static let outputLimit = 1_048_576

    /// How long a process that was told to terminate can go on before it is killed.
    static let terminationTime: DispatchTimeInterval = .seconds(2)

    /// Runs the process until it exits, and returns what it wrote to standard output and standard error.
    ///
    /// Cancelling the task terminates the process.
    ///
    /// The output is read while the process runs.
    /// A pipe holds about 64 KB, and a process that fills one stops until someone reads it,
    /// so waiting for the exit first would never end.
    func runReadingOutput() async throws -> (output: ProcessOutput, error: ProcessOutput) {
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        standardOutput = outputPipe
        standardError = errorPipe

        let outputReader = PipeReader(outputPipe, limit: Self.outputLimit)
        let errorReader = PipeReader(errorPipe, limit: Self.outputLimit)
        do {
            try await runUntilExit(timeout: nil)
        } catch {
            outputReader.cancel()
            errorReader.cancel()
            throw error
        }

        async let output = outputReader.output(within: Self.drainTime)
        async let error = errorReader.output(within: Self.drainTime)
        return await (output, error)
    }

    /// Runs the process until it exits, discards its standard output, and returns what it wrote to standard error.
    ///
    /// The timeout covers only the process. It stops counting at the exit, before the last of the output is read.
    /// Cancelling the task terminates the process.
    ///
    /// - Throws: `ProcessTimeoutError` if the process is still running after `timeout`, once it has been terminated.
    func runReadingError(timeout: Duration) async throws -> ProcessOutput {
        let errorPipe = Pipe()
        standardOutput = FileHandle.nullDevice
        standardError = errorPipe

        let errorReader = PipeReader(errorPipe, limit: Self.outputLimit)
        do {
            try await runUntilExit(timeout: timeout)
        } catch {
            errorReader.cancel()
            throw error
        }
        return await errorReader.output(within: Self.drainTime)
    }

    /// Runs the process until it exits. Cancelling the task terminates the process.
    ///
    /// - Throws: `CancellationError` if the task was cancelled, once the process has exited or without starting it.
    private func runUntilExit(timeout: Duration?) async throws {
        try Task.checkCancellation()
        let (exits, continuation) = AsyncStream.makeStream(of: Void.self)
        terminationHandler = { _ in continuation.finish() }
        try run()

        // A task of its own, because a cancelled caller still waits for the process to exit.
        let exit = Task { for await _ in exits {} }
        try await withTaskCancellationHandler {
            guard let timeout else { return await exit.value }
            try await wait(for: exit, timeout: timeout)
        } onCancel: {
            terminateOrKill()
        }
        try Task.checkCancellation()
    }

    /// Tells the process to terminate, and kills it if it is still running after `terminationTime`.
    private func terminateOrKill() {
        terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.terminationTime) {
            guard self.isRunning else { return }
            kill(self.processIdentifier, SIGKILL)
        }
    }

    private func wait(for exit: Task<Void, Never>, timeout: Duration) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await exit.value }
            group.addTask {
                try await Task.sleep(for: timeout)
                // The process can exit just as the time runs out.
                guard self.isRunning else { return }
                self.terminateOrKill()
                throw ProcessTimeoutError()
            }
            try await group.next()
            group.cancelAll()
            // Terminating the process also ends the other task, which can finish before this one throws.
            if case .failure(let error as ProcessTimeoutError)? = await group.nextResult() {
                throw error
            }
        }
    }
}

/// Reads a pipe as data arrives, without holding a thread while it waits.
///
/// The mutable state is used only on `queue`.
private final class PipeReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "me.mattt.iMCP.PipeReader", qos: .userInitiated)
    private let source: any DispatchSourceRead
    private let limit: Int
    private var data = Data()
    private var isCutOff = false
    private var result: ProcessOutput?
    private var waiter: CheckedContinuation<ProcessOutput, Never>?

    init(_ pipe: Pipe, limit: Int) {
        self.limit = limit
        let handle = pipe.fileHandleForReading
        source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
        source.setEventHandler { self.read(from: handle.fileDescriptor) }
        source.setCancelHandler { try? handle.close() }
        source.activate()
    }

    /// Returns the output at the end of the stream, or what has arrived when the time runs out.
    func output(within time: DispatchTimeInterval) async -> ProcessOutput {
        await withCheckedContinuation { continuation in
            queue.async {
                if let result = self.result {
                    continuation.resume(returning: result)
                    return
                }
                self.waiter = continuation
                self.queue.asyncAfter(deadline: .now() + time) { self.finish(atEnd: false) }
            }
        }
    }

    func cancel() {
        queue.async { self.finish(atEnd: false) }
    }

    private func read(from descriptor: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count > 0 {
            let kept = min(count, limit - data.count)
            data.append(contentsOf: buffer[..<kept])
            if kept < count { isCutOff = true }
        } else if count == 0 {
            finish(atEnd: true)
        } else if errno != EINTR, errno != EAGAIN {
            finish(atEnd: false)
        }
    }

    private func finish(atEnd: Bool) {
        guard result == nil else { return }
        let output = ProcessOutput(data: data, isComplete: atEnd && !isCutOff)
        result = output
        source.cancel()
        waiter?.resume(returning: output)
        waiter = nil
    }
}
