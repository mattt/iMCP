import Foundation
import MCP
import MapKit
import MusicKit
import XCTest

/// Tests that no request reaches a tool handler
/// before the user approves the connection.
///
/// Each test sends raw JSON-RPC messages over an in-memory transport,
/// so that it can send requests in an order that a compliant client would not.
final class ConnectionApprovalGateTests: XCTestCase {
    func testRequestsBeforeInitializeAreRejected() async throws {
        let connection = try await Connection()

        try await connection.client.send(id: "list", method: ListTools.name)
        try await connection.client.send(id: "call", method: CallTool.name, params: ["name": "probe"])

        try await connection.assertRejected(id: "list")
        try await connection.assertRejected(id: "call")
        let decisionRequests = await connection.decision.requests
        XCTAssertEqual(decisionRequests, 0)

        await connection.server.stop()
    }

    func testRequestsWhileApprovalIsPendingAreRejected() async throws {
        let connection = try await Connection()

        try await connection.client.send(id: "initialize", method: Initialize.name, params: initializeParameters)
        await connection.decision.waitForRequests(1)

        try await connection.client.send(id: "list", method: ListTools.name)
        try await connection.client.send(id: "call", method: CallTool.name, params: ["name": "probe"])
        try await connection.assertRejected(id: "list")
        try await connection.assertRejected(id: "call")

        await connection.decision.resolve(true)
        try await connection.client.assertResult(id: "initialize")

        try await connection.client.send(id: "list-approved", method: ListTools.name)
        try await connection.client.send(
            id: "call-approved",
            method: CallTool.name,
            params: ["name": "probe"]
        )
        try await connection.client.assertResult(id: "list-approved")
        try await connection.client.assertResult(id: "call-approved")
        let registrations = await connection.registrations.value
        let calls = await connection.calls.value
        XCTAssertEqual(registrations, 1)
        XCTAssertEqual(calls, 1)

        await connection.server.stop()
    }

    func testDeniedConnectionGetsNoHandlers() async throws {
        let connection = try await Connection()
        await connection.decision.resolve(false)

        try await connection.client.send(id: "initialize", method: Initialize.name, params: initializeParameters)
        try await connection.client.assertError(id: "initialize")

        try await connection.client.send(id: "list", method: ListTools.name)
        try await connection.client.send(id: "call", method: CallTool.name, params: ["name": "probe"])
        try await connection.assertRejected(id: "list")
        try await connection.assertRejected(id: "call")

        await connection.server.stop()
    }

    func testSecondInitializeGetsNoHandlers() async throws {
        let connection = try await Connection()

        try await connection.client.send(id: "first", method: Initialize.name, params: initializeParameters)
        await connection.decision.waitForRequests(1)

        try await connection.client.send(id: "second", method: Initialize.name, params: initializeParameters)
        try await connection.client.assertError(id: "second")

        await connection.decision.resolve(true)
        try await connection.client.assertResult(id: "first")

        try await connection.client.send(id: "third", method: Initialize.name, params: initializeParameters)
        try await connection.client.assertError(id: "third")

        let decisionRequests = await connection.decision.requests
        let registrations = await connection.registrations.value
        XCTAssertEqual(decisionRequests, 1)
        XCTAssertEqual(registrations, 1)

        await connection.server.stop()
    }

    /// A handler refuses requests until approval
    /// even if it is registered before the connection is approved.
    func testApprovedHandlerRefusesUnapprovedConnection() async throws {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let gate = ConnectionApprovalGate()
        let calls = Counter()
        let server = MCP.Server(name: "test", version: "1.0")
        let client = ToolCallClient(name: "test", isVerified: false)
        await server.withToolCallHandler(gate: gate, connectionID: UUID(), client: client, calls: .init()) { _ in
            await calls.increment()
            return CallTool.Result(content: [])
        }
        try await server.start(transport: serverTransport)
        let rawClient = try await RawClient(transport: clientTransport)

        try await rawClient.send(id: "call", method: CallTool.name, params: ["name": "probe"])
        try await rawClient.assertError(id: "call", code: MCPError.invalidRequest(nil).code)
        let callsBeforeApproval = await calls.value
        XCTAssertEqual(callsBeforeApproval, 0)

        try await gate.approve { true }
        try await rawClient.send(id: "call-approved", method: CallTool.name, params: ["name": "probe"])
        try await rawClient.assertResult(id: "call-approved")

        let count = await calls.value
        XCTAssertEqual(count, 1)

        await server.stop()
    }

