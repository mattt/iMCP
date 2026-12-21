import Foundation
import OSLog

/// Counts the tool calls that are running, so that quitting can let them finish.
final class RunningCalls: Sendable {
    static let shared = RunningCalls()
    static let refusal = "iMCP is quitting or updating, so nothing was run. Try again in about a minute."

    private struct State {
        var count = 0
        var isQuitting = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var count: Int { state.withLock { $0.count } }

    /// Counts a call that starts now. Returns false, and counts nothing, once iMCP is quitting.
    func begin() -> Bool {
        state.withLock {
            guard !$0.isQuitting else { return false }
            $0.count += 1
            return true
        }
    }

    func end() {
        state.withLock { $0.count -= 1 }
    }

    /// Refuses calls from now on, and returns whether none are running.
    func startQuitting() -> Bool {
        state.withLock {
            $0.isQuitting = true
            return $0.count == 0
        }
    }

    /// Returns after the running calls finish, or after `limit`.
    ///
    /// - Parameters:
    ///   - limit: The longest time to wait for the calls.
    ///   - answerTime: How long to wait after the last call finishes, so that its answer reaches the client.
    /// - Returns: Whether every call finished.
    func finish(within limit: Duration, answerTime: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while count > 0 {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: answerTime)
        return true
    }
}
