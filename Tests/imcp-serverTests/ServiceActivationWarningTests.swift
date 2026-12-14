import XCTest

final class ServiceActivationWarningTests: XCTestCase {
    func testEachLineIsOneFailure() {
        XCTAssertEqual(
            ServiceActivationWarning.failures(in: "Camera access denied\n\nScreen recording access denied\n"),
            ["Camera access denied", "Screen recording access denied"]
        )
    }

    func testCaptureFailuresNameThePermissionAndOpenItsOwnPane() {
        XCTAssertEqual(
            ServiceActivationWarning.subject(of: "Microphone access denied", serviceName: "Capture"),
            "Microphone"
        )
        XCTAssertEqual(
            ServiceActivationWarning.privacyPaneURL(forMessage: "Microphone access denied", serviceName: "Capture"),
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        )
        XCTAssertEqual(
            ServiceActivationWarning.privacyPaneURL(
                forMessage: "Screen recording access denied",
                serviceName: "Capture"
            ),
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        )
    }

    func testAServiceWithAPaneSaysWhereToAllowIMCP() {
        XCTAssertEqual(
            ServiceActivationWarning.fixText(
                error: "Calendar access denied.",
                serviceName: "Calendar",
                retry: "turn Calendar on again"
            ),
            "Calendar access denied. Open System Settings > Privacy & Security, turn on iMCP for Calendar, "
                + "then turn Calendar on again."
        )
    }

    func testAServiceWithoutAPaneOnlySaysToTryAgain() {
        XCTAssertNil(ServiceActivationWarning.privacyPaneURL(for: "Messages"))
        XCTAssertEqual(
            ServiceActivationWarning.fixText(
                error: "No folder was selected",
                serviceName: "Messages",
                retry: "click the Messages icon again"
            ),
            "No folder was selected. Click the Messages icon again to try again."
        )
    }
}
