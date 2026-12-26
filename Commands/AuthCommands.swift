import ArgumentParser
import Foundation

/// `imcp auth`: the command-line client's credential.
struct AuthCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "auth",
        abstract: "Let commands connect to iMCP.",
        discussion: """
            Examples:
              imcp auth login
              imcp auth status

            To use another client's credential, set \(LocalSocketHello.credentialEnvironmentVariable).
            """,
        subcommands: [Login.self, Status.self, Logout.self]
    )

    struct Login: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Ask iMCP to approve the command-line client.",
            discussion: """
                Examples:
                  imcp auth login

                iMCP shows a dialog. When you allow it, imcp keeps a credential in your Keychain,
                and later commands connect without a dialog.
                """
        )

        /// How long to wait for the app's answer. The app's dialog expires first.
        static let timeout: Duration = .seconds(600)

        func run() throws {
            try reportingFailures { environment in
                try environment.requireNoEnvironmentCredential()
                let previous = try environment.storedCredential()
                environment.printMessage("Allow \"Command Line\" in the iMCP window to continue.")
                let reply = try ToolSession.exchange(
                    LocalSocketHello(credential: previous, login: true),
                    environment: environment,
                    timeout: Self.timeout
                )
                switch (reply.credential, reply.error) {
                case (let credential?, nil):
                    try store(credential, environment: environment)
                    environment.printMessage("Logged in. Commands can now connect to iMCP.")
                case (_, LocalSocketReply.denied):
                    throw CommandFailure(code: .cancelled, message: "The login wasn't allowed.")
                case (_, LocalSocketReply.expired):
                    throw CommandFailure(
                        code: .failure,
                        message: "Nobody answered the dialog in time, or too many requests were waiting. Try again."
                    )
                default:
                    throw CommandFailure(code: .failure, message: "iMCP couldn't save the login. Try again.")
                }
            }
        }

        private func store(_ credential: String, environment: CommandEnvironment) throws {
            do {
                try environment.credentials.save(credential)
            } catch {
                // Don't leave a trusted client whose credential nobody keeps.
                _ = try? ToolSession.exchange(
                    LocalSocketHello(credential: credential, logout: true),
                    environment: environment,
                    timeout: .seconds(10)
                )
                throw CommandFailure(
                    code: .failure,
                    message: "Couldn't save the credential in your Keychain: \(error.localizedDescription)"
                )
            }
        }
    }

    struct Logout: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove the command-line client from iMCP and its credential from your Keychain.",
            discussion: """
                Examples:
                  imcp auth logout

                iMCP must be open, so that it can remove the client.
                """
        )

        func run() throws {
            try reportingFailures { environment in
                try environment.requireNoEnvironmentCredential()
                guard let credential = try environment.storedCredential() else {
                    return environment.printMessage("The command line isn't logged in.")
                }
                let reply = try ToolSession.exchange(
                    LocalSocketHello(credential: credential, logout: true),
                    environment: environment,
                    timeout: .seconds(10)
                )
                guard let revoked = reply.revoked, reply.error == nil else {
                    throw CommandFailure(code: .failure, message: "iMCP couldn't remove the client. Try again.")
                }
                do {
                    try environment.credentials.delete()
                } catch {
                    throw CommandFailure(
                        code: .failure,
                        message: "Couldn't delete the credential from your Keychain: \(error.localizedDescription)"
                    )
                }
                environment.printMessage(
                    revoked ? "Logged out." : "Logged out. iMCP had already removed the client."
                )
            }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show whether iMCP approves the command-line client.",
            discussion: """
                Examples:
                  imcp auth status
                  imcp auth status --json

                JSON fields: approved, credentialSource ("keychain", "environment", or null).
                The command exits with 4 when the client isn't approved, and 3 when iMCP isn't running.
                """
        )

        @OptionGroup var output: OutputOptions

        /// The fields of `--json`.
        struct Report: Codable, Equatable {
            var approved: Bool
            var credentialSource: String?

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(approved, forKey: .approved)
                try container.encode(credentialSource, forKey: .credentialSource)
            }
        }

        func run() throws {
            try reportingFailures { environment in
                let source = try environment.presentedCredential()?.source
                var failure: CommandFailure?
                do {
                    _ = try ToolSession(environment: environment)
                } catch let error as CommandFailure where error.code == .notApproved {
                    failure = error
                }
                if output.json {
                    try environment.printJSON(Report(approved: failure == nil, credentialSource: source?.rawValue))
                } else if failure == nil {
                    try environment.printLine(
                        source == .environment
                            ? "Approved, with the credential in \(LocalSocketHello.credentialEnvironmentVariable)"
                            : "Approved, with the credential in your Keychain"
                    )
                }
                if let failure { throw failure }
            }
        }
    }
}

extension CommandEnvironment {
    /// Throws if the environment sets a credential, which a login or a logout wouldn't change.
    fileprivate func requireNoEnvironmentCredential() throws {
        guard environmentCredential != nil else { return }
        let name = LocalSocketHello.credentialEnvironmentVariable
        throw CommandFailure(
            code: .failure,
            message: "Commands use the credential in \(name). Unset it to log in or out."
        )
    }
}