    /// The tool call handler names the client that the approval admitted:
    /// the signing identifier for a verified signature or the stored name for a credential,
    /// whatever name the client reports, and otherwise the reported name.
    /// Only a signing identifier is marked as verified.
    /// The log gets the client's name, not its title.
    func testToolCallsGetTheClientThatTheApprovalAdmitted() async throws {
        let cases: [(ClientAdmission, expected: String)] = [
            (
                ClientAdmission(
                    verifiedSignature: ClientSignature(identifier: "com.anthropic.claude-code", team: "Q6L2SF6YDW")
                ),
                "com.anthropic.claude-code|true"
            ),
            (ClientAdmission(verifiedSignature: nil, credentialName: "Claude Desktop"), "Claude Desktop|false"),
            (ClientAdmission(verifiedSignature: nil), "Claude Code|false"),
        ]
        for (admission, expected) in cases {
            let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
            let gate = ConnectionApprovalGate()
            let server = MCP.Server(name: "test", version: "1.0")
            let connectionID = UUID()
            try await server.start(
                transport: serverTransport,
                gate: gate,
                admit: { clientInfo in admission.toolCallClient(for: clientInfo) },
                registerHandlers: { client in
                    XCTAssertEqual(client.privateLogName, "claude-code")
                    await server.withToolCallHandler(
                        gate: gate,
                        connectionID: connectionID,
                        client: client,
                        calls: .init()
                    ) { _ in
                        let name = ToolCallContext.clientName ?? "nil"
                        let text = "\(name)|\(ToolCallContext.clientNameIsVerified)"
                        XCTAssertEqual(ToolCallContext.connectionID, connectionID)
                        return CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)])
                    }
                }
            )
            let client = try await RawClient(transport: clientTransport)

            // The reported name matches no signing identifier, so the result shows which one the call got.
            var parameters = initializeParameters
            parameters["clientInfo"] = ["name": "claude-code", "title": "Claude Code", "version": "1.0"]
            try await client.send(id: "initialize", method: Initialize.name, params: parameters)
            try await client.assertResult(id: "initialize")
            try await client.send(id: "call", method: CallTool.name, params: ["name": "probe"])
            let result = try await client.assertResult(id: "call")
            let content = result?["content"] as? [[String: Any]]
            XCTAssertEqual(content?.first?["text"] as? String, expected)

            await server.stop()
        }
    }

    /// A connection that waits for approval has no tools to list again,
    /// so it gets no `tools/list_changed` notification.
    func testToolListChangedIsSentOnlyAfterApproval() async throws {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let gate = ConnectionApprovalGate()
        let server = MCP.Server(
            name: "test",
            version: "1.0",
            capabilities: .init(tools: .init(listChanged: true))
        )
        try await server.start(transport: serverTransport)
        let client = try await RawClient(transport: clientTransport)

        let sentBeforeApproval = try await server.notify(
            ToolListChangedNotification.message(),
            ifApprovedBy: gate
        )
        XCTAssertFalse(sentBeforeApproval)

        try await gate.approve { true }
        let sentAfterApproval = try await server.notify(
            ToolListChangedNotification.message(),
            ifApprovedBy: gate
        )
        XCTAssertTrue(sentAfterApproval)

        // The transport keeps order, so a notification sent before approval
        // would arrive before the response to this ping.
        try await client.send(id: "ping", method: Ping.name)
        try await client.assertResult(id: "ping")
        XCTAssertEqual(client.notifications, [ToolListChangedNotification.name])

        await server.stop()
    }
}

/// Tests that a tool error becomes an error result,
/// and that a call the client cancelled gets no response.
final class ToolErrorResultTests: XCTestCase {
    private struct Refused: ClientReadableError {
        var errorDescription: String? { "refused" }
    }

    func testAnErrorBecomesAnErrorResult() throws {
        let result = try CallTool.Result(toolError: Refused())
        XCTAssertEqual(result.isError, true)
        XCTAssertEqual(result.content, [.text(text: "Error: refused", annotations: nil, _meta: nil)])
    }

