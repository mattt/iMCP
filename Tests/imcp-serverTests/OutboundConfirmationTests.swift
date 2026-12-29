import Foundation
import XCTest

final class OutboundConfirmationTests: XCTestCase {
    // MARK: - What the person sees

    func testDetailsAreShownOnOneShortenedLineEach() {
        let request = OutboundConfirmationRequest(
            action: "Send Message",
            clientName: "Evil\nTo: +1555\u{202E}",
            details: [.init(label: "To", value: "a\nb\tc " + String(repeating: "x", count: 700))],
            body: "line one\nline two"
        )
        XCTAssertEqual(request.clientName, "Evil To: +1555")
        XCTAssertFalse(request.details[0].value.contains("\n"))
        XCTAssertTrue(request.details[0].value.hasPrefix("a b c x"))
        XCTAssertEqual(request.details[0].value.count, 600)
        XCTAssertTrue(request.details[0].value.hasSuffix("…"))
        XCTAssertEqual(request.body, "line one\nline two", "the body is shown as it will be sent")
    }

    func testAnEmptyClientNameIsLeftOut() {
        XCTAssertNil(OutboundConfirmationRequest(action: "Send", clientName: " \n", details: []).clientName)
        XCTAssertNil(OutboundConfirmationRequest(action: "Send", clientName: nil, details: []).clientName)
    }

    func testRunningAShortcutNamesItAndShowsItsInputAsItIs() {
        let input = "line one\n\tline  two\u{7}"
        let request = ShortcutRunConfirmation.request(name: "Unlock Front Door", input: input, clientName: "Claude")
        XCTAssertEqual(request.action, "Run Shortcut")
        XCTAssertEqual(request.clientName, "Claude")
        XCTAssertEqual(request.details.map(\.label), ["Shortcut", "Input"])
        XCTAssertEqual(request.details.map(\.value), ["Unlock Front Door", "\(input.count) characters, shown below"])
        XCTAssertEqual(request.body, input, "the input is shown as the shortcut receives it")
    }

    func testALongShortcutInputSaysThatItIsCutOff() {
        let length = ShortcutRunConfirmation.inputLength
        let input = String(repeating: "x", count: length + 1)
        let request = ShortcutRunConfirmation.request(name: "Morning", input: input, clientName: nil)
        XCTAssertEqual(
            request.details[1].value,
            "\(length + 1) characters; only the first \(length) are shown below"
        )
        XCTAssertEqual(request.body, String(repeating: "x", count: length))
    }

    func testAnEmptyShortcutInputIsToldApartFromNoInput() {
        let none = ShortcutRunConfirmation.request(name: "Morning", input: nil, clientName: nil)
        let empty = ShortcutRunConfirmation.request(name: "Morning", input: "", clientName: nil)
        XCTAssertEqual(none.details.map(\.value), ["Morning", "None"])
        XCTAssertEqual(empty.details.map(\.value), ["Morning", "Empty text"])
        XCTAssertNil(none.body)
        XCTAssertNil(empty.body)
    }

    /// Approves after running `whileOpen`, as if the person did something while the window was open.
    private struct ApproveAfter: OutboundConfirming {
        let whileOpen: @Sendable () -> Void
        func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer {
            whileOpen()
            return .approved
        }
    }

    func testAShortcutDoesNotRunWhenWritesAreTurnedOffWhileTheWindowIsOpen() async {
        let writes = WritesSwitch()
        let counter = OSAllocatedCounter()
        do {
            try await ShortcutRunConfirmation.approve(
                ShortcutRunConfirmation.request(name: "Morning", input: nil, clientName: nil),
                confirmer: ApproveAfter { writes.isOn = false },
                areWritesEnabled: { writes.isOn }
            ) { counter.increment() }
            XCTFail("an approved shortcut ran after writes were turned off")
        } catch {
            XCTAssertEqual(error as? WritesDisabledError, WritesDisabledError(tool: "shortcuts_run"))
        }
        XCTAssertEqual(counter.value, 0)
    }

    func testAShortcutRunsWhenWritesStayOn() async throws {
        let writes = WritesSwitch()
        let counter = OSAllocatedCounter()
        try await ShortcutRunConfirmation.approve(
            ShortcutRunConfirmation.request(name: "Morning", input: nil, clientName: nil),
            confirmer: ApproveAfter {},
            areWritesEnabled: { writes.isOn }
        ) { counter.increment() }
        XCTAssertEqual(counter.value, 1)
    }

    // MARK: - Asking

    /// A window that answers when the test says so.
    @MainActor
    private final class FakeWindow {
        var answer: (@MainActor (OutboundConfirmationAnswer) -> Void)?
        private(set) var shown = 0
        private(set) var dismissed = 0

        func present(_ onAnswer: @escaping @MainActor (OutboundConfirmationAnswer) -> Void) -> @MainActor () -> Void {
            shown += 1
            answer = onAnswer
            return { self.dismissed += 1 }
        }
    }

    @MainActor
    func testApprovingAnswersApprovedAndDismissesTheWindow() async {
        let window = FakeWindow()
        let gate = OutboundConfirmation.Gate()
        let task = Task { @MainActor in
            await OutboundConfirmation.ask(timeout: .seconds(5), gate: gate, present: window.present)
        }
        await settle(until: { window.answer != nil })
        window.answer?(.approved)
        let result = await task.value
        XCTAssertEqual(result, .approved)
        XCTAssertEqual(window.dismissed, 1)
        XCTAssertFalse(gate.isOpen)
    }

    @MainActor
    func testDecliningAnswersDeclined() async {
        let window = FakeWindow()
        let gate = OutboundConfirmation.Gate()
        let task = Task { @MainActor in
            await OutboundConfirmation.ask(timeout: .seconds(5), gate: gate, present: window.present)
        }
        await settle(until: { window.answer != nil })
        window.answer?(.declined)
        let result = await task.value
        XCTAssertEqual(result, .declined)
    }

