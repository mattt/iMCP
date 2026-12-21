import Foundation
import XCTest

final class RunningCallsTests: XCTestCase {
    func testQuittingWithNoCallsNeedsNoWaitAndRefusesNewOnes() {
        let calls = RunningCalls()
        XCTAssertTrue(calls.begin())
        calls.end()
        XCTAssertTrue(calls.startQuitting())
        XCTAssertFalse(calls.begin())
        XCTAssertEqual(calls.count, 0)
    }

    func testQuittingWaitsForARunningCall() async {
        let calls = RunningCalls()
        XCTAssertTrue(calls.begin())
        XCTAssertFalse(calls.startQuitting())
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            calls.end()
        }
        let finished = await calls.finish(within: .seconds(10), answerTime: .zero)
        XCTAssertTrue(finished)
        XCTAssertEqual(calls.count, 0)
    }

    func testQuittingStopsWaitingAtTheLimit() async {
        let calls = RunningCalls()
        XCTAssertTrue(calls.begin())
        let finished = await calls.finish(within: .milliseconds(200), answerTime: .zero)
        XCTAssertFalse(finished)
    }
}