    /// Without a response, the client would wait for its timeout,
    /// so a `CancellationError` from a call that isn't cancelled is an error result.
    func testACancellationErrorOfACallThatIsNotCancelledIsAnErrorResult() throws {
        let result = try CallTool.Result(toolError: CancellationError())
        XCTAssertEqual(result.isError, true)
    }

    func testACancellationErrorOfACancelledCallIsThrownAgain() async throws {
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try CallTool.Result(toolError: CancellationError())
        }
        do {
            _ = try await call.value
            XCTFail("A cancelled call got a result")
        } catch is CancellationError {}

        // Another error of a cancelled call is still reported.
        let other = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try CallTool.Result(toolError: Refused())
        }
        let result = try await other.value
        XCTAssertEqual(result.isError, true)
    }

    func testAToolCallReturnsItsValueAsTextOrMediaAndNilForAnotherService() async throws {
        let id = UUID()
        let text = try await CallTool.Result.forToolCall(named: "probe", connectionID: id) {
            .object(["b": 2, "a": "/"])
        }
        XCTAssertEqual(text?.isError, false)
        XCTAssertEqual(text?.content, [.text(text: #"{"a":"/","b":2}"#, annotations: nil, _meta: nil)])

        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let image = try await CallTool.Result.forToolCall(named: "probe", connectionID: id) {
            .data(mimeType: "image/png", png)
        }
        XCTAssertEqual(
            image?.content,
            [.image(data: png.base64EncodedString(), mimeType: "image/png", annotations: nil, _meta: nil)]
        )

        let other = try await CallTool.Result.forToolCall(named: "probe", connectionID: id) { nil }
        XCTAssertNil(other)
    }

    func testAToolCallThatThrowsReturnsAnErrorResult() async throws {
        let result = try await CallTool.Result.forToolCall(named: "probe", connectionID: UUID()) {
            throw Refused()
        }
        XCTAssertEqual(result?.isError, true)
        XCTAssertEqual(result?.content, [.text(text: "Error: refused", annotations: nil, _meta: nil)])
    }

    /// The text of the result that a client gets for a tool that throws `error`.
    private func text(for error: any Error) async throws -> String {
        let result = try await CallTool.Result.forToolCall(named: "probe", connectionID: UUID()) { throw error }
        XCTAssertEqual(result?.isError, true)
        guard case .text(let text, _, _)? = result?.content.first else {
            XCTFail("The result has no text")
            return ""
        }
        return text
    }

    func testAClientGetsTheMessageWrittenForAnError() async throws {
        enum Failure: ClientReadableError {
            case tooLarge(Int)
            var errorDescription: String? {
                switch self {
                case .tooLarge(let size): "The file is \(size) bytes, which is too large."
                }
            }
        }
        let tooLarge = try await text(for: Failure.tooLarge(12))
        XCTAssertEqual(tooLarge, "Error: The file is 12 bytes, which is too large.")

        struct Denied: ClientReadableError {
            var errorDescription: String? { "Permission denied" }
            var recoverySuggestion: String? { "Allow access in Settings." }
        }
        let denied = try await text(for: Denied())
        XCTAssertEqual(denied, "Error: Permission denied. Allow access in Settings.")

        let query = try await text(for: RemindersInputError(code: "invalid_query", message: "query is required."))
        XCTAssertEqual(query, "Error: query is required. (invalid_query)")
    }

    func testAnErrorInADomainOfIMCPKeepsItsMessageDomainAndCodeButNotItsUserInfo() async throws {
        let error = NSError(
            domain: "CalendarError",
            code: 7,
            userInfo: [
                NSLocalizedDescriptionKey: "Access is off.",
                NSLocalizedFailureReasonErrorKey: "A profile blocks it.",
                NSLocalizedRecoverySuggestionErrorKey: "Turn it on in Settings.",
                NSFilePathErrorKey: "/Users/example/private.txt",
                NSUnderlyingErrorKey: NSError(domain: "CauseError", code: 3),
            ]
        )
        let described = try await text(for: error)
        XCTAssertEqual(
            described,
            "Error: Access is off. A profile blocks it. Turn it on in Settings. (CalendarError 7) (caused by CauseError 3)"
        )

        // Foundation's description of an error without one already names the domain and code.
        let bare = NSError(domain: "CalendarError", code: 7)
        let generated = try await text(for: bare)
        XCTAssertEqual(generated, "Error: \(bare.localizedDescription)")
    }

    /// The message can quote what the client sent, which can hold the domain and the digits of the code.
    func testAMessageThatHoldsTheDomainAndCodeApartStillGetsBoth() async throws {
        let error = NSError(
            domain: "CalendarError",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "No event found with identifier CalendarError30"]
        )
        let described = try await text(for: error)
        XCTAssertEqual(described, "Error: No event found with identifier CalendarError30 (CalendarError 3)")
    }

    /// The text of an error that iMCP didn't write can hold private data in any of its fields.
    func testASystemErrorIsDescribedByItsDomainAndCodeOnly() async throws {
        let path = "/Users/example/private.txt"
        for key in [
            NSLocalizedDescriptionKey, NSLocalizedFailureReasonErrorKey, NSLocalizedRecoverySuggestionErrorKey,
        ] {
            let error = NSError(
                domain: "ExampleError",
                code: 7,
                userInfo: [
                    key: "Look at \(path).",
                    NSUnderlyingErrorKey: NSError(
                        domain: "CauseError",
                        code: 3,
                        userInfo: [key: "Look at \(path)."]
                    ),
                ]
            )
            let described = try await text(for: error)
            XCTAssertEqual(described, "Error: The operation failed (ExampleError 7) (caused by CauseError 3)", key)
        }

        // Foundation's Swift error types print their `userInfo` when interpolated.
        let missing = try await text(for: CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path]))
        XCTAssertEqual(missing, "Error: The operation failed (NSCocoaErrorDomain 4)")
    }

    func testALocalizedErrorThatIsNotReviewedIsDescribedByItsDomainAndCodeOnly() async throws {
        struct Unreviewed: LocalizedError, CustomNSError {
            static let errorDomain = "ExampleError"
            let errorCode = 7
            var errorDescription: String?
            var failureReason: String?
            var recoverySuggestion: String?
        }
        let path = "/Users/example/private.txt"
        for error in [
            Unreviewed(errorDescription: "Can't open \(path)."),
            Unreviewed(errorDescription: "Can't open it.", failureReason: "\(path) is locked."),
            Unreviewed(errorDescription: "Can't open it.", recoverySuggestion: "Unlock \(path)."),
        ] {
            let described = try await text(for: error)
            XCTAssertEqual(described, "Error: The operation failed (ExampleError 7)")
        }
    }

    /// MapKit's own text isn't used, because it can name a place from the request.
    func testAMapKitErrorSaysWhatHappenedWithoutItsOwnText() async throws {
        let codes: [(MKError.Code, String)] = [
            (.unknown, "Apple Maps couldn't complete the request."),
            (.serverFailure, "Apple Maps couldn't be reached or failed. Check the internet connection and try again."),
            (.loadingThrottled, "Apple Maps got too many requests. Wait a minute and try again."),
            (.placemarkNotFound, "Apple Maps found no such place."),
            (.directionsNotFound, "Apple Maps found no route between these places."),
            (.decodingFailed, "Apple Maps sent an answer that couldn't be read."),
        ]
        for (code, expected) in codes {
            let error = NSError(
                domain: MKErrorDomain,
                code: Int(code.rawValue),
                userInfo: [
                    NSLocalizedDescriptionKey: "No route to 1 Example Street",
                    NSLocalizedFailureReasonErrorKey: "1 Example Street",
                ]
            )
            let described = try await text(for: error)
            XCTAssertEqual(described, "Error: \(expected) (MKErrorDomain \(code.rawValue))")
        }
    }

    /// These MusicKit errors are plain cases, so their texts can't hold anything from the request.
    func testAMusicKitErrorKeepsItsText() async throws {
        for error in [
            MusicTokenRequestError.userNotSignedIn, .permissionDenied, .privacyAcknowledgementRequired,
        ] {
            let description = try XCTUnwrap(error.errorDescription)
            let described = try await text(for: error)
            XCTAssertTrue(described.hasPrefix("Error: \(description)"), described)
            XCTAssertFalse(described.contains("The operation failed"), described)
        }
        let subscription = try await text(for: MusicSubscription.Error.permissionDenied)
        XCTAssertFalse(subscription.contains("The operation failed"), subscription)
    }

    func testAnErrorWithoutAMessageIsDescribedByItsDomainAndCode() async throws {
        enum Plain: Error, CustomNSError {
            case failed(String)
            static let errorDomain = "PlainError"
            var errorCode: Int { 3 }
        }
        let plain = try await text(for: Plain.failed("/Users/example/private.txt"))
        XCTAssertEqual(plain, "Error: The operation failed (PlainError 3)")

        struct Empty: ClientReadableError, CustomNSError {
            static let errorDomain = "EmptyError"
            let errorCode = 4
            var errorDescription: String? { "" }
        }
        let empty = try await text(for: Empty())
        XCTAssertEqual(empty, "Error: The operation failed (EmptyError 4)")
    }

    /// The SDK sends nothing for a call that the client cancelled,
    /// and goes on to answer other requests.
    ///
    /// The handler runs the tool with `CallTool.Result.forToolCall`, as `ServerController`'s handler does.
    func testACancelledCallGetsNoResponse() async throws {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let started = AsyncStream<Void>.makeStream()
        let finished = AsyncStream<Void>.makeStream()
        let server = MCP.Server(name: "test", version: "1.0")
        await server.withMethodHandler(CallTool.self) { _ in
            defer { finished.continuation.yield() }
            started.continuation.yield()
            let result = try await CallTool.Result.forToolCall(named: "probe", connectionID: UUID()) {
                try await Task.sleep(for: .seconds(60))
                return .null
            }
            return try XCTUnwrap(result)
        }
        try await server.start(transport: serverTransport)
        let client = try await RawClient(transport: clientTransport)

        try await client.send(id: "call", method: CallTool.name, params: ["name": "probe"])
        var startedEvents = started.stream.makeAsyncIterator()
        await startedEvents.next()
        try await client.notify(
            method: CancelledNotification.name,
            params: ["requestId": "call", "reason": "test"]
        )
        var finishedEvents = finished.stream.makeAsyncIterator()
        await finishedEvents.next()

        // The SDK answers each request in its own task, so two round trips give a response to the call time to arrive.
        try await client.send(id: "ping", method: Ping.name)
        try await client.assertResult(id: "ping")
        try await client.send(id: "ping-again", method: Ping.name)
        try await client.assertResult(id: "ping-again")
        XCTAssertFalse(client.receivedResponse(to: "call"), "The cancelled call got a response")

        await server.stop()
    }
}

