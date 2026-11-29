import Darwin
import Foundation
import Security

// The app checks each client's running code through `SignatureService`,
// an XPC service in the app bundle that runs outside App Sandbox.
//
// In App Sandbox on macOS 27.0, `SecCodeCopyGuestWithAttributes`
// with `kSecGuestAttributeDynamicCode` failed with 100001 (`errSecErrnoBase` plus `EPERM`)
// for a process whose code directory was larger than about 1 MB:
// a test program with an 819,688-byte code directory passed,
// and one with 1,229,288 bytes failed, as did Codex 0.170.0.
// Outside the sandbox, the same call succeeds.
// This is observed behavior, not documented behavior.
//
// The service runs the same calls that the app ran before:
// `CodeRequirement.check(auditToken:against:usesDynamicCode:)` and the dynamic status read.
// It returns their results with each `OSStatus`, and makes no policy decision;
// ``ClientVerification/verify(_:serverProcessID:using:)`` stays in the app.
// Every client goes through the service, so that there's one path to review.

/// The XPC interface of the signature service. It has one request type.
@objc protocol SignatureServiceProtocol {
    /// Examines one running process.
    ///
    /// - Parameters:
    ///   - request: A JSON-encoded ``SignatureService/Request``.
    ///   - reply: Called with a JSON-encoded ``SignatureService/Reply``,
    ///     or `nil` if the service refused the request.
    func examine(_ request: Data, withReply reply: @escaping (Data?) -> Void)
}

/// The messages and the work of the signature service.
enum SignatureService {
    /// The bundle identifier of the service, which also names it to `NSXPCConnection`.
    static let bundleIdentifier = "\(LocalSocket.appBundleIdentifier).SignatureService"

    /// The longest request that the service reads.
    static let maximumRequestLength = 4096

    /// The longest requirement that the service compiles.
    static let maximumRequirementLength = 2048

    /// The process to examine and the requirement to check it against.
    struct Request: Codable, Equatable, Sendable {
        var token: AuditToken
        var requirement: String
    }

    /// The result of checking a running process against a requirement.
    enum RequirementOutcome: Codable, Hashable, Sendable {
        case satisfied
        /// `SecCodeCopyGuestWithAttributes` failed.
        case unexamined(OSStatus)
        /// `SecCodeCheckValidity` failed.
        case unsatisfied(OSStatus)
        /// `SecRequirementCreateWithString` failed.
        case invalidRequirement(OSStatus)

        var check: RequirementCheck {
            switch self {
            case .satisfied: return .satisfied
            case .unexamined(let status): return .failed(.unexamined(status))
            case .unsatisfied(let status): return .failed(.unsatisfied(status))
            case .invalidRequirement(let status): return .failed(.invalidRequirement(status))
            }
        }
    }

    /// The result of reading a running process's dynamic code-signing status.
    enum StatusRead: Codable, Hashable, Sendable {
        case status(UInt32)
        case failed(OSStatus)

        var value: UInt32? {
            if case .status(let status) = self { return status }
            return nil
        }
    }

    /// What the service found.
    struct Reply: Codable, Equatable, Sendable {
        var requirement: RequirementOutcome
        var status: StatusRead
    }

    // MARK: - Service

    /// Examines the process in an encoded request, for the service.
    ///
    /// The service acts on the request only through the Security framework:
    /// it passes the token to `SecCodeCopyGuestWithAttributes`
    /// and the requirement to `SecRequirementCreateWithString`.
    ///
    /// - Returns: The encoded reply, or `nil` for a request that's too long or can't be read.
    static func examine(_ data: Data) -> Data? {
        guard data.count <= maximumRequestLength,
            let request = try? JSONDecoder().decode(Request.self, from: data),
            request.requirement.utf8.count <= maximumRequirementLength
        else { return nil }
        return try? JSONEncoder().encode(examine(request))
    }

