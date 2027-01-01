import ArgumentParser

/// Reads the value of a flag that sets how many results to get.
enum PositiveNumber {
    /// Refuses zero and negative numbers, which some tools can't take.
    @Sendable static func parse(_ text: String) throws -> Int {
        guard let number = Int(text), number >= 1 else {
            throw ValidationError("Give a whole number that is 1 or more.")
        }
        return number
    }
}