/// Tests that the end of a connection cancels the tool calls that it runs.
///
/// The server and its transport are connected to `ConnectionToolCalls`
/// as `MCPConnectionManager` in `ServerController` connects them.
final class ClosedConnectionTests: XCTestCase {
    /// A confirmation window that a person can answer.
    @MainActor
    private final class Window: OutboundConfirming {
        nonisolated let gate = OutboundConfirmation.Gate()
        var answer: (@MainActor (OutboundConfirmationAnswer) -> Void)?
        var onShow: () -> Void = {}
        var onClose: () -> Void = {}

        nonisolated func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer {
            await OutboundConfirmation.ask(gate: gate) { answer in
                self.answer = answer
                self.onShow()
                return { self.onClose() }
            }
        }
    }

    private struct Session {
        let server: MCP.Server
        let calls: ConnectionToolCalls
        let client: RawClient
        /// The client's end of the socket. Closing its transport is what the app sees when a client exits.
        let clientTransport: SocketTransport
    }

    private func session(
        handler: @escaping @Sendable (CallTool.Parameters) async throws -> CallTool.Result
    ) async throws -> Session {
        var descriptors: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let calls = ConnectionToolCalls()
        let gate = ConnectionApprovalGate()
        try await gate.approve { true }
        let server = MCP.Server(name: "test", version: "1.0")
        await server.withToolCallHandler(
            gate: gate,
            connectionID: UUID(),
            client: ToolCallClient(name: "test", isVerified: false),
            calls: calls,
            handler: handler
        )
        try await server.start(transport: SocketTransport(descriptor: descriptors[0], onEnd: { calls.close() }))
        let clientTransport = SocketTransport(descriptor: descriptors[1])
        let client = try await RawClient(transport: clientTransport)
        return Session(server: server, calls: calls, client: client, clientTransport: clientTransport)
    }

