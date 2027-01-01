import Foundation
import XCTest

@MainActor
final class CaptureTests: XCTestCase {
    private let clock = FakeClock()
    private let camera = FakeCamera()
    private let recorder = FakeRecorder()

    func testAPhotoAfterTheLongestDelay() async throws {
        let photo = request(after: .seconds(60))
        await clock.waitForSleepers(2)

        clock.advance(by: .seconds(59))
        await settle()
        XCTAssertEqual(camera.events, ["start"], "The request should still be waiting")

        clock.advance(by: .seconds(1))
        await settle()
        XCTAssertEqual(camera.events, ["start", "shutter"])

        camera.complete?(.success("photo"))
        let value = try await photo.value
        XCTAssertEqual(value, "photo")
        XCTAssertEqual(camera.events, ["start", "shutter", "stop"])
        XCTAssertEqual(clock.sleeperCount, 0, "The timeout should be canceled")
    }

    func testTheTimeoutStartsAfterTheDelay() async {
        let photo = request(after: .seconds(60))
        await clock.waitForSleepers(2)
        clock.advance(by: .seconds(60))
        await settle()

        clock.advance(by: .seconds(9))
        await settle()
        XCTAssertEqual(camera.events, ["start", "shutter"])

        clock.advance(by: .seconds(1))
        await assertThrows(photo) { XCTAssertEqual($0.localizedDescription, "Camera capture timeout") }
        XCTAssertEqual(camera.events, ["start", "shutter", "stop"])

        // A photo that arrives after the timeout changes nothing.
        camera.complete?(.success("photo"))
        await settle()
        XCTAssertEqual(camera.events, ["start", "shutter", "stop"])
    }

    func testCancelingDuringTheDelayNeverTakesAPhoto() async {
        let photo = request(after: .seconds(60))
        await clock.waitForSleepers(2)
        clock.advance(by: .seconds(5))

        photo.cancel()
        await assertThrows(photo) { XCTAssertTrue($0 is CancellationError) }
        await settle()
        XCTAssertEqual(clock.sleeperCount, 0, "The delay and the timeout should be canceled")

        clock.advance(by: .seconds(120))
        await settle()
        XCTAssertEqual(camera.events, ["start", "stop"])
    }

    func testCancelingWhileTheCameraStartsStopsIt() async {
        camera.holdsStart = true
        let photo = request(after: .zero)
        await settle()
        XCTAssertEqual(camera.events, ["start"])

        photo.cancel()
        await assertThrows(photo) { XCTAssertTrue($0 is CancellationError) }
        camera.finishStarting()
        await settle()
        XCTAssertEqual(camera.events, ["start", "stop", "stop"], "The camera should stop after it starts")
    }

    func testARecordingReturnsItsFileAndRemovesIt() async throws {
        let (recording, file) = record(for: .seconds(300))
        await clock.waitForSleepers(1)
        XCTAssertEqual(recorder.events, ["start"])

        clock.advance(by: .seconds(300))
        let data = try await recording.value
        XCTAssertEqual(data, Data("audio".utf8))
        XCTAssertEqual(recorder.events.prefix(2), ["start", "stop"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testCancelingARecordingStopsItAndRemovesItsFile() async throws {
        let (recording, file) = record(for: .seconds(300))
        await clock.waitForSleepers(1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        recording.cancel()
        await settle()
        XCTAssertEqual(recorder.events, ["start", "stop"], "The recorder should stop at once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(clock.sleeperCount, 0)

        clock.advance(by: .seconds(300))
        do {
            _ = try await recording.value
            XCTFail("The recording should be canceled")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    // MARK: - Helpers

    private func record(for duration: Duration) -> (Task<Data, Error>, file: URL) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (clock, recorder) = (clock, recorder)
        let recording = Task {
            try await AudioRecording.record(
                to: file,
                for: duration,
                clock: clock,
                start: {
                    recorder.events.append("start")
                    FileManager.default.createFile(atPath: file.path, contents: Data("audio".utf8))
                },
                stop: { recorder.events.append("stop") }
            )
        }
        return (recording, file)
    }

    private func request(after delay: Duration) -> Task<Value, Error> {
        let (clock, camera) = (clock, camera)
        return Task {
            try await PhotoRequest(clock: clock).photo(
                after: delay,
                start: { await camera.start() },
                stop: { camera.events.append("stop") },
                shutter: { complete in
                    camera.events.append("shutter")
                    camera.complete = complete
                }
            )
        }
    }

    /// Lets the tasks that can run do so. The fake clock never moves on its own.
    private func settle() async {
        for _ in 0 ..< 200 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private func assertThrows(
        _ photo: Task<Value, Error>,
        line: UInt = #line,
        _ check: (Error) -> Void
    ) async {
        do {
            _ = try await photo.value
            XCTFail("The request should fail", line: line)
        } catch {
            check(error)
        }
    }
}

/// A recorder that notes when it starts and stops.
private final class FakeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var events: [String] {
        get { lock.withLock { recorded } }
        set { lock.withLock { recorded = newValue } }
    }
}

/// A camera that records what a request does with it.
@MainActor
private final class FakeCamera {
    var events: [String] = []
    var complete: (@Sendable (Result<Value, Error>) -> Void)?
    var holdsStart = false
    private var starting: CheckedContinuation<Void, Never>?

    func start() async {
        events.append("start")
        if holdsStart { await withCheckedContinuation { starting = $0 } }
    }

    func finishStarting() {
        starting?.resume()
        starting = nil
    }
}

/// A clock that moves only when a test advances it.
private final class FakeClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration = .zero

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let deadline: Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current = Instant()
    private var sleepers: [UUID: Sleeper] = [:]

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }
    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<Void, Error>? = lock.withLock {
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if deadline <= current { return .success(()) }
                    sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            lock.withLock { sleepers.removeValue(forKey: id) }?
                .continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due = lock.withLock {
            current = current.advanced(by: duration)
            let due = sleepers.filter { $0.value.deadline <= current }
            for id in due.keys { sleepers[id] = nil }
            return due.values.sorted { $0.deadline < $1.deadline }
        }
        for sleeper in due { sleeper.continuation.resume() }
    }

    func waitForSleepers(_ count: Int, line: UInt = #line) async {
        for _ in 0 ..< 500 where sleeperCount < count {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(sleeperCount, count, line: line)
    }
}