    @MainActor
    func testUnansweredConfirmationTimesOutWithoutApproval() async {
        let window = FakeWindow()
        let gate = OutboundConfirmation.Gate()
        let result = await OutboundConfirmation.ask(timeout: .milliseconds(50), gate: gate, present: window.present)
        XCTAssertEqual(result, .timedOut)
        XCTAssertEqual(window.dismissed, 1)
        XCTAssertFalse(gate.isOpen)
    }

    @MainActor
    func testOnlyTheFirstAnswerCounts() async {
        let window = FakeWindow()
        let gate = OutboundConfirmation.Gate()
        let task = Task { @MainActor in
            await OutboundConfirmation.ask(timeout: .seconds(5), gate: gate, present: window.present)
        }
        await settle(until: { window.answer != nil })
        window.answer?(.declined)
        window.answer?(.approved)
        let result = await task.value
        XCTAssertEqual(result, .declined)
    }

    @MainActor
    func testASecondConfirmationIsRefusedWhileOneIsOpen() async {
        let first = FakeWindow()
        let second = FakeWindow()
        let gate = OutboundConfirmation.Gate()
        let task = Task { @MainActor in
            await OutboundConfirmation.ask(timeout: .seconds(5), gate: gate, present: first.present)
        }
        await settle(until: { first.answer != nil })

        let busy = await OutboundConfirmation.ask(timeout: .seconds(5), gate: gate, present: second.present)
        XCTAssertEqual(busy, .busy)
        XCTAssertEqual(second.shown, 0, "a refused confirmation shows no window")

        first.answer?(.approved)
        _ = await task.value
        XCTAssertFalse(gate.isOpen)
    }

    @MainActor
    func testCancellingTheCallDismissesTheWindowWithoutApproval() async {
        let window = FakeWindow()
        let gate = OutboundConfirmation.Gate()
        let task = Task { @MainActor in
            await OutboundConfirmation.ask(timeout: .seconds(5), gate: gate, present: window.present)
        }
        await settle(until: { window.answer != nil })
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .declined)
        XCTAssertEqual(window.dismissed, 1)
    }

    // MARK: - Doing the action

    private struct FixedAnswer: OutboundConfirming {
        let answer: OutboundConfirmationAnswer
        func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer { answer }
    }

    private let request = OutboundConfirmationRequest(action: "Send Message", clientName: nil, details: [])

    func testTheActionRunsOnlyAfterApproval() async throws {
        let counter = OSAllocatedCounter()
        let result = try await FixedAnswer(answer: .approved).approve(request) {
            counter.increment()
            return "sent"
        }
        XCTAssertEqual(result, "sent")
        XCTAssertEqual(counter.value, 1)
    }

    func testTheActionNeverRunsWithoutApproval() async {
        let cases: [(OutboundConfirmationAnswer, OutboundConfirmationError)] = [
            (.declined, .declined(action: "Send Message")),
            (.dismissed, .dismissed(action: "Send Message")),
            (.timedOut, .timedOut(action: "Send Message")),
            (.busy, .busy(action: "Send Message")),
        ]
        for (answer, expected) in cases {
            let counter = OSAllocatedCounter()
            do {
                _ = try await FixedAnswer(answer: answer).approve(request) { counter.increment() }
                XCTFail("ran after \(answer)")
            } catch {
                XCTAssertEqual(error as? OutboundConfirmationError, expected)
                XCTAssertTrue("\(error)".contains("Nothing was done"))
            }
            XCTAssertEqual(counter.value, 0)
        }
    }

    func testTheActionDoesNotRunWhenTheCallerIsCancelledBeforeApprovalReturns() async {
        // The caller is cancelled while the confirmation is still being decided.
        // Even though the answer is approved, the action must not run.
        let counter = OSAllocatedCounter()
        let confirmer = SlowConfirmer(answer: .approved, delay: .milliseconds(200))
        let task = Task {
            try await confirmer.approve(request) {
                counter.increment()
                return "sent"
            }
        }
        // Cancel while confirm is still waiting.
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("ran after cancellation")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertEqual(counter.value, 0, "a cancelled call must not send")
    }

    /// The window used to open for a moment, and iMCP took the focus from the app in use.
    func testACallThatIsAlreadyCancelledDoesNotAsk() async {
        let questions = OSAllocatedCounter()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await ApproveAfter { questions.increment() }.approve(request) { XCTFail("ran after cancellation") }
        }
        do {
            try await task.value
            XCTFail("asked after cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "unexpected error: \(error)")
        }
        XCTAssertEqual(questions.value, 0)
    }

    func testACancelledCallIsReportedAsCancelledNotDeclined() async {
        // Cancelling the caller closes the window as declined; the error must still say cancelled.
        let confirmer = SlowConfirmer(answer: .declined, delay: .milliseconds(200))
        let task = Task {
            try await confirmer.approve(request) { "sent" }
        }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("ran after cancellation")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("a cancelled call was reported as \(error)")
        }
    }

    /// A confirmer that waits, cancellation-aware, then answers.
    private actor SlowConfirmer: OutboundConfirming {
        let answer: OutboundConfirmationAnswer
        let delay: Duration

        init(answer: OutboundConfirmationAnswer, delay: Duration) {
            self.answer = answer
            self.delay = delay
        }

        func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer {
            try? await Task.sleep(for: delay)
            return answer
        }
    }

    @MainActor
    private func settle(until condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// An "Allow tools that make changes" setting that a `Sendable` closure can turn off.
private final class WritesSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true

    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
