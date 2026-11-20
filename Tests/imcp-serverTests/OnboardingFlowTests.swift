// Copyright (c) 2025-2026 Oliver Ames. All rights reserved.
// Licensed under the MIT License.

// Adapted from Ping Warden's OnboardingFlowTests.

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
