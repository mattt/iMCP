import Foundation
import MCP

/// One request for a photo, which waits for a delay before it uses the camera.
///
/// The request ends once: with the photo, with an error, at the timeout, or when its task is canceled.
/// Its end cancels the wait and stops the camera, so a request that has ended never takes a photo.
@MainActor
final class PhotoRequest<C: Clock> where C.Duration == Duration {
    /// How long the camera has to start and take the photo, in addition to the delay.
    static var captureTimeout: Duration { .seconds(10) }

    private let clock: C
    private var continuation: CheckedContinuation<Value, Error>?
    private var stop: (@MainActor () -> Void)?
    private var captureTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    nonisolated init(clock: C) {
        self.clock = clock
    }

    private var isActive: Bool { continuation != nil }

    /// Takes a photo. Call this method once for each request.
    ///
    /// - Parameters:
    ///   - delay: The time from when the camera starts until the photo.
    ///   - start: Starts the camera. This can block, so it runs off the main actor.
    ///   - stop: Stops the camera. This must be safe to call more than once.
    ///   - shutter: Takes the photo, and gives the result to its argument.
    func photo(
        after delay: Duration,
        start: @escaping @Sendable () async -> Void,
        stop: @escaping @MainActor () -> Void,
        shutter: @escaping @MainActor (@escaping @Sendable (Result<Value, Error>) -> Void) -> Void
    ) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                self.stop = stop

                timeoutTask = Task {
                    do { try await clock.sleep(for: delay + Self.captureTimeout) } catch { return }
                    finish(
                        .failure(
                            NSError(
                                domain: "CaptureServiceError",
                                code: 9,
                                userInfo: [NSLocalizedDescriptionKey: "Camera capture timeout"]
                            )
                        )
                    )
                }

                captureTask = Task {
                    guard isActive else { return }
                    await start()
                    // The request can end while the camera starts, before there is a camera to stop.
                    guard isActive else { return stop() }

                    do {
                        try await clock.sleep(for: delay)
                    } catch {
                        return finish(.failure(error))
                    }
                    guard isActive else { return }
                    shutter { result in
                        Task { @MainActor in self.finish(result) }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        captureTask?.cancel()
        timeoutTask?.cancel()
        stop?()
        stop = nil
        continuation.resume(with: result)
    }
}

/// One audio recording, which lasts for a time and then returns what is in its file.
enum AudioRecording {
    /// Records into `file`, and returns its contents.
    ///
    /// The recorder stops and the file is removed however the call ends,
    /// so a cancelled call doesn't go on listening or leave audio on the disk.
    ///
    /// - Parameters:
    ///   - file: Where the recorder writes.
    ///   - duration: How long to wait before the recorder stops.
    ///   - start: Starts the recorder.
    ///   - stop: Stops the recorder. This must be safe to call more than once.
    static func record(
        to file: URL,
        for duration: Duration,
        clock: some Clock<Duration>,
        start: () -> Void,
        stop: () -> Void
    ) async throws -> Data {
        defer {
            stop()
            try? FileManager.default.removeItem(at: file)
        }
        try Task.checkCancellation()
        start()
        try await clock.sleep(for: duration)
        // The recorder completes its file when it stops.
        stop()
        return try Data(contentsOf: file)
    }
}
