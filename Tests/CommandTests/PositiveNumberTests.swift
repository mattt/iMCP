import XCTest

final class PositiveNumberTests: XCTestCase {
    /// The arguments that each command with a limit needs before the limit.
    private static let commands: [(arguments: [String], flag: String)] = [
        (["contacts", "list"], "--limit"),
        (["contacts", "search", "--name", "Jane"], "--limit"),
        (["files", "list", "/tmp"], "--limit"),
        (["files", "search", "/tmp", "--name", "a"], "--limit"),
        (["mail", "search"], "--limit"),
        (["maps", "explore", "cafe", "--latitude", "45.5", "--longitude", "-122.6"], "--limit"),
        (["maps", "search", "coffee"], "--limit"),
        (["messages", "list"], "--limit"),
        (["messages", "chats", "list"], "--limit"),
        (["music", "search", "Jazz"], "--limit"),
        (["music", "library", "list"], "--limit"),
        (["music", "playlists", "view", "1"], "--limit"),
        (["notes", "list"], "--limit"),
        (["phone", "calls", "list"], "--limit"),
        (["photos", "list"], "--limit"),
        (["photos", "albums", "list"], "--limit"),
        (["photos", "pick"], "--limit"),
        (["reminders", "search", "milk"], "--limit"),
        (["voice-memos", "list"], "--limit"),
        (["voicemail", "list"], "--limit"),
        (["weather", "daily", "--latitude", "45.5", "--longitude", "-122.6"], "--days"),
        (["weather", "hourly", "--latitude", "45.5", "--longitude", "-122.6"], "--hours"),
        (["weather", "minute", "--latitude", "45.5", "--longitude", "-122.6"], "--minutes"),
    ]

    func testEveryLimitIsAtLeastOne() {
        for (arguments, flag) in Self.commands {
            XCTAssertNoThrow(try Root.parseAsRoot(arguments + ["\(flag)=1"]), "\(arguments)")
            for value in ["0", "-1", "many"] {
                XCTAssertThrowsError(try Root.parseAsRoot(arguments + ["\(flag)=\(value)"]), "\(arguments)") {
                    XCTAssertTrue(Root.message(for: $0).contains("1 or more"), Root.message(for: $0))
                }
            }
        }
    }
}
