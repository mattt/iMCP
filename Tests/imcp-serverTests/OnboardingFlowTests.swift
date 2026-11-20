import XCTest

final class OnboardingNavigatorTests: XCTestCase {
    func testFirstRunHasASingleWelcomeThenFourDots() {
        var nav = OnboardingNavigator(mode: .firstRun, progress: OnboardingProgress())
        XCTAssertEqual(nav.step, .welcome)
        XCTAssertEqual(nav.pageSteps, [.services, .connectApps, .iPhone, .done])
        XCTAssertNil(nav.pageIndex, "the Welcome keeps its own layout without dots")
        XCTAssertFalse(nav.canGoBack, "Welcome closes with Not Now")
        nav.advance()
        XCTAssertEqual(nav.step, .services)
        XCTAssertEqual(nav.pageIndex, 0)
        XCTAssertTrue(nav.canGoBack)
    }

    func testContinueWalksTheStepsInOrder() {
        var nav = OnboardingNavigator(mode: .firstRun, progress: OnboardingProgress())
        var seen: [OnboardingStep] = [nav.step]
        for _ in 0 ..< 4 {
            nav.advance()
            seen.append(nav.step)
        }
        XCTAssertEqual(seen, [.welcome, .services, .connectApps, .iPhone, .done])
        nav.advance()
        XCTAssertEqual(nav.step, .done, "Done is the end")
    }

    func testBackRetracesTheScreensShown() {
        var nav = OnboardingNavigator(mode: .firstRun, progress: OnboardingProgress())
        nav.advance()
        nav.advance()
        nav.advance()
        XCTAssertEqual(nav.step, .iPhone)
        nav.goBack()
        XCTAssertEqual(nav.step, .connectApps)
        nav.goBack()
        XCTAssertEqual(nav.step, .services)
        nav.goBack()
        XCTAssertEqual(nav.step, .welcome)
        XCTAssertFalse(nav.canGoBack)
    }

    func testFinishSetupResumesAtTheFirstIncompleteStep() {
        var progress = OnboardingProgress()
        XCTAssertEqual(OnboardingNavigator(mode: .finishSetup, progress: progress).step, .services)
        progress.hasServices = true
        let nav = OnboardingNavigator(mode: .finishSetup, progress: progress)
        XCTAssertEqual(nav.step, .connectApps)
        XCTAssertFalse(nav.canGoBack, "Set Up iMCP does not replay the welcome")
        XCTAssertEqual(nav.pageSteps, [.connectApps, .iPhone, .done])
        XCTAssertEqual(nav.pageIndex, 0)
    }

    func testFinishSetupWithEverythingDoneOpensOnDone() {
        let all = OnboardingProgress(
            hasServices: true,
            hasConnectedApp: true,
            hasPairedDevice: true
        )
        let nav = OnboardingNavigator(mode: .finishSetup, progress: all)
        XCTAssertEqual(nav.step, .done)
        XCTAssertEqual(nav.pageSteps, [.done])
        XCTAssertFalse(nav.canGoBack)
    }

    func testSkippedStepIsNotRevisitedByGoingBack() {
        var nav = OnboardingNavigator(mode: .firstRun, progress: OnboardingProgress())
        nav.advance()
        nav.advance()
        nav.advance()
        XCTAssertEqual(nav.step, .iPhone)
        XCTAssertTrue(nav.step.isOptional)
        nav.show(.done)
        XCTAssertEqual(nav.step, .done)
        XCTAssertFalse(nav.canGoBack, "Done ends the flow, as in Ping Warden")
    }

    func testOnlyIPhoneIsOptional() {
        XCTAssertEqual(OnboardingStep.allCases.filter(\.isOptional), [.iPhone])
    }
}

final class AppConnectionStateTests: XCTestCase {
    func testARowShowsConnectedOnlyAfterItsAppConnects() {
        XCTAssertEqual(AppConnectionState(isConfigured: false, hasConnected: false), .notSetUp)
        XCTAssertEqual(AppConnectionState(isConfigured: true, hasConnected: false), .setUp)
        XCTAssertEqual(AppConnectionState(isConfigured: true, hasConnected: true), .connected)
        XCTAssertEqual(
            AppConnectionState(isConfigured: false, hasConnected: true),
            .connected,
            "an app that someone set up by hand still connects"
        )
    }

    func testReportedNamesMatchTheAppsOnThisMac() {
        XCTAssertEqual(AppConnectionState.app(reportedName: "Claude Desktop"), .claudeDesktop)
        XCTAssertEqual(AppConnectionState.app(reportedName: "claude-ai"), .claudeDesktop)
        XCTAssertEqual(AppConnectionState.app(reportedName: "Claude Code"), .claudeCode)
        XCTAssertEqual(AppConnectionState.app(reportedName: "claude-code"), .claudeCode)
        XCTAssertNil(AppConnectionState.app(reportedName: "Gemini CLI"), "Gemini has no row on this Mac")
        XCTAssertNil(AppConnectionState.app(reportedName: "Some Other Tool"))
    }

    func testClaudeCodeConnectingDoesNotMarkClaudeDesktop() {
        let names = ["Claude Code"]
        XCTAssertTrue(AppConnectionState.hasConnected(.claudeCode, names: names))
        XCTAssertFalse(AppConnectionState.hasConnected(.claudeDesktop, names: names))
        XCTAssertFalse(AppConnectionState.hasConnected(.claudeDesktop, names: []))
    }
}

final class OnboardingSuggestionsTests: XCTestCase {
    func testLocationGetsTheSamplePromptWithWeatherOnlyWhenItIsOn() {
        XCTAssertEqual(OnboardingSuggestions.prompt(servicesOn: ["Location", "Maps"]), "Where am I right now?")
        XCTAssertEqual(
            OnboardingSuggestions.prompt(servicesOn: ["Location", "Weather"]),
            "Where am I right now, and what's the weather there?"
        )
    }

    func testWithoutLocationThePromptFitsAServiceThatIsOn() {
        XCTAssertEqual(
            OnboardingSuggestions.prompt(servicesOn: ["Calendar", "Reminders", "Maps"]),
            "What's on my calendar today?"
        )
        XCTAssertEqual(
            OnboardingSuggestions.prompt(servicesOn: ["Reminders"]),
            "Which of my reminders are due this week?"
        )
        XCTAssertEqual(
            OnboardingSuggestions.prompt(servicesOn: ["Maps", "Utilities"]),
            "How long does it take to drive from Boston to New York?"
        )
        XCTAssertNil(OnboardingSuggestions.prompt(servicesOn: ["Utilities", "Music"]))
    }

    func testAnExampleShowsOnlyWhenEveryServiceItNamesIsOn() {
        XCTAssertEqual(OnboardingSuggestions.examples(servicesOn: []), [])
        XCTAssertEqual(
            OnboardingSuggestions.examples(servicesOn: ["Contacts", "Calendar", "Mail"]).map(\.prompt),
            ["Find Maya's number and open an email draft about Friday."]
        )
        XCTAssertEqual(
            OnboardingSuggestions.examples(servicesOn: ["Calendar", "Location", "Maps", "Mail", "Messages", "Notes"])
                .count,
            0,
            "the first needs Weather, the second Contacts, and the third Reminders"
        )
        let all: Set<String> = [
            "Calendar", "Contacts", "Location", "Mail", "Maps", "Messages", "Notes", "Reminders", "Weather",
        ]
        XCTAssertEqual(OnboardingSuggestions.examples(servicesOn: all), OnboardingSuggestions.examples)
    }
}
