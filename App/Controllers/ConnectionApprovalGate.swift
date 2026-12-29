import MCP

import struct Foundation.UUID
import struct os.OSAllocatedUnfairLock

/// The approval state of one MCP connection.
///
/// The SDK runs each request in its own task
/// and returns from `Server.start(transport:initializeHook:)`
/// before the client sends `initialize`.
/// A client can send other requests before `initialize`,
/// or while its `initialize` waits for the user to decide.
/// The gate records the decision so that handlers can refuse those requests.
actor ConnectionApprovalGate {
    private enum State {
        case pending
        case deciding
        case approved
        case denied
    }

    private var state = State.pending

    /// Asks for a decision on the first `initialize` of the connection.
    ///
    /// Only the first call runs `decide`.
    /// Later calls throw without asking,
    /// whether the first decision is pending, approved, or denied.
    ///
    /// - Returns: What `decide` returned for an approved connection.
    /// - Throws: `MCPError.connectionClosed` if `decide` denies the connection by returning `nil`,
    ///   or `MCPError.invalidRequest` if a decision was already requested.
    @discardableResult
    func approve<Admission: Sendable>(using decide: @Sendable () async -> Admission?) async throws -> Admission {
        guard state == .pending else {
            throw MCPError.invalidRequest("Connection approval was already requested")
        }

        state = .deciding
        let admission = await decide()
        state = admission != nil ? .approved : .denied

        guard let admission else {
            throw MCPError.connectionClosed
        }
        return admission
    }

    /// Asks for a yes-or-no decision on the first `initialize` of the connection.
    /// See ``approve(using:)-(()->Admission?)``.
    func approve(using decide: @Sendable () async -> Bool) async throws {
        try await approve { await decide() ? () : nil }
    }

    /// Whether the user approved the connection.
    var isApproved: Bool {
        state == .approved
    }

    /// Throws unless the user approved the connection.
    func requireApproval() throws {
        guard isApproved else {
            throw MCPError.invalidRequest("Connection is not approved")
        }
    }
}

/// The tool calls that one MCP connection runs, so that its end cancels them.
///
/// `MCP.Server.stop()` ends the message loop, but not the handlers that already run.
/// Without this, a confirmation window stays open for a client that is gone, and its button still acts.
final class ConnectionToolCalls: Sendable {
    private struct State {
        var isClosed = false
        var tasks: [UUID: Task<CallTool.Result, any Error>] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Runs a call in a task that ``close()`` cancels.
    ///
    /// - Throws: `CancellationError` without running `operation` if the connection is closed already.
    func run(_ operation: @escaping @Sendable () async throws -> CallTool.Result) async throws -> CallTool.Result {
        let id = UUID()
        let task = state.withLock { state -> Task<CallTool.Result, any Error>? in
            guard !state.isClosed else { return nil }
            let task = Task { try await operation() }
            state.tasks[id] = task
            return task
        }
        guard let task else { throw CancellationError() }
        defer { state.withLock { _ = $0.tasks.removeValue(forKey: id) } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels the calls that run, and refuses later ones. It is safe to call more than once.
    func close() {
        let tasks = state.withLock { state in
            state.isClosed = true
            return Array(state.tasks.values)
        }
        for task in tasks {
            task.cancel()
        }
    }
}

extension MCP.Client.Info {
    /// The name that the client gives for itself in `initialize`: its title, or else its name.
    /// Any process can choose it.
    var reportedName: String { title ?? name }
}

extension ClientAdmission {
    /// Returns the client that tool calls show, from what it sent in `initialize`.
    func toolCallClient(for clientInfo: MCP.Client.Info) -> ToolCallClient {
        toolCallClient(reportedName: clientInfo.reportedName, claimedName: clientInfo.name)
    }
}

extension MCP.Server {
    /// Starts the server and registers handlers
    /// only after the user approves the connection.
    ///
    /// - Parameters:
    ///   - transport: The transport for the connection.
    ///   - gate: The approval state of the connection.
    ///   - approve: Asks the user to approve the client. Runs at most once.
    ///   - registerHandlers: Registers the handlers. Runs only after approval.
    func start(
        transport: any Transport,
        gate: ConnectionApprovalGate,
        approve: @escaping @Sendable (Client.Info) async -> Bool,
        registerHandlers: @escaping @Sendable () async -> Void
    ) async throws {
        try await start(
            transport: transport,
            gate: gate,
            admit: { await approve($0) ? () : nil },
            registerHandlers: { _ in await registerHandlers() }
        )
    }

    /// Starts the server and registers handlers
    /// only after the user approves the connection,
    /// and gives the handlers what the approval returned.
    ///
    /// The admission can hold what the client says about itself in `initialize`, such as its name,
    /// but nothing from the client's other requests.
    ///
    /// - Parameters:
    ///   - transport: The transport for the connection.
    ///   - gate: The approval state of the connection.
    ///   - admit: Asks the user to approve the client,
    ///     and returns how iMCP admitted it, or `nil` to deny it. Runs at most once.
    ///   - registerHandlers: Registers the handlers for the admission. Runs only after approval.
    func start<Admission: Sendable>(
        transport: any Transport,
        gate: ConnectionApprovalGate,
        admit: @escaping @Sendable (Client.Info) async -> Admission?,
        registerHandlers: @escaping @Sendable (Admission) async -> Void
    ) async throws {
        try await start(transport: transport) { clientInfo, _ in
            let admission = try await gate.approve { await admit(clientInfo) }
            await registerHandlers(admission)
        }
    }

    /// Sends `notification` only if the user approved the connection.
    ///
    /// A connection that waits for approval has no handlers,
    /// so it must not learn that iMCP's tools changed.
    ///
    /// - Returns: Whether the server sent the notification.
    @discardableResult
    func notify<N: MCP.Notification>(
        _ notification: Message<N>,
        ifApprovedBy gate: ConnectionApprovalGate
    ) async throws -> Bool {
        guard await gate.isApproved else { return false }
        try await notify(notification)
        return true
    }

    /// Registers a handler that refuses requests
    /// until the user approves the connection.
    @discardableResult
    func withApprovedMethodHandler<M: Method>(
        _ type: M.Type,
        gate: ConnectionApprovalGate,
        handler: @escaping @Sendable (M.Parameters) async throws -> M.Result
    ) -> Self {
        withMethodHandler(type) { parameters in
            try await gate.requireApproval()
            return try await handler(parameters)
        }
    }

    /// Registers the handler for tool calls,
    /// which refuses them until the user approves the connection,
    /// and runs `handler` with the connection and `client` in ``ToolCallContext``.
    /// Closing `calls` cancels the calls that run.
    @discardableResult
    func withToolCallHandler(
        gate: ConnectionApprovalGate,
        connectionID: UUID,
        client: ToolCallClient,
        calls: ConnectionToolCalls,
        handler: @escaping @Sendable (CallTool.Parameters) async throws -> CallTool.Result
    ) -> Self {
        withApprovedMethodHandler(CallTool.self, gate: gate) { parameters in
            try await ToolCallContext.withCall(connectionID: connectionID, client: client) {
                try await calls.run { try await handler(parameters) }
            }
        }
    }
}