    /// Calls a tool that asks for confirmation, ends the connection with `end` while the window is open,
    /// and then clicks the window's button.
    @MainActor
    private func assertWindowCloses(
        request: (RawClient) async throws -> Void = {
            try await $0.send(id: "call", method: CallTool.name, params: ["name": "probe"])
        },
        whenConnectionEndsBy end: (Session) async -> Void,
        line: UInt = #line
    ) async throws {
        let window = Window()
        let shown = expectation(description: "The window opens")
        let closed = expectation(description: "The window closes")
        let ended = expectation(description: "The call ends")
        window.onShow = { shown.fulfill() }
        window.onClose = { closed.fulfill() }
        let actions = Counter()
        let session = try await session { _ in
            defer { ended.fulfill() }
            let result = try await CallTool.Result.forToolCall(named: "probe", connectionID: UUID()) {
                try await window.approve(.init(action: "Probe", clientName: nil, details: [])) {
                    await actions.increment()
                    return .null
                }
            }
            return try XCTUnwrap(result)
        }
        try await request(session.client)
        await fulfillment(of: [shown], timeout: 10)

        await end(session)
        let closing = await XCTWaiter().fulfillment(of: [closed, ended], timeout: 10)
        XCTAssertEqual(closing, .completed, "The window stayed open", line: line)
        window.answer?(.approved)
        for _ in 0 ..< 100 { await Task.yield() }

        let count = await actions.value
        XCTAssertEqual(count, 0, "The action ran after the connection ended", line: line)
        XCTAssertFalse(window.gate.isOpen, "The next confirmation would be refused", line: line)
        await session.server.stop()
    }

