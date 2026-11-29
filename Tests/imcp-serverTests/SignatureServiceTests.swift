import Darwin
import Foundation
import XCTest

/// Tests for the signature service, outside App Sandbox.
///
/// The XPC tests run the service's listener on an anonymous listener in this process.
/// Only a signed, sandboxed build shows that the app finds the service in its bundle,
/// that the service's signature passes the app's requirement and the app's passes the service's,
/// and that the service examines a client that the sandbox can't.
final class SignatureServiceTests: XCTestCase {
    // MARK: - The service's work

    func testExaminesThisProcess() throws {
        let token = ClientSignatureTests.ownToken()

        let always = SignatureService.examine(.init(token: token, requirement: "always"))
        XCTAssertEqual(always.requirement, .satisfied)
        let status = try XCTUnwrap(always.status.value)
        XCTAssertNotEqual(status & ClientSignaturePolicy.Status.valid, 0)

        guard case .unsatisfied = SignatureService.examine(.init(token: token, requirement: "never")).requirement
        else { return XCTFail("A requirement that the code fails is unsatisfied") }
        guard
            case .invalidRequirement = SignatureService.examine(.init(token: token, requirement: "identifier"))
                .requirement
        else { return XCTFail("A requirement that doesn't compile is invalid") }
    }

    func testExitedProcessCannotBeExamined() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let token = try XCTUnwrap(SystemProcessInspector().auditToken(of: child.processIdentifier))
        child.terminate()
        child.waitUntilExit()

