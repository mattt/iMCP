import Foundation
import XCTest

final class ProcessOutputTests: XCTestCase {
    private func process(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        return process
    }

    /// Fails when the operation takes longer than the deadline, even if it never returns.
    private func withDeadline<T: Sendable>(
        _ seconds: TimeInterval = 10,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let finished = expectation(description: "The operation finishes")
        let task = Task {
            defer { finished.fulfill() }
            return try await operation()
        }
        guard await XCTWaiter().fulfillment(of: [finished], timeout: seconds) == .completed else {
            throw DeadlineError()
        }
        return try await task.value
    }

    private struct DeadlineError: Error {}

    /// A pipe holds about 64 KB. The process used to stop there, and the call never returned.
    func testOutputLargerThanAPipeIsReadWhole() async throws {
        let process = process("head -c 200000 /dev/zero; head -c 150000 /dev/zero >&2; exit 3")
        let result = try await withDeadline { try await process.runReadingOutput() }
        XCTAssertEqual(result.output.data.count, 200_000)
        XCTAssertTrue(result.output.isComplete)
        XCTAssertEqual(result.error.data.count, 150_000)
        XCTAssertTrue(result.error.isComplete)
        XCTAssertEqual(process.terminationStatus, 3)
    }

    func testOutputOverTheLimitIsReadButNotKept() async throws {
        let limit = Process.outputLimit
        let process = process("head -c \(limit) /dev/zero; head -c \(limit + 200_000) /dev/zero >&2; exit 3")
        let result = try await withDeadline { try await process.runReadingOutput() }
        XCTAssertEqual(result.output.data.count, limit)
        XCTAssertTrue(result.output.isComplete)
        XCTAssertEqual(result.error.data.count, limit)
        XCTAssertFalse(result.error.isComplete)
        XCTAssertEqual(process.terminationStatus, 3)
    }

    func testAProcessThatCannotStartThrows() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/nonexistent")
        do {
            _ = try await withDeadline { try await process.runReadingOutput() }
            XCTFail("The process should not start")
        } catch is DeadlineError {
            throw DeadlineError()
        } catch {}
    }

    /// The child keeps the pipe open after the process exits.
    func testAChildThatHoldsStandardOutputLeavesItIncomplete() async throws {
        let process = process("sleep 20 2>/dev/null & echo listed; echo warned >&2; exit 0")
        let result = try await withDeadline { try await process.runReadingOutput() }
        XCTAssertEqual(result.output, ProcessOutput(data: Data("listed\n".utf8), isComplete: false))
        XCTAssertEqual(result.error, ProcessOutput(data: Data("warned\n".utf8), isComplete: true))
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testAChildThatHoldsStandardErrorLeavesItIncomplete() async throws {
        let process = process("sleep 20 >/dev/null & echo listed; echo warned >&2; exit 0")
        let result = try await withDeadline { try await process.runReadingOutput() }
        XCTAssertEqual(result.output, ProcessOutput(data: Data("listed\n".utf8), isComplete: true))
        XCTAssertEqual(result.error, ProcessOutput(data: Data("warned\n".utf8), isComplete: false))
        XCTAssertEqual(result.error.message, "warned\n [output incomplete]")
    }

    /// The process used to be reported as timed out, although it had finished.
    func testTheTimeoutIgnoresAChildThatHoldsStandardOutput() async throws {
        let process = process("sleep 20 2>/dev/null & echo dropped; echo warned >&2; exit 0")
        let error = try await withDeadline { try await process.runReadingError(timeout: .milliseconds(500)) }
        XCTAssertEqual(error, ProcessOutput(data: Data("warned\n".utf8), isComplete: true))
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testTheTimeoutIgnoresAChildThatHoldsStandardError() async throws {
        let process = process("sleep 20 >/dev/null & echo warned >&2; exit 4")
        let error = try await withDeadline { try await process.runReadingError(timeout: .milliseconds(500)) }
        XCTAssertEqual(error, ProcessOutput(data: Data("warned\n".utf8), isComplete: false))
        XCTAssertEqual(process.terminationStatus, 4)
    }

    func testAProcessThatRunsTooLongTimesOut() async throws {
        let process = process("exec sleep 20")
        do {
            _ = try await withDeadline { try await process.runReadingError(timeout: .milliseconds(200)) }
            XCTFail("The process should time out")
        } catch is ProcessTimeoutError {
            XCTAssertFalse(process.isRunning)
        }
    }

    /// The process used to run on without its time limit, and the call waited for it.
    func testCancellingEndsAProcessWithATimeout() async throws {
        try await assertCancellingEndsTheProcess { _ = try await $0.runReadingError(timeout: .seconds(60)) }
    }

    func testCancellingEndsAProcessWithoutATimeout() async throws {
        try await assertCancellingEndsTheProcess { _ = try await $0.runReadingOutput() }
    }

    func testCancellingKillsAProcessThatIgnoresTermination() async throws {
        let ready = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: ready) }
        let process = process(
            "trap '' TERM; : > '\(ready.path)'; for i in $(seq 200); do sleep 0.1; done"
        )
        let call = Task { try await process.runReadingOutput() }
        for _ in 0 ..< 500 where !FileManager.default.fileExists(atPath: ready.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        call.cancel()
        do {
            _ = try await withDeadline { try await call.value }
            XCTFail("The call should be cancelled")
        } catch is CancellationError {
            XCTAssertEqual(process.terminationStatus, SIGKILL)
        }
    }

    func testACancelledCallDoesNotStartAProcess() async throws {
        let process = process("exec sleep 20")
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await process.runReadingOutput()
        }
        do {
            try await withDeadline { try await call.value }
            XCTFail("The call should be cancelled")
        } catch is CancellationError {
            XCTAssertEqual(process.processIdentifier, 0, "The process started")
        }
    }

    private func assertCancellingEndsTheProcess(
        line: UInt = #line,
        _ run: @escaping @Sendable (Process) async throws -> Void
    ) async throws {
        let process = process("exec sleep 20")
        let call = Task { try await run(process) }
        for _ in 0 ..< 500 where !process.isRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(process.isRunning, "The process didn't start", line: line)
        call.cancel()
        do {
            try await withDeadline { try await call.value }
            XCTFail("The call should be cancelled", line: line)
        } catch is CancellationError {
            XCTAssertFalse(process.isRunning, line: line)
            XCTAssertEqual(process.terminationReason, .uncaughtSignal, line: line)
        }
    }
}
