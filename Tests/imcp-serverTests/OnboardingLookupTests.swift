import Foundation
import XCTest

final class OnboardingLookupTests: XCTestCase {
    func testFastResultWins() async {
        let value = await OnboardingLookup.result(within: .seconds(5)) { "here" }
        XCTAssertEqual(value, "here")
    }

    func testErrorGivesNil() async {
        let value: String? = await OnboardingLookup.result(within: .seconds(5)) {
            throw CancellationError()
        }
        XCTAssertNil(value)
    }

    func testDeadlineEndsLookupThatIgnoresCancellation() async {
        let start = ContinuousClock.now
        let value: String? = await OnboardingLookup.result(within: .milliseconds(50)) {
            // Wait one second without checking for cancellation.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { continuation.resume() }
            }
            return "late result"
        }
        XCTAssertNil(value)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
    }

    func testDeadlineCancelsLookup() async {
        let cancelled = expectation(description: "The lookup sees cancellation")
        let value: String? = await OnboardingLookup.result(within: .milliseconds(50)) {
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                cancelled.fulfill()
            }
            return "late result"
        }
        XCTAssertNil(value)
        await fulfillment(of: [cancelled], timeout: 2)
    }

    func testCallerCancellationEndsLookup() async {
        let task = Task {
            await OnboardingLookup.result(within: .seconds(10)) {
                try await Task.sleep(for: .seconds(10))
                return "late result"
            }
        }
        try? await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        task.cancel()
        let value = await task.value
        XCTAssertNil(value)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
    }
}
