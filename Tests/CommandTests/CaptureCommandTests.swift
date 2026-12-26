import ArgumentParser
import Foundation
import MCP
import XCTest

/// The Capture service isn't part of the test target, so these tests name its schema themselves.
final class CaptureCommandTests: XCTestCase {
    func testPhoto() throws {
        XCTAssertEqual(try parsedCall("capture", "photo"), ToolCall(tool: "capture_take_picture"))
        XCTAssertEqual(
            try parsedCall(
                "capture",
                "photo",
                "--format",
                "png",
                "--quality",
                "0.5",
                "--preset",
                "hd4K3840x2160",
                "--device",
                "desk-view",
                "--position",
                "front",
                "--flash",
                "off",
                "--no-auto-exposure",
                "--no-auto-focus",
                "--auto-white-balance",
                "--delay",
                "5",
                "-o",
                "photo.png"
            ),
            ToolCall(
                tool: "capture_take_picture",
                arguments: [
                    "format": "png", "quality": .double(0.5), "preset": "hd4K3840x2160", "device": "desk-view",
                    "position": "front", "flash": "off", "autoExposure": false, "autoFocus": false,
                    "autoWhiteBalance": true, "delay": .double(5),
                ]
            )
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["capture", "photo", "--device", "webcam"]))
    }

    func testAudio() throws {
        XCTAssertEqual(try parsedCall("capture", "audio"), ToolCall(tool: "capture_record_audio"))
        XCTAssertEqual(
            try parsedCall("capture", "audio", "--format", "caf", "--duration", "30", "--quality", "high"),
            ToolCall(
                tool: "capture_record_audio",
                arguments: ["format": "caf", "duration": .double(30), "quality": "high"]
            )
        )
        // The tool records for as long as it is told to.
        for duration in ["0", "300.5", "3000", "nan"] {
            XCTAssertThrowsError(try Root.parseAsRoot(["capture", "audio", "--duration", duration]), duration)
        }
    }

    func testScreenshot() throws {
        XCTAssertEqual(try parsedCall("capture", "screenshot"), ToolCall(tool: "capture_take_screenshot"))
        XCTAssertEqual(
            try parsedCall(
                "capture",
                "screenshot",
                "--display-id",
                "2",
                "--format",
                "jpeg",
                "--quality",
                "max",
                "--no-includes-cursor"
            ),
            ToolCall(
                tool: "capture_take_screenshot",
                arguments: ["displayId": 2, "format": "jpeg", "quality": "max", "includesCursor": false]
            )
        )
        XCTAssertEqual(
            try parsedCall("capture", "screenshot", "--content-type", "window", "--window-id", "12"),
            ToolCall(tool: "capture_take_screenshot", arguments: ["contentType": "window", "windowId": 12])
        )
        XCTAssertEqual(
            try parsedCall("capture", "screenshot", "--content-type", "application", "--bundle-id", "a.b"),
            ToolCall(tool: "capture_take_screenshot", arguments: ["contentType": "application", "bundleId": "a.b"])
        )
    }

    /// The tool captures the whole display when an identifier doesn't fit the content type.
    func testScreenshotRefusesAnIdentifierThatTheToolIgnores() {
        for arguments in [
            ["--window-id", "12"], ["--bundle-id", "a.b"], ["--content-type", "window"],
            ["--content-type", "application"], ["--content-type", "window", "--window-id", "1", "--display-id", "2"],
            ["--content-type", "application", "--window-id", "1"],
        ] {
            XCTAssertThrowsError(try Root.parseAsRoot(["capture", "screenshot"] + arguments), "\(arguments)") {
                XCTAssertEqual(Root.exitCode(for: $0).rawValue, 64)
            }
        }
    }

    func testFilesHaveNoJSON() {
        for command in ["photo", "audio", "screenshot"] {
            XCTAssertThrowsError(try Root.parseAsRoot(["capture", command, "--json"]), command)
        }
    }

    func testHelpSaysWhatEachCommandUses() {
        let device = [
            "photo": "uses the camera", "audio": "uses the microphone", "screenshot": "what is on the screen",
        ]
        for entry in CommandTable.entries(in: CaptureCommand.self) {
            let discussion = entry.command.configuration.discussion
            XCTAssertTrue(discussion.contains(device[entry.path[0]] ?? "?"), entry.path[0])
            XCTAssertTrue(discussion.contains("shows a window"), entry.path[0])
        }
    }
}
