import Foundation

/// The client that `imcp` connects as for a one-shot command.
///
/// A shell starts `imcp`, so iMCP can't identify the caller by its code signature.
/// The person approves the client once with `imcp auth login`,
/// and each command after that presents the credential that the login issued.
enum CommandLineClient {
    /// The name of the client's record, which iMCP sets itself.
    static let name = "Command Line"

    /// How a login ended.
    enum LoginOutcome: Equatable, Sendable {
        /// The person allowed the login, and iMCP issued `credential`.
        case approved(credential: String)
        /// The person didn't allow the login.
        case denied
        /// Nobody answered in time, or iMCP refused to queue another request.
        case expired
        /// iMCP couldn't store the record.
        case failed
        /// Another login is open, or one was denied or expired moments ago.
        case busy
        /// iMCP is turned off.
        case disabled

        /// The line that iMCP writes to `imcp`.
        var reply: LocalSocketReply {
            switch self {
            case .approved(let credential): LocalSocketReply(credential: credential)
            case .denied: LocalSocketReply(error: LocalSocketReply.denied)
            case .expired: LocalSocketReply(error: LocalSocketReply.expired)
            case .failed: LocalSocketReply(error: LocalSocketReply.failed)
            case .busy: LocalSocketReply(error: LocalSocketReply.busy)
            case .disabled: LocalSocketReply(error: LocalSocketReply.disabled)
            }
        }
    }

    /// How long iMCP waits for `imcp` to say that it saved a new credential.
    static let saveTimeout: Duration = .seconds(60)

    /// Writes a new credential to `imcp` and waits until `imcp` has saved it.
    ///
    /// - Returns: Whether `imcp` saved the credential. If not, the caller removes its record.
    static func deliver(_ credential: String, to descriptor: Int32, timeout: Duration = saveTimeout) -> Bool {
        guard LocalSocketReply(credential: credential).write(to: descriptor),
            let line = try? LocalSocket.readLine(
                from: descriptor,
                maximumLength: LocalSocketReply.maximumLength,
                timeout: timeout
            ),
            let answer = try? LocalSocketReply.decode(line)
        else { return false }
        return answer.saved == true
    }

    /// Decides which connections from `imcp` show a notification.
    ///
    /// A connection's record is the login's, or that of the client whose credential is in `IMCP_CLIENT_CREDENTIAL`.
    /// Any program that runs `imcp` gets the access of the credential, so the person hears about its use.
    /// A script connects once for each command, so only the first connection after a pause notifies.
    /// The client's own use of the credential, through `imcp-server`, doesn't count,
    /// because it would hide the use by `imcp`.
    struct Notifications {
        /// How long `imcp` has to stop using a credential before its next connection shows a notification.
        static let interval: Duration = .seconds(10 * 60)

        /// The last connection from `imcp` for each record's identifier.
        private var lastConnections: [String: ContinuousClock.Instant] = [:]

        /// Records a connection from `imcp`, and returns whether it shows a notification.
        mutating func connect(recordID: String, now: ContinuousClock.Instant = .now) -> Bool {
            let last = lastConnections.updateValue(now, forKey: recordID)
            return last.map { now - $0 >= Self.interval } ?? true
        }
    }

    /// Returns the line that iMCP writes after a logout.
    static func logoutReply(revoked: Bool, error: (any Error)?) -> LocalSocketReply {
        error == nil ? LocalSocketReply(revoked: revoked) : LocalSocketReply(error: LocalSocketReply.failed)
    }
}

extension ClientCredentialStore {
    /// Returns the record that approves a connection that the app can't ask the person about,
    /// or `nil` to deny the connection.
    ///
    /// Only a trusted credential approves such a connection.
    /// A trusted signature doesn't: a one-shot command sends no evidence about its caller,
    /// and a connection that could send some must not turn the dialog off for itself.
    func recordWithoutPrompt(credential: String?) -> ClientRecord? {
        guard let record = record(for: credential), record.isTrusted else { return nil }
        return record
    }

    /// The request that a login puts in the approval dialog, which shows `code`.
    ///
    /// The request names no credential and no signature, so it shares no dialog with another client.
    /// After a denial, iMCP refuses logins for a while: see ``Request/cooldownKey``.
    func loginRequest(code: LoginCode) -> Request {
        Request(
            claimedName: CommandLineClient.name,
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .unidentified,
            loginCode: code
        )
    }

    /// Issues a trusted credential for the command-line client after the person allowed a login.
    ///
    /// The record of an earlier login stays until `imcp` has saved the new credential
    /// and ``completeLogin(credential:sessions:)`` runs,
    /// so that a login that fails on the way leaves the earlier one in place.
    func login() throws -> (credential: String, record: ClientRecord) {
        try issue(name: CommandLineClient.name, trusted: true, isCommandLine: true)
    }

    /// Removes every login of the command line except the one that issued `credential`,
    /// after `imcp` saved that credential.
    ///
    /// - Returns: Whether there was an earlier login, and what removing it did,
    ///   or `nil` if the new record is gone, for example because the person removed it.
    func completeLogin(
        credential: String,
        sessions: inout CredentialSessions
    ) -> (removedEarlier: Bool, removal: Removal)? {
        guard let current = record(for: credential), current.isCommandLine == true else { return nil }
        let earlier = records.values.filter { $0.isCommandLine == true && $0.id != current.id }
        var result = Removal(connections: [])
        for record in earlier {
            let removal = remove(id: record.id, sessions: &sessions)
            result.connections.formUnion(removal.connections)
            result.error = result.error ?? removal.error
        }
        return (!earlier.isEmpty, result)
    }

    /// Removes the record for `credential`, which a logout presented,
    /// and returns the connections to close, or `nil` if iMCP has no login for it.
    ///
    /// A credential that iMCP issued to another client doesn't count:
    /// a program that can read that client's settings must not remove the client.
    func logout(credential: String?, sessions: inout CredentialSessions) -> Removal? {
        guard let record = record(for: credential), record.isCommandLine == true else { return nil }
        return remove(id: record.id, sessions: &sessions)
    }
}
