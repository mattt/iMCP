import ArgumentParser
import XCTest

final class RootCommandTests: XCTestCase {
    func testOnlyTheNameImcpServerSelectsTheProxy() {
        XCTAssertTrue(Invocation.isProxy(arguments: ["imcp-server"]))
        XCTAssertTrue(Invocation.isProxy(arguments: ["/Applications/iMCP.app/Contents/MacOS/imcp-server", "--help"]))
        // A disk that ignores case starts the tool by any spelling of its name.
        XCTAssertTrue(Invocation.isProxy(arguments: ["/Applications/iMCP.app/Contents/MacOS/iMCP-server"]))
        XCTAssertFalse(Invocation.isProxy(arguments: ["/Applications/iMCP.app/Contents/Helpers/imcp"]))
        XCTAssertFalse(Invocation.isProxy(arguments: ["imcp", "imcp-server"]))
        XCTAssertFalse(Invocation.isProxy(arguments: ["imcp-server-2"]))
        XCTAssertFalse(Invocation.isProxy(arguments: []))
    }

    func testMCPSubcommandParses() throws {
        XCTAssertTrue(try Root.parseAsRoot(["mcp"]) is MCPCommand)
    }

    func testCommandsAcceptNoAbbreviation() {
        XCTAssertThrowsError(try Root.parseAsRoot(["mc"]))
        XCTAssertThrowsError(try Root.parseAsRoot(["--vers"]))
    }

    func testVersionSaysBeta() {
        XCTAssertEqual(ToolVersion.description(appVersion: "1.10.0"), "imcp 1.10.0 (beta)")
        XCTAssertEqual(ToolVersion.description(appVersion: nil), "imcp (unknown version) (beta)")
    }

    func testVersionComesFromTheAppBundleThroughTheLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("iMCP.app/Contents")
        let helpers = contents.appendingPathComponent("Helpers")
        let macOS = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try Data().write(to: helpers.appendingPathComponent("imcp"))
        try FileManager.default.createSymbolicLink(
            atPath: macOS.appendingPathComponent("imcp-server").path,
            withDestinationPath: "../Helpers/imcp"
        )
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleShortVersionString": "9.8.7"],
            format: .xml,
            options: 0
        )
        try plist.write(to: contents.appendingPathComponent("Info.plist"))

        XCTAssertEqual(ToolVersion.appVersion(executable: helpers.appendingPathComponent("imcp")), "9.8.7")
        XCTAssertEqual(ToolVersion.appVersion(executable: macOS.appendingPathComponent("imcp-server")), "9.8.7")
        XCTAssertNil(ToolVersion.appVersion(executable: root.appendingPathComponent("imcp")))
        XCTAssertNil(ToolVersion.appVersion(executable: nil))
    }
}
