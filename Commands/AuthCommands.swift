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

                This command prints a short code, and iMCP shows a dialog with a code.
                Allow it only if both codes are the same. Then imcp keeps a credential in your Keychain,
                and later commands connect without a dialog.

                The code isn't a password. It goes to standard error, and this command has no --json.
                """
        )

        /// How long to wait for the app's answer. The app's dialog expires first.
        static let timeout: Duration = .seconds(600)

        func run() throws {
            try reportingFailures { environment in
                try environment.requireNoEnvironmentCredential()
                let reply = try ToolSession.login(
                    environment: environment,
                    timeout: Self.timeout,
                    showCode: { code in
                        environment.printMessage("Login code: \(code.text)")
                        environment.printMessage("Click Allow in the iMCP window only if it shows the same code.")
                    },
                    save: { try store($0, environment: environment) }
                )
                switch reply.error {
                case nil where reply.saved == true:
                    environment.printMessage("Logged in. Commands can now connect to iMCP.")
                    environment.printMessage("Other apps and scripts that run imcp get the same access.")
                case _ where reply.saved == true:
                    throw CommandFailure(
                        code: .failure,
                        message: """
                            Logged in, but iMCP couldn't remove the earlier login. \
                            Remove it from the trusted clients in iMCP's settings.
                            """
                    )
                case LocalSocketReply.denied:
                    throw CommandFailure(code: .cancelled, message: "The login wasn't allowed.")
                case LocalSocketReply.expired:
                    throw CommandFailure(
                        code: .failure,
                        message: "Nobody answered the dialog in time. Wait 30 seconds and try again."
                    )
                case LocalSocketReply.busy:
                    throw CommandFailure(
                        code: .failure,
                        message: """
                            iMCP doesn't take another login now, because one is open, or was denied or expired moments ago. \
                            If a window asks about a login that you didn't start, don't allow it. \
                            Wait 30 seconds and try again.
                            """
                    )
                case LocalSocketReply.disabled:
                    throw CommandFailure(code: .unavailable, message: "iMCP's server is off. Turn it on and try again.")
                default:
                    throw CommandFailure(code: .failure, message: "iMCP couldn't save the login. Try again.")
                }
            }
        }

        private func store(_ credential: String, environment: CommandEnvironment) throws {
            do {
                try environment.credentials.save(credential)
            } catch {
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