    func testAConfirmationClosesWhenTheClientCloses() async throws {
        try await assertWindowCloses { await $0.clientTransport.disconnect() }
    }

    /// The app also closes a connection itself, for example when its client is removed in Settings.
    func testAConfirmationClosesWhenTheAppClosesTheConnection() async throws {
        try await assertWindowCloses {
            $0.calls.close()
            await $0.server.stop()
        }
    }

    /// The SDK's message loop waits for a batch, so it doesn't see the end of the connection meanwhile.
    func testAConfirmationOfABatchClosesWhenTheClientCloses() async throws {
        try await assertWindowCloses(
            request: {
                try await $0.sendBatch([(id: "call", method: CallTool.name, params: ["name": "probe"])])
            },
            whenConnectionEndsBy: { await $0.clientTransport.disconnect() }
        )
    }

    /// A call can arrive just before its connection closes.
    func testACallDoesNotStartAfterItsConnectionClosed() async throws {
        let calls = ConnectionToolCalls()
        calls.close()
        do {
            _ = try await calls.run {
                XCTFail("The call ran")
                return CallTool.Result(content: [])
            }
            XCTFail("The call got a result")
        } catch is CancellationError {}
    }

    func testACancelledCallDoesNotStartItsTool() async throws {
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CallTool.Result.forToolCall(named: "probe", connectionID: UUID()) {
                XCTFail("The tool ran")
                return .null
            }
        }
        do {
            _ = try await call.value
            XCTFail("The call got a result")
        } catch is CancellationError {}
    }

    /// `notifications/cancelled` cancels the SDK's task, which must reach the task of the call.
    func testCancellingTheCallerCancelsTheCall() async throws {
        let calls = ConnectionToolCalls()
        let caller = Task {
            try await calls.run {
                try await Task.sleep(for: .seconds(60))
                return CallTool.Result(content: [])
            }
        }
        caller.cancel()
        do {
            _ = try await caller.value
            XCTFail("The call got a result")
        } catch is CancellationError {}
    }
}

private let initializeParameters: [String: Any] = [
    "protocolVersion": "2025-06-18",
    "capabilities": [String: Any](),
    "clientInfo": ["name": "test", "version": "1.0"],
]

/// A server started with an approval gate, and a client connected to it.
private struct Connection {
    let server: MCP.Server
    let client: RawClient
    let decision = Decision()
    let registrations = Counter()
    let calls = Counter()

    init() async throws {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let server = MCP.Server(
            name: "test",
            version: "1.0",
            capabilities: .init(tools: .init(listChanged: true))
        )
        let gate = ConnectionApprovalGate()
        let decision = decision
        let registrations = registrations
        let calls = calls

        try await server.start(
            transport: serverTransport,
            gate: gate,
            approve: { _ in await decision.wait() },
            registerHandlers: {
                await server.withApprovedMethodHandler(ListTools.self, gate: gate) { _ in
                    ListTools.Result(tools: [])
                }
                await server.withApprovedMethodHandler(CallTool.self, gate: gate) { _ in
                    await calls.increment()
                    return CallTool.Result(content: [])
                }
                await registrations.increment()
            }
        )

        self.server = server
        self.client = try await RawClient(transport: clientTransport)
    }