        let reply = SignatureService.examine(.init(token: token, requirement: "always"))
        guard case .unexamined = reply.requirement else { return XCTFail("Expected unexamined, got \(reply)") }
        guard case .failed = reply.status else { return XCTFail("Expected no status, got \(reply.status)") }
    }

    /// A code directory over 1 MB, which App Sandbox can't examine; the service runs outside it.
    func testExaminesProcessWithLargeSignature() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (executable, _) = try ClientSignatureTests.makeSignedVersions(in: directory, isLarge: true)

        let child = Process()
        child.executableURL = executable
        try child.run()
        defer { child.terminate() }
        let token = try XCTUnwrap(SystemProcessInspector().auditToken(of: child.processIdentifier))

        let reply = SignatureService.examine(.init(token: token, requirement: #"identifier "com.example.imcp-probe""#))
        XCTAssertEqual(reply.requirement, .satisfied)
        let status = try XCTUnwrap(reply.status.value)
        XCTAssertNotEqual(status & ClientSignaturePolicy.Status.valid, 0)
    }

    func testRefusesRequestsItCannotRead() throws {
        let token = ClientSignatureTests.ownToken()
        XCTAssertNil(SignatureService.examine(Data("not json".utf8)))
        XCTAssertNil(SignatureService.examine(Data(repeating: 0x20, count: SignatureService.maximumRequestLength + 1)))
        XCTAssertNil(SignatureService.examine(Data(#"{"token":"AAAA","requirement":"always"}"#.utf8)))

        let long = SignatureService.Request(
            token: token,
            requirement: String(repeating: "a", count: SignatureService.maximumRequirementLength + 1)
        )
        XCTAssertNil(SignatureService.examine(try JSONEncoder().encode(long)))

        let valid = try JSONEncoder().encode(SignatureService.Request(token: token, requirement: "always"))
        let reply = try JSONDecoder().decode(
            SignatureService.Reply.self,
            from: try XCTUnwrap(SignatureService.examine(valid))
        )
        XCTAssertEqual(reply.requirement, .satisfied)
    }

    func testRequirementsCompile() {
        for requirement in [
            CodeRequirement.releaseSignatureService,
            CodeRequirement.debugSignatureService,
            CodeRequirement.signatureService,
            CodeRequirement.server,
        ] {
            XCTAssertNoThrow(try CodeRequirement.compile(requirement), requirement)
        }
        XCTAssertEqual(
            CodeRequirement.releaseSignatureService,
            #"anchor apple generic and identifier "co.dododo.iMCP.SignatureService" and certificate leaf[subject.OU] = "TTY35UM57S""#
        )
        XCTAssertEqual(SignatureService.bundleIdentifier, CodeRequirement.signatureServiceSigningIdentifier)
    }

    // MARK: - XPC

    /// A listener whose exported object answers as the test chooses.
    private final class StubListener: NSObject, NSXPCListenerDelegate, SignatureServiceProtocol {
        let answer: ((Data?) -> Void) -> Void

        init(answer: @escaping ((Data?) -> Void) -> Void) {
            self.answer = answer
        }

        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            connection.exportedInterface = NSXPCInterface(with: SignatureServiceProtocol.self)
            connection.exportedObject = self
            connection.activate()
            return true
        }

        func examine(_ request: Data, withReply reply: @escaping (Data?) -> Void) {
            answer(reply)
        }
    }

    private var listeners: [NSXPCListener] = []
    private var delegates: [NSXPCListenerDelegate] = []

    override func tearDown() {
        listeners.forEach { $0.invalidate() }
        listeners = []
        delegates = []
    }

    private func session(
        delegate: NSXPCListenerDelegate,
        serviceRequirement: String = "always",
        timeout: DispatchTimeInterval = .seconds(3)
    ) -> SignatureService.Session {
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.activate()
        listeners.append(listener)
        delegates.append(delegate)
        return SignatureService.Session(
            connection: NSXPCConnection(listenerEndpoint: listener.endpoint),
            requirement: serviceRequirement,
            timeout: timeout
        )
    }

    private var request: SignatureService.Request {
        SignatureService.Request(token: ClientSignatureTests.ownToken(), requirement: "always")
    }

    func testRoundTripThroughXPC() throws {
        let session = session(delegate: SignatureService.Listener(callerRequirement: "always"))
        let reply = try session.examine(request).get()
        XCTAssertEqual(reply.requirement, .satisfied)
        XCTAssertNotNil(reply.status.value)
    }

    func testServiceRefusesCallerThatFailsItsRequirement() {
        let session = session(delegate: SignatureService.Listener(callerRequirement: "never"))
        guard case .failure(.connection) = session.examine(request) else {
            return XCTFail("A caller that fails the service's requirement gets no answer")
        }
    }

    func testAppRefusesServiceThatFailsItsRequirement() {
        let session = session(
            delegate: SignatureService.Listener(callerRequirement: "always"),
            serviceRequirement: "never"
        )
        guard case .failure(.connection) = session.examine(request) else {
            return XCTFail("A service that fails the app's requirement gives no answer")
        }
    }

    func testSilentServiceTimesOut() {
        let session = session(delegate: StubListener { _ in }, timeout: .milliseconds(300))
        XCTAssertEqual(session.examine(request), .failure(.timedOut))
    }

    func testExpiredWaitReturnsTimeoutEvenIfAReplyArrivesLate() {
        let reply = SignatureService.Reply(requirement: .satisfied, status: .status(1))

        // A success that arrives after the wait expired, before the answer is settled.
        let late = SignatureService.Session.Answer()
        late.afterExpiry = { late.finish(.success(reply)) }
        XCTAssertEqual(late.wait(timeout: .milliseconds(10)), .failure(.timedOut))

        // A success that arrives in time wins.
        let prompt = SignatureService.Session.Answer()
        prompt.finish(.success(reply))
        XCTAssertEqual(prompt.wait(timeout: .seconds(1)), .success(reply))
    }

    func testMalformedAndRefusedReplies() {
        let garbage = session(delegate: StubListener { $0(Data("{}".utf8)) })
        XCTAssertEqual(garbage.examine(request), .failure(.malformedReply))

        let refusal = session(delegate: StubListener { $0(nil) })
        XCTAssertEqual(refusal.examine(request), .failure(.refused))
    }

    func testMissingServiceFails() {
        let session = SignatureService.Session(
            connection: NSXPCConnection(serviceName: "co.dododo.iMCP.NoSuchService"),
            requirement: "always",
            timeout: .seconds(3)
        )
        guard case .failure(let failure) = session.examine(request) else {
            return XCTFail("A service that can't start gives no answer")
        }
        XCTAssertNotEqual(failure, .malformedReply)
    }

    // MARK: - Verifier

    func testVerifierUsesTheServiceAndCachesStatus() throws {
        var calls = 0
        let counting = StubListener { reply in
            calls += 1
            reply(SignatureService.examine(try! JSONEncoder().encode(self.request)))
        }
        let session = session(delegate: counting)
        let verifier = SignatureServiceVerifier(session: { session })
        let token = ClientSignatureTests.ownToken()

        XCTAssertEqual(verifier.check(token, requirement: "always"), .satisfied)
        let status = try verifier.dynamicStatus(of: token).get()
        XCTAssertNotEqual(status & ClientSignaturePolicy.Status.valid, 0)
        // The status came with the check's reply.
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(verifier.parentProcessID(of: getpid()), getppid())
    }

    func testServiceFailureLeavesClientUnverified() {
        let session = session(delegate: StubListener { _ in }, timeout: .milliseconds(300))
        let verifier = SignatureServiceVerifier(session: { session })

        // Evidence for this process's parent as the client of this process.
        let evidence = ClientEvidence(
            client: ProcessReport(
                token: SystemProcessInspector().auditToken(of: getppid()) ?? ClientSignatureTests.ownToken(),
                identifier: "com.anthropic.claude-code",
                team: "Q6L2SF6YDW",
                publisher: "Anthropic PBC",
                status: ClientSignaturePolicy.Status.valid | ClientSignaturePolicy.Status.runtime,
                isSignatureValid: true,
                form: .executable,
                getTaskAllow: false,
                allowsDYLDEnvironment: false,
                isStaticallyValid: nil,
                isApplication: false,
                electron: nil
            )
        )
        let verification = ClientVerification.verify(evidence, serverProcessID: getpid(), using: verifier)
        XCTAssertEqual(
            verification,
            .failed(.invalidSignature(.service(SignatureService.Failure.timedOut.description)))
        )
        guard case .failed(let failure) = verification else { return XCTFail("Expected a failure") }
        XCTAssertEqual(
            failure.logDescription,
            "invalidSignature: iMCP couldn't examine the running code: the signature service didn't answer in time"
        )
        // The status read gives the same cause, without asking the service again.
        XCTAssertEqual(
            verifier.dynamicStatus(of: evidence.client.token),
            .failure(.service(SignatureService.Failure.timedOut.description))
        )
    }
}