    /// Checks the running process with the request's token against its requirement,
    /// and reads its dynamic status, with `kSecGuestAttributeDynamicCode`.
    /// Observed on macOS 27.0.1, not documented: for a code directory over about 1 MB,
    /// that guest reads the file at the process's path instead of the kernel's copy.
    static func examine(_ request: Request) -> Reply {
        let requirement: RequirementOutcome
        do {
            try CodeRequirement.check(
                auditToken: request.token.value,
                against: request.requirement,
                usesDynamicCode: true
            )
            requirement = .satisfied
        } catch CodeRequirement.Error.noSuchCode(let status) {
            requirement = .unexamined(status)
        } catch CodeRequirement.Error.rejected(let status) {
            requirement = .unsatisfied(status)
        } catch CodeRequirement.Error.invalidRequirement(let status) {
            requirement = .invalidRequirement(status)
        } catch {
            requirement = .unexamined(errSecCSInternalError)
        }
        return Reply(requirement: requirement, status: readStatus(of: request.token))
    }

    private static func readStatus(of token: AuditToken) -> StatusRead {
        let attributes: [CFString: Any] = [kSecGuestAttributeAudit: token.data, kSecGuestAttributeDynamicCode: true]
        var code: SecCode?
        let status = SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code)
        guard status == errSecSuccess, let code else { return .failed(status) }
        var information: CFDictionary?
        let read = SecCodeCopySigningInformation(
            unsafeBitCast(code, to: SecStaticCode.self),
            SecCSFlags(rawValue: kSecCSDynamicInformation),
            &information
        )
        guard read == errSecSuccess else { return .failed(read) }
        guard let value = ((information as? [CFString: Any])?[kSecCodeInfoStatus] as? NSNumber)?.uint32Value else {
            return .failed(errSecCSInternalError)
        }
        return .status(value)
    }

    /// Accepts connections from the app and answers its requests.
    final class Listener: NSObject, NSXPCListenerDelegate, SignatureServiceProtocol {
        /// The requirement that a caller must satisfy.
        let callerRequirement: String

        init(callerRequirement: String) {
            self.callerRequirement = callerRequirement
        }

        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            // The connection is invalidated if the caller doesn't satisfy the requirement.
            connection.setCodeSigningRequirement(callerRequirement)
            connection.exportedInterface = NSXPCInterface(with: SignatureServiceProtocol.self)
            connection.exportedObject = self
            connection.activate()
            return true
        }

        func examine(_ request: Data, withReply reply: @escaping (Data?) -> Void) {
            reply(SignatureService.examine(request))
        }
    }

    // MARK: - Client

    /// Why the app got no answer from the service.
    enum Failure: Error, Hashable, Sendable, CustomStringConvertible {
        /// The connection failed, for example because the service couldn't start
        /// or doesn't satisfy its requirement.
        case connection(domain: String, code: Int)
        /// The service didn't answer in time.
        case timedOut
        /// The service refused the request.
        case refused
        /// The reply couldn't be read.
        case malformedReply

        var description: String {
            switch self {
            case .connection(let domain, let code):
                return "the connection to the signature service failed (\(domain) \(code))"
            case .timedOut:
                return "the signature service didn't answer in time"
            case .refused:
                return "the signature service refused the request"
            case .malformedReply:
                return "the signature service's reply couldn't be read"
            }
        }
    }

    /// A connection to the service, for one admission.
    final class Session {
        private let connection: NSXPCConnection
        private let timeout: DispatchTimeInterval

        /// Connects to the service in the app bundle, which must satisfy `requirement`.
        convenience init(
            requirement: String = CodeRequirement.signatureService,
            timeout: DispatchTimeInterval = .seconds(3)
        ) {
            self.init(
                connection: NSXPCConnection(serviceName: SignatureService.bundleIdentifier),
                requirement: requirement,
                timeout: timeout
            )
        }

        /// Uses `connection`, whose peer must satisfy `requirement`.
        init(connection: NSXPCConnection, requirement: String, timeout: DispatchTimeInterval) {
            self.connection = connection
            self.timeout = timeout
            connection.setCodeSigningRequirement(requirement)
            connection.remoteObjectInterface = NSXPCInterface(with: SignatureServiceProtocol.self)
            connection.activate()
        }

        deinit {
            connection.invalidate()
        }

        /// Sends a request and waits for the reply, blocking the calling thread.
        func examine(_ request: Request) -> Result<Reply, Failure> {
            guard let data = try? JSONEncoder().encode(request) else { return .failure(.refused) }
            let answer = Answer()
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                let error = error as NSError
                answer.finish(.failure(.connection(domain: error.domain, code: error.code)))
            }
            guard let service = proxy as? SignatureServiceProtocol else {
                return .failure(
                    .connection(domain: NSCocoaErrorDomain, code: CocoaError.Code.xpcConnectionInvalid.rawValue)
                )
            }
            service.examine(data) { reply in
                guard let reply else { return answer.finish(.failure(.refused)) }
                guard let decoded = try? JSONDecoder().decode(Reply.self, from: reply) else {
                    return answer.finish(.failure(.malformedReply))
                }
                answer.finish(.success(decoded))
            }
            return answer.wait(timeout: timeout)
        }

        /// The first result that arrives, from the reply or from the error handler,
        /// or a timeout once the wait expires.
        final class Answer: @unchecked Sendable {
            private let lock = NSLock()
            private let semaphore = DispatchSemaphore(value: 0)
            private var result: Result<Reply, Failure>?
            /// Runs after the wait expires and before the answer is settled, for tests.
            var afterExpiry: () -> Void = {}

            func finish(_ result: Result<Reply, Failure>) {
                lock.lock()
                defer { lock.unlock() }
                guard self.result == nil else { return }
                self.result = result
                semaphore.signal()
            }

            func wait(timeout: DispatchTimeInterval) -> Result<Reply, Failure> {
                guard semaphore.wait(timeout: .now() + timeout) == .success else {
                    // A reply can still arrive and store a result before this takes the lock.
                    // The wait has expired, so the answer is a timeout whatever arrived.
                    afterExpiry()
                    lock.lock()
                    defer { lock.unlock() }
                    result = .failure(.timedOut)
                    return .failure(.timedOut)
                }
                lock.lock()
                defer { lock.unlock() }
                return result ?? .failure(.timedOut)
            }
        }
    }
}