    /// Asserts that a request sent before approval got a "method not found" error
    /// because no handler was registered,
    /// and that no tool ran.
    func assertRejected(id: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await client.assertError(id: id, code: MCPError.methodNotFound(nil).code, file: file, line: line)
        let registrations = await registrations.value
        let calls = await calls.value
        XCTAssertEqual(registrations, 0, "Expected no handlers after \(id)", file: file, line: line)
        XCTAssertEqual(calls, 0, "Expected no tool calls after \(id)", file: file, line: line)
    }
}

/// The user's decision on a connection, which a test makes when it is ready.
private actor Decision {
    private(set) var requests = 0
    private var result: Bool?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var requestWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func wait() async -> Bool {
        requests += 1
        let ready = requestWaiters.filter { requests >= $0.count }
        requestWaiters.removeAll { requests >= $0.count }
        for waiter in ready {
            waiter.continuation.resume()
        }

        if let result { return result }
        return await withCheckedContinuation { continuation = $0 }
    }

    func resolve(_ value: Bool) {
        result = value
        continuation?.resume(returning: value)
        continuation = nil
    }

    /// Returns once the server has asked for a decision `count` times.
    func waitForRequests(_ count: Int) async {
        guard requests < count else { return }
        await withCheckedContinuation { requestWaiters.append((count, $0)) }
    }
}

private actor Counter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

/// Sends JSON-RPC requests and collects the responses by ID.
///
/// The Home helper tests use it over a network connection.
final class RawClient {
    private struct StreamEnded: Error {}

    private let transport: any Transport
    private var messages: AsyncThrowingStream<Data, Error>.AsyncIterator
    private var responses: [String: [String: Any]] = [:]
    /// The methods of the notifications received so far, in order.
    private(set) var notifications: [String] = []

    init(transport: any Transport) async throws {
        self.transport = transport
        try await transport.connect()
        self.messages = await transport.receive().makeAsyncIterator()
    }

    func send(id: String, method: String, params: [String: Any] = [:]) async throws {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        try await transport.send(JSONSerialization.data(withJSONObject: request))
    }

    func sendBatch(_ requests: [(id: String, method: String, params: [String: Any])]) async throws {
        let batch = requests.map { request -> [String: Any] in
            ["jsonrpc": "2.0", "id": request.id, "method": request.method, "params": request.params]
        }
        try await transport.send(JSONSerialization.data(withJSONObject: batch))
    }

    func notify(method: String, params: [String: Any] = [:]) async throws {
        let notification: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        try await transport.send(JSONSerialization.data(withJSONObject: notification))
    }

    /// Whether a response to `id` arrived while the client waited for other responses.
    func receivedResponse(to id: String) -> Bool {
        responses[id] != nil
    }

    func assertError(
        id: String,
        code: Int? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let response = try await response(to: id)
        XCTAssertNil(response["result"], "Expected no result for \(id): \(response)", file: file, line: line)
        guard let error = response["error"] as? [String: Any] else {
            return XCTFail("Expected an error for \(id): \(response)", file: file, line: line)
        }
        if let code {
            XCTAssertEqual(error["code"] as? Int, code, "Unexpected error for \(id): \(error)", file: file, line: line)
        }
    }

    @discardableResult
    func assertResult(id: String, file: StaticString = #filePath, line: UInt = #line) async throws -> [String: Any]? {
        let response = try await response(to: id)
        XCTAssertNotNil(response["result"], "Expected a result for \(id): \(response)", file: file, line: line)
        XCTAssertNil(response["error"], "Expected no error for \(id): \(response)", file: file, line: line)
        return response["result"] as? [String: Any]
    }

    private func response(to id: String) async throws -> [String: Any] {
        while responses[id] == nil {
            guard let data = try await messages.next() else { throw StreamEnded() }
            let message = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            if let message, let responseID = message["id"] as? String {
                responses[responseID] = message
            } else if let message, let method = message["method"] as? String {
                notifications.append(method)
            }
        }
        return responses.removeValue(forKey: id)!
    }
}
