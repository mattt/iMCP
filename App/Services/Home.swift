import AppKit
import CryptoKit
import Logging
import MCP
import Network
import OSLog
import SwiftUI
import UniformTypeIdentifiers
import dnssd

/// Serves the Home tools by proxying to the Catalyst helper that holds HomeKit access.
///
/// HomeKit is not available to native macOS apps,
/// so the helper runs as a separate Catalyst app,
/// which developers build and sign with `Scripts/install-helper.sh`,
/// and implements the same tool definitions from `HomeTools`.
/// This service launches the helper if it isn't running, finds it with Bonjour,
/// connects to it over the loopback interface with TLS
/// that uses the key that iMCP sent when it paired with the helper,
/// and forwards each call as an MCP `tools/call` request.
/// See `HomeHelperPairing` for how iMCP pairs with the helper.
///
/// The helper makes whatever change it receives,
/// so iMCP asks the person to approve each change before it sends the call.
/// The shared service, which asks in a window, is declared in `HomeService+Shared.swift`.
actor HomeService: Service, HomeBackend {
    /// Thrown when iMCP isn't paired with the helper, or the helper rejects iMCP's key or code.
    enum PairingError: ClientReadableError {
        /// iMCP has no key.
        case missing
        /// The helper rejected iMCP's key, or it shows a code because it isn't paired.
        case rejected
        /// The helper rejected the pairing code.
        case codeRejected

        var errorDescription: String? {
            switch self {
            case .missing:
                "iMCP isn't paired with iMCP Helper. Choose Pair… in Settings > Home, then enter the code from the helper's window."
            case .rejected:
                "iMCP Helper no longer recognizes iMCP. In Settings > Home, click Pair…, then enter the code shown in iMCP Helper."
            case .codeRejected:
                "That code didn't work. Check the code shown in iMCP Helper, then try again."
            }
        }
    }

    /// What a connection to the helper is for.
    enum ConnectionPurpose: Sendable {
        /// Serve tool calls, with the key from pairing.
        case serve
        /// Send a new key over a pairing connection, with the key derived from the code.
        case pair(SymmetricKey)

        var isPairing: Bool {
            if case .pair = self { return true }
            return false
        }
    }

    private static let outdatedHelperMessage =
        "iMCP Helper doesn't match this version of iMCP. Quit iMCP Helper, then rebuild it with Scripts/install-helper.sh."

    private let log = os.Logger.service("home")
    private let helperURL: URL?
    private let keyStore: any HomeHelperKeyStore
    /// A key that iMCP sent while pairing, kept until the helper acknowledges it or a connection uses it,
    /// so a lost acknowledgment doesn't leave the apps with different keys.
    private let pendingKeyStore: any HomeHelperKeyStore
    private let isRunning: @MainActor @Sendable (pid_t) -> Bool
    /// Asks the person to approve each change. Without one, every change is refused.
    private let confirmer: (any OutboundConfirming)?
    private var client: MCP.Client?
    private var connection: NWConnection?
    private var connecting: Task<Void, Error>?
    private var authorized = false
    private var helperPID: pid_t?
    /// The pairing in progress; each pairing waits for the one before it.
    private var pairing: Task<Void, Error>?

    /// Creates a service that uses `helperURL` instead of the helper that the user chose,
    /// and keeps its pairing keys in `keyStore` and `pendingKeyStore`.
    /// `isRunning` tells whether the helper process with a given ID still runs.
    /// `confirmer` asks the person to approve each change; without one, changes are refused.
    init(
        helperURL: URL? = nil,
        keyStore: any HomeHelperKeyStore = HomeHelperPairing.Keychain.app,
        pendingKeyStore: any HomeHelperKeyStore = HomeHelperPairing.Keychain.appPending,
        isRunning: @escaping @MainActor @Sendable (pid_t) -> Bool = { pid in
            NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
        },
        confirmer: (any OutboundConfirming)? = nil
    ) {
        self.helperURL = helperURL
        self.keyStore = keyStore
        self.pendingKeyStore = pendingKeyStore
        self.isRunning = isRunning
        self.confirmer = confirmer
    }

    // MARK: - Service

    nonisolated var tools: [Tool] { return HomeTools.tools(backend: self) }

    var isActivated: Bool { authorized && connection?.state == .ready }

    func activate() async throws {
        if isActivated { return }
        if let connecting { return try await connecting.value }
        let task = Task { try await self.connect() }
        connecting = task
        defer { connecting = nil }
        try await task.value
    }

    /// Switches an active Home service to a newly chosen helper.
    /// Quits the running helper, then reconnects,
    /// which launches the chosen one.
    func useChosenHelper() async throws {
        // The connection ends when the helper quits, but the service is still in use.
        guard authorized else { return }
        if let helperPID { try await quitHelper(pid: helperPID) }
        helperPID = nil
        try await connect()
    }

    /// Reconnects with the pairing key in the keychain.
    func reconnect() async throws {
        try await connect()
    }

    /// Pairs with the helper that shows `code`:
    /// sends a new key over a pairing connection and saves the key once the helper accepts it.
    /// Pairings run one at a time, so iMCP can't save a key that the helper didn't accept.
    /// Call `activate()` or `reconnect()` afterward to connect with the key.
    func pair(code: String) async throws {
        let previous = pairing
        let task = Task {
            _ = await previous?.result
            try await self.pairNow(code: code)
        }
        pairing = task
        try await task.value
    }

    private func pairNow(code: String) async throws {
        let pid = try await launchHelper(overrideURL: helperURL, activates: true)
        helperPID = pid
        let parameters = try HomeHelperPairing.pairingParameters(code: code)
        let paired: HelperCandidate
        do {
            (paired, _) = try await connectToHelper(
                pid: pid,
                parameters: [parameters],
                purpose: .pair(HomeHelperPairing.generateKey())
            )
        } catch PairingError.rejected {
            throw PairingError.codeRejected
        }
        // The helper listens with the key once the pairing connection ends.
        // Until it advertises that, a connection would count as a rejected key.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            let candidates = await HelperResolution.discover(until: min(clock.now + .seconds(1), deadline))
            if candidates.contains(where: { $0.processID == paired.processID && !$0.isPairing }) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw HomeError(
            "iMCP Helper accepted the pairing but didn't finish it. Check iMCP Helper, then turn Home off and on again."
        )
    }

    /// Quits a helper and waits until it has exited,
    /// so a reconnect doesn't find it instead of the chosen one.
    @MainActor
    private func quitHelper(pid: pid_t) async throws {
        guard let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated else {
            return
        }
        application.terminate()
        for _ in 0 ..< 50 {
            if application.isTerminated { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        application.forceTerminate()
        for _ in 0 ..< 20 {
            if application.isTerminated { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HomeError("The previous iMCP Helper didn't quit. Quit it, then turn Home off and on again.")
    }

    // MARK: - HomeBackend

    /// Calls `tool` in the helper.
    ///
    /// A change needs the person's approval first.
    /// A change with too many parts, or with arguments that the helper would refuse,
    /// is refused before anything is looked up.
    /// Then this connects before it asks, so that the person isn't asked about a change
    /// that can't be sent, and so that the window can name what the change refers to.
    func call(_ tool: String, _ input: [String: Value]) async throws -> Value {
        guard !isRead(tool) else {
            try await activate()
            return try await send(tool, input)
        }
        guard let confirmer else {
            throw HomeError("iMCP can't ask you to approve changes to your home, so nothing was changed.")
        }
        guard let definition = tools.first(where: { $0.name == tool }) else {
            throw HomeError("Unknown Home tool: \(tool)")
        }
        try HomeConfirmation.checkItemCount(of: input)
        try HomeInput.validate(input, schema: definition.inputSchema)
        try await activate()
        let request = try HomeConfirmation.request(
            tool: tool,
            input: input,
            names: try await HomeConfirmation.names(for: input) { try await call($0, $1) },
            clientName: ToolCallContext.clientName
        )
        return try await HomeConfirmation.approve(
            request,
            tool: tool,
            confirmer: confirmer,
            connect: { try await activate() },
            areWritesEnabled: { areWritesEnabled() },
            send: { try await send(tool, input) }
        )
    }

    /// Sends a call to the connected helper, and reconnects for a read whose connection was lost.
    private func send(_ tool: String, _ input: [String: Value]) async throws -> Value {
        guard let active = client else { throw HomeError("iMCP Helper is not connected.") }
        do {
            return try await forward(active, over: connection, tool, input)
        } catch let error as HomeError {
            throw error
        } catch {
            if client === active {
                authorized = false
                client = nil
                connection?.cancel()
                connection = nil
                await active.disconnect()
            }
            // A lost response does not prove that a write failed. Never duplicate a write.
            guard isRead(tool) else {
                // A failure to reconnect must not hide that the write may have completed.
                try? await activate()
                throw HomeError(
                    "The iMCP Helper connection was lost. The write may have completed. Inspect the home before retrying."
                )
            }
            try await activate()
            guard let client else { throw HomeError("iMCP Helper could not reconnect.") }
            return try await forward(client, over: connection, tool, input)
        }
    }

    /// Whether `tool` only reads. An unknown tool counts as a change.
    private func isRead(_ tool: String) -> Bool {
        tools.first(where: { $0.name == tool })?.annotations.readOnlyHint == true
    }

    // MARK: - Connection

    /// Calls `tool` through `client`, and throws when `connection`, which it uses, is lost during the call.
    func forward(
        _ client: MCP.Client,
        over connection: NWConnection?,
        _ tool: String,
        _ input: [String: Value]
    ) async throws -> Value {
        let monitor = Task {
            guard let connection else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                switch connection.state {
                case .failed, .cancelled, .waiting:
                    await client.disconnect()
                    return
                default: break
                }
            }
        }
        defer { monitor.cancel() }
        let result = try await client.callTool(name: tool, arguments: input)
        let texts = result.content.compactMap { item -> String? in
            if case .text(let text, _, _) = item { return text }
            return nil
        }
        if result.isError == true { throw HomeError(texts.joined(separator: "\n")) }
        guard let text = texts.first, let data = text.data(using: .utf8) else {
            throw HomeError("iMCP Helper returned no JSON text.")
        }
        do { return try JSONDecoder().decode(Value.self, from: data) } catch {
            throw HomeError("iMCP Helper returned invalid JSON: \(error.localizedDescription)")
        }
    }

    private func connect() async throws {
        authorized = false
        let old = client
        client = nil
        connection?.cancel()
        connection = nil
        await old?.disconnect()
        let hasKey = try keyStore.read() != nil || pendingKeyStore.read() != nil
        // Launch the helper even without a key, and bring it forward, so its window shows the code.
        let pid = try await launchHelper(overrideURL: helperURL, activates: !hasKey)
        helperPID = pid
        try await connect(toHelperWithPID: pid)
    }

    /// Connects to the running helper with `pid`, or to another helper on this Mac,
    /// with the saved key or a pending key.
    func connect(toHelperWithPID pid: pid_t) async throws {
        try await connectWithSavedKeys { keys in
            let (candidate, index) = try await self.connectToHelper(
                pid: pid,
                parameters: keys.map(HomeHelperPairing.parameters(key:)),
                purpose: .serve
            )
            return (index, candidate.processID == pid)
        }
    }

    /// Connects with the saved key and the pending key, which the helper may have stored
    /// although its acknowledgment was lost.
    /// `connect` tries the keys in order with each helper, the chosen one first,
    /// and returns the index of the key that worked and whether the chosen helper accepted it.
    /// Promotes a pending key that a connection uses.
    /// Deletes the pending key only when the chosen helper still accepts the saved key,
    /// not when another helper does.
    func connectWithSavedKeys(_ connect: ([SymmetricKey]) async throws -> (index: Int, chosen: Bool)) async throws {
        let key = try keyStore.read()
        let pending = try pendingKeyStore.read()
        let keys = [key, pending].compactMap { $0 }
        guard !keys.isEmpty else { throw PairingError.missing }
        let (index, chosen) = try await connect(keys)
        if let pending, index == keys.count - 1 {
            try keyStore.save(pending)
            try? pendingKeyStore.delete()
        } else if pending != nil, chosen {
            try? pendingKeyStore.delete()
        }
    }

    /// Connects to the helper with `pid` or, failing that, to another helper on this Mac.
    /// Tries each of `parameters` with one helper before the next helper.
    /// Returns the advertisement that it connected to and the index of the parameters that worked.
    @discardableResult
    private func connectToHelper(
        pid: pid_t,
        parameters: [NWParameters],
        purpose: ConnectionPurpose
    ) async throws -> (HelperCandidate, Int) {
        // One deadline bounds discovery, resolution, and every connection attempt.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        var log = HelperAttemptLog()
        repeat {
            try await checkHelperIsRunning(pid)
            // Discover each time, because a new pairing code moves the helper to a new port.
            let candidates = await HelperResolution.discover(until: deadline)
            // Try the helper that iMCP launched or found running first, then any other.
            // Only the TLS handshake decides whether a helper can be trusted.
            let ordered = candidates.filter { $0.processID == pid } + candidates.filter { $0.processID != pid }
            var chosenAttempts: [HelperAttempt] = []
            var otherAttempts: [String: HelperAttempt] = [:]
            for candidate in ordered where clock.now < deadline {
                // Don't try a code again with a helper that rejected it, so it doesn't count as another failure.
                if candidate.processID != pid, log.others[candidate.name] == .rejected { continue }
                var attempt: HelperAttempt
                if candidate.protocolVersion != HomeHelperPairing.protocolVersion {
                    attempt = .outdated
                } else if candidate.isPairing != purpose.isPairing {
                    // A helper that shows a code accepts only pairing, and a paired helper only its key.
                    attempt = .rejected
                } else {
                    attempt = .rejected
                    for (index, parameters) in parameters.enumerated() where clock.now < deadline {
                        do {
                            try await connect(
                                to: .hostPort(host: .ipv4(.loopback), port: candidate.port),
                                parameters: parameters,
                                deadline: deadline,
                                purpose: purpose
                            )
                            return (candidate, index)
                        } catch let error as HomeError {
                            // The handshake succeeded, so this is a paired helper, and its error stands.
                            throw error
                        } catch PairingError.rejected {
                            continue
                        } catch {
                            // The helper didn't answer, so try it again in the next pass.
                            attempt = .unavailable
                            break
                        }
                    }
                }
                if candidate.processID == pid {
                    chosenAttempts.append(attempt)
                } else {
                    otherAttempts[candidate.name] = attempt
                }
            }
            log.record(chosen: chosenAttempts, others: otherAttempts)
            try await checkHelperIsRunning(pid)
            if let failure = log.failure(deadlinePassed: false) { throw failure }
            try await Task.sleep(until: min(clock.now + .milliseconds(250), deadline), clock: clock)
        } while clock.now < deadline
        // Decide from the stored results instead of starting a pass after the deadline.
        throw log.failure(deadlinePassed: true) ?? HomeError("iMCP Helper didn't accept a connection.")
    }

    /// The latest results from each helper during one connection operation.
    struct HelperAttemptLog {
        /// The chosen helper's latest results, kept while it briefly stops advertising,
        /// as it does when the user makes a new code.
        private(set) var chosen: [HelperAttempt] = []
        /// Other helpers' latest results by Bonjour service name.
        private(set) var others: [String: HelperAttempt] = [:]

        /// Records one discovery pass.
        /// Results replace older ones from the same helper, and helpers that didn't appear keep theirs.
        mutating func record(chosen roundChosen: [HelperAttempt], others roundOthers: [String: HelperAttempt]) {
            if !roundChosen.isEmpty { chosen = roundChosen }
            others.merge(roundOthers) { _, new in new }
        }

        func failure(deadlinePassed: Bool) -> Error? {
            HomeService.connectionFailure(
                chosen.map { (chosen: true, attempt: $0) } + others.values.map { (chosen: false, attempt: $0) },
                deadlinePassed: deadlinePassed
            )
        }
    }

    /// What happened when iMCP tried one helper advertisement.
    enum HelperAttempt: Equatable {
        /// The helper doesn't declare the current protocol version.
        case outdated
        /// The helper failed the TLS handshake, so its pairing code differs.
        case rejected
        /// The helper refused the connection or didn't answer.
        case unavailable
    }

    /// Chooses the error to report after no helper accepted a connection,
    /// or returns nil to keep looking.
    /// The results from the chosen helper decide as soon as all of them are final,
    /// and at the deadline if it advertised at all;
    /// other helpers' results decide only at the deadline, and only if it didn't.
    /// Then an outdated helper comes first, because a helper from before pairing
    /// doesn't advertise its process ID, so it may be the chosen one.
    nonisolated static func connectionFailure(
        _ attempts: [(chosen: Bool, attempt: HelperAttempt)],
        deadlinePassed: Bool
    ) -> Error? {
        let chosen = attempts.filter(\.chosen).map(\.attempt)
        if !chosen.isEmpty, !chosen.contains(.unavailable) {
            return chosen.contains(.rejected) ? PairingError.rejected : HomeError(outdatedHelperMessage)
        }
        guard deadlinePassed else { return nil }
        if chosen.isEmpty {
            let others = attempts.map(\.attempt)
            if others.contains(.outdated) { return HomeError(outdatedHelperMessage) }
            if others.contains(.rejected) { return PairingError.rejected }
        } else if chosen.contains(.rejected) {
            return PairingError.rejected
        } else if chosen.contains(.outdated) {
            return HomeError(outdatedHelperMessage)
        }
        if attempts.isEmpty {
            return HomeError(
                "iMCP Helper didn't appear on this Mac. Check its window, and allow it in System Settings > Privacy & Security > Local Network."
            )
        }
        return HomeError(
            "iMCP Helper did not accept a local connection within 15 seconds. Check its status window, then retry."
        )
    }

    /// Whether a connection failed its TLS handshake, which means the pairing codes differ.
    private nonisolated static func failedHandshake(_ state: NWConnection.State) -> Bool {
        switch state {
        case .waiting(.tls), .failed(.tls): true
        default: false
        }
    }

    /// Connects to one helper.
    /// The TLS handshake and `initialize` must finish by `deadline`;
    /// the first HomeKit read, or the pairing request, then has its own limit.
    func connect(
        to endpoint: NWEndpoint,
        parameters: NWParameters,
        deadline: ContinuousClock.Instant,
        purpose: ConnectionPurpose = .serve
    ) async throws {
        let connection = NWConnection(to: endpoint, using: parameters)
        let transport = HomeHelperTransport(connection: connection)
        let client = MCP.Client(name: "iMCP", version: Bundle.main.shortVersionString ?? "unknown")
        let timeout = Task { () -> Bool in
            // NetworkTransport waits indefinitely in NWConnection.waiting.
            // Retry refused connections while the helper starts.
            let clock = ContinuousClock()
            // A peer that doesn't finish the TLS handshake in five seconds isn't a working helper.
            let handshakeDeadline = min(clock.now + .seconds(5), deadline)
            while clock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
                if case .waiting = connection.state { break }
                if clock.now >= handshakeDeadline, connection.state != .ready { break }
            }
            let failedHandshake = Self.failedHandshake(connection.state)
            connection.cancel()
            await client.disconnect()
            return failedHandshake
        }
        defer { timeout.cancel() }
        var probe: Task<Bool, Never>?
        defer { probe?.cancel() }
        do {
            let result = try await client.connect(transport: transport)
            guard result.serverInfo.name == "iMCP Helper" else {
                throw HomeError("The selected endpoint is not iMCP Helper.")
            }
            // Network.framework also accepts its default PSK suites, which lack forward secrecy.
            // Checking after initialize is enough: initialize carries nothing secret,
            // a peer needs the key to finish the handshake,
            // and the TLS 1.2 Finished message covers the offered suites, so this isn't a downgrade path.
            guard HomeHelperPairing.usesCipherSuite(connection) else {
                throw HomeError(
                    "iMCP Helper didn't use an ECDHE-PSK cipher suite. Rebuild it with Scripts/install-helper.sh."
                )
            }
            // Only a helper with the key or code gets past the handshake and initialize.
            // Its first HomeKit read can wait for a person to answer the HomeKit prompt,
            // which the helper ends after 10 seconds, so it has its own limit, not the shared deadline.
            timeout.cancel()
            _ = await timeout.value
            let limit = purpose.isPairing ? Self.pairingLimit : Self.firstReadLimit
            probe = Task {
                do { try await Task.sleep(for: limit) } catch { return false }
                connection.cancel()
                await client.disconnect()
                return true
            }
            switch purpose {
            case .serve:
                _ = try await forward(client, over: connection, "homes_list", [:])
                self.client = client
                self.connection = connection
                authorized = true
                log.info("Connected to iMCP Helper")
            case .pair(let key):
                // Keep the key as pending first, so iMCP can still use it if the acknowledgment is lost.
                try pendingKeyStore.save(key)
                do {
                    let data = key.withUnsafeBytes { Data($0) }
                    _ = try await client.send(HomeHelperPairing.Pair.request(.init(key: data))).value
                } catch {
                    // Only an explicit refusal says that the helper didn't keep the key.
                    // After a send error or a lost answer, iMCP keeps the key as pending.
                    if case MCPError.serverError(HomeHelperPairing.refusalCode, _) = error {
                        try? pendingKeyStore.delete()
                    }
                    throw HomeError("iMCP Helper didn't accept the pairing: \(error.localizedDescription)")
                }
                // The helper stored the key before it responded.
                try keyStore.save(key)
                try? pendingKeyStore.delete()
                connection.cancel()
                await client.disconnect()
                log.info("Paired with iMCP Helper")
            }
        } catch {
            let failedHandshake = Self.failedHandshake(connection.state)
            timeout.cancel()
            let timedOutInHandshake = await timeout.value
            probe?.cancel()
            let timedOutInFirstRead = await probe?.value ?? false
            connection.cancel()
            await client.disconnect()
            if failedHandshake || timedOutInHandshake { throw PairingError.rejected }
            if timedOutInFirstRead {
                throw HomeError(
                    purpose.isPairing
                        ? "iMCP Helper didn't answer the pairing request. Check its window, then try again."
                        : "iMCP Helper didn't answer within 20 seconds. Check its window for HomeKit access, then retry."
                )
            }
            throw error
        }
    }

    /// How long the pairing request can take after the handshake.
    private static let pairingLimit = Duration.seconds(5)

    /// How long the first HomeKit read through a paired helper can take.
    private static let firstReadLimit = Duration.seconds(20)

    // MARK: - Helper Launch

    @MainActor
    private func checkHelperIsRunning(_ pid: pid_t) throws {
        guard pid > 0, isRunning(pid) else {
            throw HomeError(
                "iMCP Helper exited before the connection was ready. Check its crash report in Console, then retry."
            )
        }
    }

    private static let bookmarkKey = "homeHelperBookmark"

    /// The helper chosen in the open panel, if its bookmark still resolves.
    @MainActor
    private func chosenHelperURL() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    /// The helper that iMCP would launch now, or nil if none is installed.
    @MainActor
    func helperLocation() -> URL? {
        let chosen = chosenHelperURL()
        let accessing = chosen?.startAccessingSecurityScopedResource() ?? false
        defer { if accessing { chosen?.stopAccessingSecurityScopedResource() } }
        return HomeHelperLocator.resolve(
            chosen: chosen,
            installed: HomeHelperLocator.installLocations,
            registered: NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: HomeHelperLocator.defaultBundleIdentifier
            ),
            embedded: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/iMCP Helper.app"),
            isHelper: HomeHelperLocator.isHelper(at:)
        )
    }

    /// Asks the user to choose iMCP Helper.app and remembers the choice.
    /// Returns nil when the user cancels.
    @MainActor
    func chooseHelper() throws -> URL? {
        let panel = NSOpenPanel()
        panel.message =
            "Choose iMCP Helper.app. To build it, run Scripts/install-helper.sh from the iMCP repository."
        panel.prompt = "Use Helper"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard HomeHelperLocator.isHelper(at: url) else {
            throw HomeError(
                "\(url.lastPathComponent) isn't iMCP Helper. Build the helper with Scripts/install-helper.sh, then choose it."
            )
        }
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
        return url
    }

    /// Asks for the helper when the user turns Home on and none is installed.
    /// Tool calls and reconnects never show the panel.
    /// Returns false when the user cancels.
    @MainActor
    func promptForHelperIfMissing() throws -> Bool {
        if helperLocation() != nil { return true }
        return try chooseHelper() != nil
    }

    // MARK: - Pairing

    /// Whether iMCP has a pairing key for the helper.
    nonisolated func hasPairingKey() -> Bool {
        (try? keyStore.read()) != nil || (try? pendingKeyStore.read()) != nil
    }

    /// Shows the pairing window, and pairs with each code that the user enters
    /// until the helper accepts one.
    /// Returns false when the user cancels.
    @MainActor
    func pairAskingUser(message: String) async -> Bool {
        await PairingWindow.run(
            message: message,
            pair: { code in try await self.pair(code: code) },
            showHelper: { await self.showHelper() }
        )
    }

    /// The pairing that an `imcp://pair` URL started, which later opens of the URL share.
    @MainActor private static var urlPairing: Task<Void, Never>?

    /// Opens the pairing window for `imcp://pair`, as Pair… in Settings does,
    /// and reconnects if Home is on.
    /// Repeated opens share one pairing, so one result reconnects at most once.
    @MainActor
    func pairFromURL() async {
        if let pairing = Self.urlPairing {
            PairingWindow.bringToFront()
            return await pairing.value
        }
        let pairing = Task { @MainActor in
            guard await self.pairAskingUser(message: "Enter the code shown in iMCP Helper's window.") else { return }
            if UserDefaults.standard.bool(forKey: "homeEnabled") { try? await self.reconnect() }
        }
        Self.urlPairing = pairing
        await pairing.value
        Self.urlPairing = nil
    }

    /// Turns Home on for the user:
    /// asks for the helper if none is installed,
    /// then asks for a code and pairs until the helper accepts iMCP's key.
    /// Tool calls and reconnects never ask.
    /// Returns false when the user cancels.
    @MainActor
    func activateAskingUser() async throws -> Bool {
        guard try promptForHelperIfMissing() else { return false }
        var message = "Enter the code shown in iMCP Helper's window."
        while true {
            do {
                try await activate()
                return true
            } catch PairingError.missing {
            } catch PairingError.rejected {
                message =
                    "iMCP Helper no longer recognizes iMCP. Enter the code shown in iMCP Helper to pair again."
            }
            guard await pairAskingUser(message: message) else { return false }
        }
    }

    /// Brings the helper's window to the front, launching the helper if needed.
    @MainActor
    func showHelper() async {
        _ = try? await launchHelper(overrideURL: helperURL, activates: true)
    }

    // MARK: - Helper Launch

    /// Returns the process ID of the running helper, after launching it if needed.
    /// With `activates`, also brings the helper to the front.
    @MainActor
    private func launchHelper(overrideURL: URL?, activates: Bool) async throws -> pid_t {
        let url = overrideURL ?? helperLocation()
        let accessing = url?.startAccessingSecurityScopedResource() ?? false
        defer { if accessing { url?.stopAccessingSecurityScopedResource() } }
        if let running = NSWorkspace.shared.runningApplications.first(where: { application in
            !application.isTerminated
                && HomeHelperLocator.isRunningHelper(
                    bundleURL: application.bundleURL,
                    localizedName: application.localizedName,
                    helper: url,
                    isHelper: HomeHelperLocator.isHelper(at:)
                )
        }) {
            // A helper from before pairing doesn't advertise its process ID,
            // so check its Info.plist instead of waiting for its advertisement.
            guard let bundleURL = running.bundleURL else {
                throw HomeError("iMCP can't find the running iMCP Helper's app bundle. Quit iMCP Helper, then retry.")
            }
            guard try HomeHelperLocator.protocolVersion(at: bundleURL) == HomeHelperPairing.protocolVersion else {
                throw HomeError(Self.outdatedHelperMessage)
            }
            if activates {
                // With cooperative activation, the helper comes forward only if iMCP yields to it.
                NSApp.yieldActivation(to: running)
                _ = running.activate(from: .current)
            }
            return running.processIdentifier
        }
        guard let url else {
            throw HomeError(
                "iMCP Helper isn't installed. Build it with Scripts/install-helper.sh, then turn Home on again."
            )
        }
        guard try HomeHelperLocator.protocolVersion(at: url) == HomeHelperPairing.protocolVersion else {
            throw HomeError(Self.outdatedHelperMessage)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        // Xcode's native macOS debugger libraries cannot load in a Catalyst app.
        // Empty values override the launch environment; omitting the keys does not.
        // A sandboxed iMCP can't set the environment, but unsigned Debug builds aren't sandboxed.
        configuration.environment = [
            "DYLD_INSERT_LIBRARIES": "",
            "DYLD_LIBRARY_PATH": "",
            "DYLD_FRAMEWORK_PATH": "",
        ]
        if activates, let identifier = Bundle(url: url)?.bundleIdentifier {
            // Let the helper take activation when it launches and activates itself.
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: identifier)
        }
        let application = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        if activates { _ = application.activate(from: .current) }
        return application.processIdentifier
    }
}

/// A helper's local-only Bonjour advertisement, resolved to its port and TXT record.
struct HelperCandidate: Equatable, Sendable {
    /// The Bonjour service name, which identifies the helper between discovery passes.
    let name: String
    let port: NWEndpoint.Port
    let protocolVersion: Int?
    let processID: pid_t?
    /// Whether the helper shows a pairing code.
    var isPairing = false
}

/// Where iMCP keeps its pairing key.
protocol HomeHelperKeyStore: Sendable {
    func read() throws -> SymmetricKey?
    func save(_ key: SymmetricKey) throws
    func delete() throws
}

extension HomeHelperPairing.Keychain: HomeHelperKeyStore {}

/// Finds and resolves the helpers' local-only Bonjour advertisements.
///
/// `NWBrowser` doesn't report local-only services when it asks for TXT records,
/// so this browses without them and resolves each service with DNS-SD.
@MainActor
final class HelperResolution {
    private let name: String
    private var continuation: CheckedContinuation<HelperCandidate, Error>?

    private init(name: String) { self.name = name }

    /// Browses for helpers on this Mac and resolves each one at the same time.
    /// Waits up to three seconds for the first advertisement, then briefly for others,
    /// and stops at `deadline`.
    static func discover(until deadline: ContinuousClock.Instant) async -> [HelperCandidate] {
        let browser = NWBrowser(for: .bonjour(type: HomeHelperPairing.serviceType, domain: "local."), using: .tcp)
        defer { browser.cancel() }
        browser.start(queue: .main)
        let clock = ContinuousClock()
        let browseDeadline = min(clock.now + .seconds(3), deadline)
        var firstSeen: ContinuousClock.Instant?
        while clock.now < browseDeadline {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
            guard browser.browseResults.contains(where: BonjourDiscovery.isLocal) else { continue }
            if let firstSeen, clock.now - firstSeen >= .milliseconds(300) { break }
            firstSeen = firstSeen ?? clock.now
        }
        let services = browser.browseResults.filter(BonjourDiscovery.isLocal).compactMap {
            result -> (name: String, type: String, domain: String)? in
            guard case .service(let name, let type, let domain, _) = result.endpoint else { return nil }
            return (name, type, domain)
        }
        return await withTaskGroup(of: HelperCandidate?.self) { group in
            for service in services {
                group.addTask {
                    try? await resolve(name: service.name, type: service.type, domain: service.domain, until: deadline)
                }
            }
            var candidates: [HelperCandidate] = []
            for await candidate in group {
                if let candidate { candidates.append(candidate) }
            }
            return candidates
        }
    }

    /// Resolves one service, giving up after five seconds or at `deadline`.
    static func resolve(
        name: String,
        type: String,
        domain: String,
        until deadline: ContinuousClock.Instant = .now + .seconds(5)
    ) async throws -> HelperCandidate {
        let resolution = HelperResolution(name: name)
        var reference: DNSServiceRef?
        defer { if let reference { DNSServiceRefDeallocate(reference) } }
        let timeout = Task {
            try await Task.sleep(until: min(.now + .seconds(5), deadline), clock: .continuous)
            resolution.finish(.failure(HomeError("iMCP Helper's Bonjour service didn't resolve in time.")))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            resolution.continuation = continuation
            let status = DNSServiceResolve(
                &reference,
                0,
                kDNSServiceInterfaceIndexLocalOnly,
                name,
                type,
                domain,
                { _, _, _, error, _, _, port, length, record, context in
                    guard let context else { return }
                    MainActor.assumeIsolated {
                        let resolution = Unmanaged<HelperResolution>.fromOpaque(context).takeUnretainedValue()
                        guard error == kDNSServiceErr_NoError,
                            let port = NWEndpoint.Port(rawValue: UInt16(bigEndian: port))
                        else {
                            resolution.finish(
                                .failure(HomeError("iMCP Helper's Bonjour service didn't resolve (\(error))."))
                            )
                            return
                        }
                        func value(_ key: String) -> String? {
                            var valueLength: UInt8 = 0
                            guard let value = TXTRecordGetValuePtr(length, record, key, &valueLength) else {
                                return nil
                            }
                            let bytes = UnsafeRawBufferPointer(start: value, count: Int(valueLength))
                            return String(decoding: bytes, as: UTF8.self)
                        }
                        resolution.finish(
                            .success(
                                HelperCandidate(
                                    name: resolution.name,
                                    port: port,
                                    protocolVersion: value(HomeHelperPairing.protocolVersionTXTKey).flatMap { Int($0) },
                                    processID: value(HomeHelperPairing.processIDTXTKey).flatMap { pid_t($0) },
                                    isPairing: value(HomeHelperPairing.pairingTXTKey) == "1"
                                )
                            )
                        )
                    }
                },
                Unmanaged.passUnretained(resolution).toOpaque()
            )
            guard status == kDNSServiceErr_NoError, let reference else {
                resolution.finish(.failure(HomeError("iMCP Helper's Bonjour service didn't resolve (\(status)).")))
                return
            }
            let queueStatus = DNSServiceSetDispatchQueue(reference, .main)
            if queueStatus != kDNSServiceErr_NoError {
                resolution.finish(.failure(HomeError("iMCP Helper's Bonjour service didn't resolve (\(queueStatus)).")))
            }
        }
    }

    private func finish(_ result: Result<HelperCandidate, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

// MARK: - Pairing Window

/// A small window for the helper's pairing code.
///
/// It stays at the normal window level, unlike a modal alert,
/// so the helper's window comes in front of it when the user switches to the helper.
/// It opens to the left of the screen's center, where the helper's window opens.
@MainActor
private final class PairingWindow: NSObject, NSWindowDelegate {
    final class Model: ObservableObject {
        @Published var code = ""
        @Published var message: String
        @Published var error: String?
        @Published var isPairing = false

        init(message: String) { self.message = message }
    }

    private static var current: PairingWindow?

    private let model: Model
    private let pair: (String) async throws -> Void
    private let showHelper: () async -> Void
    private var window: NSWindow?
    /// Every caller that waits for this window's result.
    private var continuations: [CheckedContinuation<Bool, Never>] = []

    private init(message: String, pair: @escaping (String) async throws -> Void, showHelper: @escaping () async -> Void)
    {
        model = Model(message: message)
        self.pair = pair
        self.showHelper = showHelper
    }

    /// Shows the window and returns whether the user paired.
    /// If the window is already open, brings it to the front and returns its result.
    static func run(
        message: String,
        pair: @escaping (String) async throws -> Void,
        showHelper: @escaping () async -> Void
    ) async -> Bool {
        if let current {
            bringToFront()
            return await withCheckedContinuation { current.continuations.append($0) }
        }
        let controller = PairingWindow(message: message, pair: pair, showHelper: showHelper)
        current = controller
        return await withCheckedContinuation { continuation in
            controller.continuations.append(continuation)
            controller.show()
        }
    }

    /// Brings the open pairing window, if any, to the front.
    static func bringToFront() {
        guard let window = current?.window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func show() {
        let view = PairingView(
            model: model,
            pair: { [weak self] in self?.submit() },
            cancel: { [weak self] in self?.cancel() },
            showHelper: { [weak self] in
                guard let self else { return }
                Task { await self.showHelper() }
            }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Pair with iMCP Helper"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.layoutIfNeeded()
        if let screen = NSScreen.main?.visibleFrame {
            // Leave the center of the screen for the helper's window.
            let size = window.frame.size
            let x = max(screen.minX + 20, screen.midX - size.width - 220)
            window.setFrameOrigin(NSPoint(x: x, y: screen.midY - size.height / 2))
        }
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func submit() {
        guard !model.isPairing else { return }
        guard let code = HomeHelperPairing.normalize(model.code) else {
            model.error = "Enter the 8 letters and numbers shown in iMCP Helper, such as 7KQ2-M9XD."
            return
        }
        model.error = nil
        // Until the attempt ends, the window can't be cancelled or closed,
        // so its result is the attempt's result.
        model.isPairing = true
        window?.standardWindowButton(.closeButton)?.isEnabled = false
        Task {
            defer {
                model.isPairing = false
                window?.standardWindowButton(.closeButton)?.isEnabled = true
            }
            do {
                try await pair(code)
                finish(paired: true)
            } catch HomeService.PairingError.codeRejected {
                model.error =
                    "That code didn't work. Check the code shown in iMCP Helper. After \(HomeHelperPairing.failedPairingLimit) wrong codes, iMCP Helper shows a new one."
            } catch {
                model.error = error.localizedDescription
            }
        }
    }

    private func cancel() {
        guard !model.isPairing else { return }
        finish(paired: false)
    }

    private func finish(paired: Bool) {
        guard Self.current === self else { return }
        Self.current = nil
        window?.delegate = nil
        window?.close()
        let waiting = continuations
        continuations = []
        for continuation in waiting { continuation.resume(returning: paired) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !model.isPairing
    }

    func windowWillClose(_ notification: Foundation.Notification) {
        finish(paired: false)
    }
}

private struct PairingView: View {
    @ObservedObject var model: PairingWindow.Model
    let pair: () -> Void
    let cancel: () -> Void
    let showHelper: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.message)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Pairing Code", text: $model.code, prompt: Text("7KQ2-M9XD"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.system(.title3, design: .monospaced))
                .frame(width: 180)
                .disabled(model.isPairing)
                .onSubmit(pair)
            if let error = model.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Open iMCP Helper…", action: showHelper)
                Spacer()
                if model.isPairing { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isPairing)
                Button("Pair", action: pair)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isPairing || HomeHelperPairing.normalize(model.code) == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// What the person approves before iMCP sends a change to iMCP Helper:
/// the change, and what it refers to, by name where the helper's export has one.
enum HomeConfirmation {
    /// The window's title and button for a Home tool, such as "Run Scene" for `scenes_execute`.
    static func action(for tool: String) -> String {
        switch tool {
        case "accessories_identify": "Identify Accessory"
        case "accessories_rename": "Rename Accessory"
        case "services_rename": "Rename Service"
        case "accessories_assign_room": "Move Accessories"
        case "accessories_remove": "Remove Accessory"
        case "rooms_create": "Create Room"
        case "rooms_rename": "Rename Room"
        case "rooms_remove": "Remove Room"
        case "zones_create": "Create Zone"
        case "zones_update": "Change Zone"
        case "zones_remove": "Remove Zone"
        case "characteristics_write": "Change Accessory"
        case "scenes_create": "Create Scene"
        case "scenes_update": "Change Scene"
        case "scenes_execute": "Run Scene"
        case "scenes_remove": "Remove Scene"
        case "automations_create": "Create Automation"
        case "automations_update": "Change Automation"
        case "automations_remove": "Remove Automation"
        default: "Change Home"
        }
    }

    /// Asks the person to approve `request`, then sends the change
    /// if "Allow tools that make changes" is still on.
    ///
    /// The person can turn the setting off while the window is open,
    /// and the caller can cancel while `connect` runs,
    /// so both are checked after approval, once `connect` has finished,
    /// immediately before `send`.
    static func approve<T>(
        _ request: OutboundConfirmationRequest,
        tool: String,
        confirmer: any OutboundConfirming,
        connect: () async throws -> Void,
        areWritesEnabled: () -> Bool,
        send: () async throws -> T,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> T {
        try await confirmer.approve(request) {
            try await connect()
            guard areWritesEnabled() else { throw WritesDisabledError(tool: tool) }
            // `connect` can wait for a shared connection task, which finishes even if this call is cancelled.
            try Task.checkCancellation()
            return try await send()
        }
    }

    /// The most characters that one line of the window shows.
    /// A change with a longer line is refused rather than cut short.
    static let lineLength = 1000

    /// The most UTF-8 bytes that one line of the window shows.
    /// One character can have any number of combining marks, so `lineLength` alone doesn't limit a line.
    static let lineByteCount = 4 * lineLength

    /// The most arguments that a change can have. Each has a row in the window, and the rows don't scroll.
    static let detailCount = 10

    /// The most keys that a change can have in all of its objects.
    static let keyCount = 600

    /// The most values that a change can have, counting each string, number, true or false, null,
    /// and empty list or object in every list and object,
    /// so that the person can read the whole change before the window times out.
    /// A change with more is refused before anything is looked up.
    static let itemCount = 500

    /// The most characters that the window's body shows.
    /// A change with a longer body is refused rather than cut short.
    static let bodyLength = 20_000

    /// The most UTF-8 bytes of text from the change and the client that the window shows,
    /// in its rows and its body together.
    static let textByteCount = 4 * bodyLength

    /// Throws when `input` has more than `detailCount` arguments, `keyCount` keys, or `itemCount` values.
    static func checkItemCount(of input: [String: Value]) throws {
        let tooMany = HomeError("This change has too many parts for iMCP to show, so nothing was changed.")
        guard input.count <= detailCount else { throw tooMany }
        var remainingKeys = keyCount
        var remainingItems = itemCount
        func count(_ value: Value) throws {
            switch value {
            case .array(let items) where !items.isEmpty:
                try items.forEach(count)
            case .object(let object) where !object.isEmpty:
                remainingKeys -= object.count
                guard remainingKeys >= 0 else { throw tooMany }
                try object.values.forEach(count)
            default:
                remainingItems -= 1
                guard remainingItems >= 0 else { throw tooMany }
            }
        }
        try count(.object(input))
    }

    /// The identifiers in `input`, read the way the helper reads them, so any spelling of a UUID counts.
    static func identifiers(in input: [String: Value]) -> [UUID] {
        func collect(_ value: Value) -> [UUID] {
            switch value {
            case .string(let text): UUID(uuidString: text).map { [$0] } ?? []
            case .array(let items): items.flatMap(collect)
            case .object(let object): object.keys.sorted().flatMap { object[$0].map(collect) ?? [] }
            default: []
            }
        }
        return collect(.object(input))
    }

    /// Names by identifier for a change with `input`, from the export of each home that `read` returns.
    ///
    /// A failed lookup throws, so the person is never asked about a change that can't be named.
    /// What a complete export doesn't name keeps its identifier.
    static func names(
        for input: [String: Value],
        read: (_ tool: String, _ input: [String: Value]) async throws -> Value,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> [UUID: String] {
        guard !identifiers(in: input).isEmpty else { return [:] }
        do {
            guard let homes = try await read("homes_list", [:]).objectValue?["homes"]?.arrayValue else {
                throw HomeError("iMCP Helper returned no list of homes.")
            }
            var names: [UUID: String] = [:]
            for home in homes {
                guard let id = home.objectValue?["id"]?.stringValue else {
                    throw HomeError("iMCP Helper returned a home without an identifier.")
                }
                let export = try await read("home_export", ["home": .string(id)])
                names.merge(Self.names(in: export)) { first, _ in first }
            }
            return names
        } catch let error as CancellationError {
            throw error
        } catch {
            throw HomeError(
                "iMCP couldn't look up what this change refers to, so nothing was changed. \(error.localizedDescription)"
            )
        }
    }

    /// Names by identifier in a `home_export` result.
    ///
    /// Homes, rooms, zones, accessories, services, scenes, and automations have their own names.
    /// A characteristic is named by its accessory, its service, and what it is,
    /// such as "Front Door › Lock › Lock Target State".
    static func names(in export: Value) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for detail in export.objectValue?["accessories"]?.arrayValue ?? [] {
            let accessory = detail.objectValue?["accessory"]?.objectValue?["name"]?.stringValue
            for service in detail.objectValue?["services"]?.arrayValue ?? [] {
                let serviceName = service.objectValue?["service"]?.objectValue?["name"]?.stringValue
                for characteristic in service.objectValue?["characteristics"]?.arrayValue ?? [] {
                    guard let id = characteristic.objectValue?["id"]?.stringValue.flatMap(UUID.init(uuidString:))
                    else { continue }
                    let kind = characteristic.objectValue?["description"]?.stringValue
                    names[id] = [accessory, serviceName, kind].compactMap { $0 }.joined(separator: " › ")
                }
            }
        }
        func walk(_ value: Value) {
            switch value {
            case .object(let object):
                if let id = object["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
                    let name = object["name"]?.stringValue, names[id] == nil
                {
                    names[id] = name
                }
                object.values.forEach(walk)
            case .array(let items):
                items.forEach(walk)
            default:
                break
            }
        }
        walk(export)
        return names
    }

    /// The request that names the change, with names for identifiers.
    ///
    /// Each argument has a row. A list or an object, such as a scene's actions, has a row that says
    /// how much there is, and the window's body, which scrolls, has a line for each part of it.
    /// Throws when the change has too many parts, as `checkItemCount(of:)` counts them,
    /// or when a line, the body, or all of the text is too long to show in full.
    static func request(
        tool: String,
        input: [String: Value],
        names: [UUID: String],
        clientName: String?
    ) throws -> OutboundConfirmationRequest {
        try checkItemCount(of: input)
        let tooLong = HomeError("This change is too long for iMCP to show in full, so nothing was changed.")
        func describe(_ value: Value) -> String {
            switch value {
            case .string(let text): UUID(uuidString: text).flatMap { names[$0] }.map { "\($0) (\(text))" } ?? text
            case .bool(let flag): flag ? "true" : "false"
            case .int(let number): String(number)
            case .double(let number): String(number)
            case .array(let items): items.map(describe).joined(separator: ", ")
            case .object(let object):
                object.keys.sorted().map { "\(label(for: $0)): \(object[$0].map(describe) ?? "")" }
                    .joined(separator: "; ")
            case .null: "none"
            default: "\(value)"
            }
        }
        func line(_ text: String) throws -> String {
            let line = OutboundConfirmationRequest.sanitized(text, maxLength: .max)
            guard line.utf8.count <= lineByteCount, line.count <= lineLength else { throw tooLong }
            return line
        }
        var details: [OutboundConfirmationRequest.Detail] = []
        var sections: [String] = []
        for key in input.keys.sorted() {
            guard let value = input[key] else { continue }
            let label = label(for: key)
            let summary: String
            switch value {
            case .array(let items) where !items.isEmpty:
                summary = "\(items.count), listed below"
                let lines = try items.enumerated().map { try line("\($0.offset + 1). \(describe($0.element))") }
                sections.append((["\(label):"] + lines).joined(separator: "\n"))
            case .array:
                summary = "none"
            case .object(let object) where !object.isEmpty:
                summary = "Listed below"
                let lines = try object.keys.sorted().map {
                    try line("\(Self.label(for: $0)): \(object[$0].map(describe) ?? "")")
                }
                sections.append((["\(label):"] + lines).joined(separator: "\n"))
            default:
                summary = try line(describe(value))
            }
            details.append(.init(label: label, value: summary, maxLength: lineLength))
        }
        let body = sections.isEmpty ? nil : sections.joined(separator: "\n\n")
        guard (body?.count ?? 0) <= bodyLength else { throw tooLong }
        let request = OutboundConfirmationRequest(
            action: action(for: tool),
            clientName: clientName,
            details: details,
            body: body
        )
        // The labels and the client's name are cut to a number of characters, which can still be many bytes.
        let lines = [request.clientName ?? ""] + request.details.flatMap { [$0.label, $0.value] }
        guard lines.allSatisfy({ $0.utf8.count <= lineByteCount }),
            lines.reduce(request.body?.utf8.count ?? 0, { $0 + $1.utf8.count }) <= textByteCount
        else { throw tooLong }
        return request
    }

    /// A label for an argument, such as "Add Rooms" for `add_rooms`.
    private static func label(for key: String) -> String {
        key.split(separator: "_").map { $0.capitalized }.joined(separator: " ")
    }
}

/// Carries messages to and from the helper, and cancels the connection when the helper closes it.
///
/// An `NWConnection` stays `.ready` after its peer closes, and only a receive reports the close.
/// `NetworkTransport` then ends its message stream,
/// but `MCP.Client` leaves its pending calls waiting.
/// The canceled state lets `HomeService` end those calls and connect again.
actor HomeHelperTransport: Transport {
    nonisolated let logger: Logging.Logger
    private let connection: NWConnection
    private let base: NetworkTransport

    init(connection: NWConnection) {
        self.connection = connection
        base = NetworkTransport(
            connection: connection,
            heartbeatConfig: .init(enabled: false),
            reconnectionConfig: .disabled,
            bufferConfig: .unlimited
        )
        logger = base.logger
    }

    func connect() async throws { try await base.connect() }

    func disconnect() async { await base.disconnect() }

    func send(_ data: Data) async throws { try await base.send(data) }

    func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        let (stream, continuation) = AsyncThrowingStream<Data, Swift.Error>.makeStream()
        let task = Task { [base, connection] in
            defer { connection.cancel() }
            do {
                for try await data in await base.receive() { continuation.yield(data) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