/// Runs the app's checks through the signature service.
///
/// The app reads parent process IDs itself, which App Sandbox allows.
/// The service checks requirements and reads the status;
/// a failure to reach it fails the check, so the client gets the dialog.
final class SignatureServiceVerifier: CodeVerifying {
    private let session: () -> SignatureService.Session
    private lazy var connection = session()
    /// The status that the service read with each requirement check, by token.
    private var statuses: [AuditToken: SignatureService.StatusRead] = [:]
    /// Why the service gave no answer for a token.
    private var failures: [AuditToken: InvalidSignatureCause] = [:]

    init(session: @escaping () -> SignatureService.Session = { SignatureService.Session() }) {
        self.session = session
    }

    func parentProcessID(of pid: pid_t) -> pid_t? {
        ProcessInspection.parentProcessID(of: pid)
    }

    func check(_ token: AuditToken, requirement: String) -> RequirementCheck {
        switch connection.examine(SignatureService.Request(token: token, requirement: requirement)) {
        case .success(let reply):
            statuses[token] = reply.status
            return reply.requirement.check
        case .failure(let failure):
            let cause = InvalidSignatureCause.service(failure.description)
            failures[token] = cause
            return .failed(cause)
        }
    }

    func dynamicStatus(of token: AuditToken) -> Result<UInt32, InvalidSignatureCause> {
        if statuses[token] == nil, failures[token] == nil {
            // The checks read the status with a requirement; ask with one that every process satisfies.
            _ = check(token, requirement: "always")
        }
        switch statuses[token] {
        case .status(let status):
            return .success(status)
        case .failed(let status):
            return .failure(.unexamined(status))
        case nil:
            return .failure(failures[token] ?? .unexamined(errSecCSInternalError))
        }
    }
}
