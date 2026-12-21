import Foundation
import XCTest

final class ProcessOutputTests: XCTestCase {
    private func process(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        return process
    }

    /// A pipe holds about 64 KB. The process used to stop there, and the call never returned.
    func testOutputLargerThanAPipeIsReadWhole() async throws {
        let process = process("head -c 200000 /dev/zero; head -c 150000 /dev/zero >&2; exit 3")
        let result = try await process.runReadingOutput()
        XCTAssertEqual(result.output.count, 200_000)
        XCTAssertEqual(result.error.count, 150_000)
        XCTAssertEqual(process.terminationStatus, 3)
    }

    func testAProcessThatCannotStartThrows() async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/nonexistent")
        do {
            _ = try await process.runReadingOutput()
            XCTFail("The process should not start")
        } catch {}
    }
}
