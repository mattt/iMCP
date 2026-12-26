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

        /// The line that iMCP writes to `imcp`.
        var reply: LocalSocketReply {
            switch self {
            case .approved(let credential): LocalSocketReply(credential: credential)
            case .denied: LocalSocketReply(error: LocalSocketReply.denied)
            case .expired: LocalSocketReply(error: LocalSocketReply.expired)
            case .failed: LocalSocketReply(error: LocalSocketReply.failed)
            }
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

    /// The request that a login puts in the approval dialog.
    ///
    /// The request names no credential and no signature, so each login gets its own dialog,
    /// under the same limits as other requests that nothing identifies.
    var loginRequest: Request {
        Request(
            claimedName: CommandLineClient.name,
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .unidentified,
            isLogin: true
        )
    }

    /// Issues a trusted credential for the command-line client after the person allowed a login.
    ///
    /// The record of an earlier login stays until `imcp` has the new credential.
    /// Then ``logout(credential:sessions:)`` removes the earlier record,
    /// so that a login that fails on the way leaves the earlier one in place.
    func login() throws -> (credential: String, record: ClientRecord) {
        try issue(name: CommandLineClient.name, trusted: true, isCommandLine: true)
    }

    /// Removes the record for `credential`, which a logout or a later login presented,
    /// and returns the connections to close, or `nil` if iMCP has no record for it.
    func logout(credential: String?, sessions: inout CredentialSessions) -> Removal? {
        guard let record = record(for: credential) else { return nil }
        return remove(id: record.id, sessions: &sessions)
    }
}
