import Foundation

extension Process {
    /// Runs the process until it exits, and returns what it wrote to standard output and standard error.
    ///
    /// The output is read while the process runs.
    /// A pipe holds about 64 KB, and a process that fills one stops until someone reads it,
    /// so waiting for the exit first would never end.
    func runReadingOutput() async throws -> (output: Data, error: Data) {
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        standardOutput = outputPipe
        standardError = errorPipe

        async let output = outputPipe.fileHandleForReading.readToEndInBackground()
        async let error = errorPipe.fileHandleForReading.readToEndInBackground()

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                terminationHandler = { _ in continuation.resume() }
                do {
                    try run()
                } catch {
                    terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } catch {
            // Nothing will write to the pipes, so close them to end the reads.
            try? outputPipe.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()
            throw error
        }
        return await (output, error)
    }
}

extension FileHandle {
    /// Reads to the end on a dispatch queue, because the read blocks its thread.
    fileprivate func readToEndInBackground() async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: (try? self.readToEnd()) ?? Data())
            }
        }
    }
}
